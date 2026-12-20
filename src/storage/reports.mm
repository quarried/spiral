#import "storage/analyzer_private.hpp"
#import "files/staging.hpp"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include "usage.hpp"
#include "local_io.hpp"
#include <cstdio>
#include <fcntl.h>
#include <istream>
#include <ostream>
#include <unistd.h>

void showSpaceChanges(SPAnalyzer *analyzer, std::shared_ptr<UsageReport> report);

namespace {
class Descriptor {
    int value;

  public:
    explicit Descriptor(int fd) : value(fd) {}
    ~Descriptor() {
        if (value >= 0) close(value);
    }
    Descriptor(const Descriptor &) = delete;
    Descriptor &operator=(const Descriptor &) = delete;
    int fd() const { return value; }
};

class ReportStream : public std::streambuf {
    char buffer[32 * 1024];
    FILE *file;
    bool writing;

  public:
    ReportStream(int fd, bool output)
        : file(fd >= 0 ? fdopen(fd, output ? "wb" : "rb") : nullptr), writing(output) {
        if (!file) {
            int reason = errno;
            if (fd >= 0) close(fd);
            throw std::runtime_error(posixError(reason).localizedDescription.UTF8String);
        }
        if (writing) setp(buffer, buffer + sizeof buffer);
    }
    ~ReportStream() override {
        if (file) fclose(file);
    }
    int fd() const { return fileno(file); }
    void closeOutput() {
        FILE *output = file;
        file = nullptr;
        if (fclose(output)) throw std::runtime_error("Couldn’t finish the disk usage report.");
    }

