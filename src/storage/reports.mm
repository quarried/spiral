#import "storage/analyzer_private.hpp"
#import "files/changes.hpp"
#import "files/staging.hpp"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include "usage.hpp"
#include <fstream>

void showSpaceChanges(SPAnalyzer *analyzer, std::shared_ptr<UsageReport> report);

namespace {
NSString *writeReport(NSURL *url, const Scan &scan, const Directory &folder, Progress &progress) {
    NSError *error = nil;
    NSString *before = fileRevision(url);
    NSURL *parent = url.URLByDeletingLastPathComponent;
    NSString *identity = directoryIdentity(parent);
    struct stat st{};
    if (before && (lstat(url.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode)))
        return @"Choose a regular file or a new name.";
    StagingDirectory area(url, &error);
    NSURL *staging = area.url();
    if (!staging) return error.localizedDescription ?: @"Couldn’t prepare the report folder.";
    NSURL *csv = childURL(staging, @"Report.csv");
    NSString *issue = nil;
    try {
        std::ofstream stream(csv.fileSystemRepresentation, std::ios::binary);
        writeUsage(stream, scan, folder, progress);
        stream.close();
        if (!stream || chmod(csv.fileSystemRepresentation, 0600))
            issue = @"Couldn’t save the report.";
        else if (!progress.cancel) {
            if (!area.current() || ![identity isEqual:directoryIdentity(parent)] ||
                (before && ![before isEqual:fileRevision(url)]))
                issue = @"The destination changed during export. Choose a new location.";
            else {
                SPChange *save = [SPChange action:SPMove node:[SPNode read:csv] to:url];
                save.parentIdentity = identity;
                save.replaceRevision = before;
                [save perform:&error];
                if (error)
                    issue = error.localizedDescription;
                else if (!save.output)
                    issue = @"Couldn’t verify the saved report. Check the destination.";
            }
        }
    } catch (const std::exception &e) {
        issue = @(e.what());
    }
    return issue;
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
    auto progress = _report = std::make_shared<Progress>();
    auto held = snapshot;
    const Directory *directory = folder;
    NSString *title = self.window.subtitle;
    NSString *verb = compare ? @"Comparing" : @"Exporting";
    self.window.subtitle = [verb stringByAppendingString:@"…"];
    NSTimer *timer = [NSTimer
        scheduledTimerWithTimeInterval:.25
                               repeats:YES
                                 block:^(NSTimer *) {
                                     if (self->snapshot == held && self->folder == directory && !progress->cancel)
                                         self.window.subtitle =
                                             [NSString stringWithFormat:@"%@  ·  %@ items", verb,
                                                                        number(progress->entries.load())];
                                 }];
    // Mutating scans and Trash transactions share this queue. Navigation remains
    // available while the reader holds a snapshot and its selected folder.
    dispatch_async(_scans, ^{
        NSString *problem = nil;
        std::shared_ptr<UsageReport> result;
        if (compare) {
            try {
                struct stat st{};
                if (lstat(url.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode))
                    throw std::runtime_error("Choose a regular CSV file.");
                std::ifstream input(url.fileSystemRepresentation, std::ios::binary);
                result = std::make_shared<UsageReport>(spiral::compareUsage(input, *held, *directory, *progress));
            } catch (const std::exception &e) {
                problem = @(e.what());
            }
        } else
            problem = writeReport(url, *held, *directory, *progress);
        dispatch_async(dispatch_get_main_queue(), ^{
            [timer invalidate];
            self->_report.reset();
            if (self->snapshot == held && self->folder == directory) self.window.subtitle = title;
            if (progress->cancel) return;
            if (problem)
                [self error:problem];
            else if (result && self.browser)
                showSpaceChanges(self, result);
            else
                [self record:@"export" detail:@""];
        });
    });
}
@end