  private:
    int_type underflow() override {
        if (writing) return traits_type::eof();
        if (gptr() && gptr() < egptr()) return traits_type::to_int_type(*gptr());
        auto size = fread(buffer, 1, sizeof buffer, file);
        if (ferror(file)) throw std::runtime_error("Couldn’t read the disk usage report.");
        if (!size) return traits_type::eof();
        setg(buffer, buffer, buffer + size);
        return traits_type::to_int_type(*gptr());
    }
    int_type overflow(int_type ch) override {
        if (!writing) return traits_type::eof();
        const auto size = size_t(pptr() - pbase());
        if (size && fwrite(pbase(), 1, size, file) != size) return traits_type::eof();
        setp(buffer, buffer + sizeof buffer);
        if (!traits_type::eq_int_type(ch, traits_type::eof())) {
            *pptr() = traits_type::to_char_type(ch);
            pbump(1);
        }
        return traits_type::not_eof(ch);
    }
    int sync() override {
        if (!writing) return 0;
        return traits_type::eq_int_type(overflow(traits_type::eof()), traits_type::eof()) || fflush(file) ? -1 : 0;
    }
};

bool sameInode(const struct stat &a, const struct stat &b) {
    return a.st_dev == b.st_dev && a.st_ino == b.st_ino && (a.st_mode & S_IFMT) == (b.st_mode & S_IFMT);
}

bool sameRenameVersion(const struct stat &file, struct stat expected) {
    // A rename may update ctime. Each file was also checked before swapping.
    expected.st_ctimespec = file.st_ctimespec;
    return sameVersion(file, expected);
}

bool matchesAt(int parent, const char *name, const struct stat &expected, bool checkVersion) {
    struct stat now{};
    return !fstatat(parent, name, &now, AT_SYMLINK_NOFOLLOW) &&
           (checkVersion ? sameVersion(now, expected) : sameRenameVersion(now, expected));
}

struct Destination {
    struct stat parent{}, previous{};
    bool replacing = false;
};

NSString *publishReport(NSURL *url, const Destination &approved, StagingDirectory &area,
                        const struct stat &incoming, Progress &progress) {
    NSString *changed = @"The destination changed during export. Choose a new location.";
    __block NSString *issue = changed;
    NSError *coordinationError = nil;
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    [coordinator
        coordinateWritingItemAtURL:url
                           options:NSFileCoordinatorWritingForReplacing
                             error:&coordinationError
                        byAccessor:^(NSURL *destination) {
                            NSURL *parent = destination.URLByDeletingLastPathComponent;
                            Descriptor dir(
                                open(parent.fileSystemRepresentation, O_SEARCH | O_DIRECTORY | O_CLOEXEC));
                            if (dir.fd() < 0) {
                                issue = posixError(errno).localizedDescription;
                                return;
                            }
                            struct stat current{};
                            NSString *filename NS_VALID_UNTIL_END_OF_SCOPE = leaf(destination);
                            const char *name = filename.fileSystemRepresentation;
                            auto selectedParent = [&] {
                                struct stat live{};
                                return !stat(parent.fileSystemRepresentation, &live) &&
                                       sameInode(live, approved.parent);
                            };
                            if (progress.cancel || ![url.path isEqual:destination.path] || !name ||
                                fstat(dir.fd(), &current) || !sameInode(current, approved.parent) ||
                                !area.current() || !matchesAt(area.fd(), name, incoming, true) ||
                                !selectedParent())
                                return;

                            if (!approved.replacing) {
                                if (!progress.beginCommit()) return;
                                if (!renameatx_np(area.fd(), name, dir.fd(), name, RENAME_EXCL)) {
                                    if (!matchesAt(dir.fd(), name, incoming, false)) return;
                                    if (selectedParent())
                                        issue = nil;
                                    else if (!renameatx_np(dir.fd(), name, area.fd(), name, RENAME_EXCL) &&
                                             !matchesAt(area.fd(), name, incoming, false))
                                        area.preserve();
                                } else if (errno != EEXIST)
                                    issue = posixError(errno).localizedDescription;
                                return;
                            }

                            if (!canTrashOnDisk(url) || !matchesAt(dir.fd(), name, approved.previous, true) ||
                                !progress.beginCommit())
                                return;
                            if (renameatx_np(area.fd(), name, dir.fd(), name, RENAME_SWAP)) {
                                issue = posixError(errno).localizedDescription;
                                return;
                            }

                            // Keep the moved file if any later step fails before recovery.
                            area.preserve();
                            NSURL *backup = childURL(area.url(), filename);
                            struct stat moved{};
                            bool copied = matchesAt(dir.fd(), name, incoming, false);
                            bool found = !fstatat(area.fd(), name, &moved, AT_SYMLINK_NOFOLLOW);
                            NSError *trashError = nil;
                            if (copied && found && sameRenameVersion(moved, approved.previous) && area.current() &&
                                selectedParent() && matchesAt(dir.fd(), name, incoming, false) &&
                                [files() trashItemAtURL:backup resultingItemURL:nil error:&trashError]) {
                                area.preserve(false);
                                issue = nil;
                                return;
                            }
                            if (found && matchesAt(area.fd(), name, moved, true) &&
                                matchesAt(dir.fd(), name, incoming, false) &&
                                !renameatx_np(area.fd(), name, dir.fd(), name, RENAME_SWAP) &&
                                matchesAt(area.fd(), name, incoming, false)) {
                                area.preserve(false);
                                issue = trashError.localizedDescription ?: changed;
                            } else {
                                issue = [NSString
                                    stringWithFormat:@"Couldn’t finish saving. Check the previous file at %@.",
                                                     backup.path];
                            }
                        }];
    return coordinationError.localizedDescription ?: issue;
}

NSString *writeReport(NSURL *url, const Destination &approved, const Scan &scan, const Directory &folder,
                      Progress &progress) {
    if (progress.cancel) return nil;
    NSError *error = nil;
    StagingDirectory area(url, &error);
    if (!area.url()) return error.localizedDescription ?: @"Couldn’t prepare the report folder.";
    NSString *filename NS_VALID_UNTIL_END_OF_SCOPE = leaf(url);
    const char *name = filename.fileSystemRepresentation;
    try {
        ReportStream buffer(openat(area.fd(), name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600),
                            true);
        std::ostream stream(&buffer);
        writeUsage(stream, scan, folder, progress);
        struct stat incoming{};
        if (fstat(buffer.fd(), &incoming)) return posixError(errno).localizedDescription;
        buffer.closeOutput();
        if (!progress.cancel) return publishReport(url, approved, area, incoming, progress);
    } catch (const std::exception &e) {
        return @(e.what());
    }
    return nil;
}
}

@implementation SPAnalyzer (Reports)
- (BOOL)reporting {
    return bool(_report);
}
- (void)exportUsage:(id)sender {
    if (![self enabled:@selector(exportUsage:)]) return;
    NSSavePanel *panel = NSSavePanel.savePanel;
    panel.allowedContentTypes = @[ UTTypeCommaSeparatedText ];
    panel.nameFieldStringValue = [NSString stringWithFormat:@"%@ Disk Usage.csv", self.window.title];
    panel.message = @"The CSV includes full paths and hidden items. If you replace a report, the previous file "
                    @"moves to Trash.";
    panel.prompt = @"Export";
    [panel beginSheetModalForWindow:self.window
                  completionHandler:^(NSModalResponse response) {
                      if (response == NSModalResponseOK) [self reportAt:panel.URL compare:NO];
                  }];
}
- (void)compareUsage:(id)sender {
    if (![self enabled:@selector(compareUsage:)]) return;
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.allowedContentTypes = @[ UTTypeCommaSeparatedText ];
    panel.message = [NSString stringWithFormat:@"Compare %@ for %@ with an earlier report.",
                                               _measure == Measure::Logical ? @"logical sizes" : @"space on disk",
                                               self.window.title];
    panel.prompt = @"Compare";
    [panel beginSheetModalForWindow:self.window
                  completionHandler:^(NSModalResponse response) {
                      if (response == NSModalResponseOK) [self reportAt:panel.URL compare:YES];
                  }];
}
- (void)reportAt:(NSURL *)url compare:(BOOL)compare {
    if (_report || _progress || !folder || !snapshot || self.moving || !url.isFileURL) return;
    Destination approved;
    if (!compare) {
        NSURL *parent = url.URLByDeletingLastPathComponent;
        LocalIO local;
        if (stat(parent.fileSystemRepresentation, &approved.parent) || !S_ISDIR(approved.parent.st_mode)) {
            [self error:@"Couldn’t access the destination folder."];
            return;
        }
        approved.replacing = !lstat(url.fileSystemRepresentation, &approved.previous);
        if ((approved.replacing && !S_ISREG(approved.previous.st_mode)) ||
            (!approved.replacing && errno != ENOENT)) {
            [self error:@"Choose a regular file or a new name."];
            return;
        }
    }
    auto progress = _report = std::make_shared<Progress>();
    auto held = snapshot;
    const Directory *directory = folder;
    NSString *title = self.window.subtitle;
    NSString *verb = compare ? @"Comparing" : @"Exporting";
    [self.window.toolbar validateVisibleItems];
    __block NSString *activity = [verb stringByAppendingString:@"…"];
    if (!self.detached) self.window.subtitle = activity;
    NSTimer *timer = [NSTimer
        scheduledTimerWithTimeInterval:.25
                               repeats:YES
                                 block:^(NSTimer *) {
                                     if (self->snapshot == held && self->folder == directory && !self.detached &&
                                         !progress->cancel && [self.window.subtitle isEqual:activity])
                                         self.window.subtitle = activity =
                                             [NSString stringWithFormat:@"%@  ·  %@ items", verb,
                                                                        number(progress->entries.load())];
                                 }];
    // Mutating scans and Trash transactions share this queue. Navigation remains
    // available while the reader holds a snapshot and its selected folder.
    dispatch_async(_scans, ^{
        LocalIO local;
        NSString *problem = nil;
        std::shared_ptr<UsageReport> result;
        if (compare) {
            try {
                if (progress->cancel) throw std::runtime_error("Cancelled");
                ReportStream buffer(
                    open(url.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC), false);
                struct stat before{}, after{};
                if (fstat(buffer.fd(), &before) || !S_ISREG(before.st_mode) || (before.st_flags & SF_DATALESS))
                    throw std::runtime_error("Choose a regular CSV file available on this Mac.");
                std::istream input(&buffer);
                result = std::make_shared<UsageReport>(spiral::compareUsage(input, *held, *directory, *progress));
                if (fstat(buffer.fd(), &after) || !sameVersion(before, after)) {
                    result.reset();
                    throw std::runtime_error("The report changed during comparison. Try again.");
                }
            } catch (const std::exception &e) {
                problem = @(e.what());
            }
        } else
            problem = writeReport(url, approved, *held, *directory, *progress);
        dispatch_async(dispatch_get_main_queue(), ^{
            [timer invalidate];
            if (self->_report != progress) return;
            self->_report.reset();
            [self.window.toolbar validateVisibleItems];
            if (!self.detached && self->snapshot == held && self->folder == directory &&
                [self.window.subtitle isEqual:activity])
                self.window.subtitle = title;
            [self refreshIfNeeded];
            if (progress->cancel && !progress->committed()) return;
            if (problem)
                [self error:problem];
            else if (result)
                showSpaceChanges(self, result);
            else
                [self record:@"export" detail:@""];
        });
    });
}
@end
