#import "files/archives.hpp"
#import "files/staging.hpp"
#include <fts.h>
#include <sys/xattr.h>
#include <vector>

NSArray<NSString *> *archiveFormats() {
    return @[ @"zip", @"7z", @"tar.gz", @"tar.xz", @"tar.bz2", @"tar" ];
}
BOOL supportedArchive(SPNode *item) {
    return !item.folder && !item.package && !item.alias && !item.unavailable && archiveName(item.name);
}
BOOL archiveName(NSString *filename) {
    static NSSet *extensions = [NSSet setWithArray:@[
        @"zip", @"7z", @"tar", @"tgz", @"tbz", @"tbz2", @"txz", @"rar", @"cpio", @"xar", @"jar", @"cbz", @"cbr"
    ]];
    NSString *name = filename.lowercaseString;
    if ([extensions containsObject:name.pathExtension]) return YES;
    return [name hasSuffix:@".tar.gz"] || [name hasSuffix:@".tar.xz"] || [name hasSuffix:@".tar.bz2"];
}
NSString *archiveMemberPath(NSString *name) {
    if (!name.length || name.isAbsolutePath || [name containsString:@"\\"]) return nil;
    if ([name hasPrefix:@"./"]) name = [name substringFromIndex:2];
    if ([name hasSuffix:@"/"]) name = [name substringToIndex:name.length - 1];
    for (NSString *part in [name componentsSeparatedByString:@"/"])
        if (!validName(part)) return nil;
    return name;
}
NSString *archiveStem(NSString *filename) {
    NSString *base = filename.stringByDeletingPathExtension;
    NSString *ext = filename.pathExtension.lowercaseString;
    if ([@[ @"gz", @"bz2", @"xz" ] containsObject:ext] && [base.pathExtension.lowercaseString isEqual:@"tar"])
        base = base.stringByDeletingPathExtension;
    return validName(base) ? base : @"Archive";
}

namespace {
BOOL problem(NSError **error, NSString *text) {
    if (error) *error = [NSError errorWithDomain:@"Spiral" code:1 userInfo:@{NSLocalizedDescriptionKey : text}];
    return NO;
}

// Drain both pipes concurrently. A long name list or verbose archive error must
// never stop a queued operation from responding to Pause or Cancel.
void capture(NSPipe *pipe, NSMutableData *bytes, NSUInteger limit, dispatch_group_t group) {
    dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        while (true) {
            @autoreleasepool {
                NSData *chunk = [pipe.fileHandleForReading readDataOfLength:65536];
                if (!chunk.length) break;
                if (bytes.length < limit)
                    [bytes appendBytes:chunk.bytes length:MIN(chunk.length, limit - bytes.length)];
            }
        }
    });
}

constexpr NSUInteger listLimit = 16 * 1024 * 1024;
BOOL runArchive(NSArray *args, NSURL *directory, NSProgress *progress, NSMutableData *output, NSError **error,
                NSURL *destination = nil) {
    if (!awaitTransfer(progress)) {
        if (error) *error = posixError(ECANCELED);
        return NO;
    }
    int space = stagingSpace(destination);
    if (space) {
        if (error) *error = posixError(space);
        return NO;
    }
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/bsdtar"];
    task.arguments = args;
    task.currentDirectoryURL = directory;
    task.standardInput = NSFileHandle.fileHandleWithNullDevice;
    NSPipe *messages = NSPipe.pipe;
    NSPipe *list = output ? NSPipe.pipe : nil;
    task.standardOutput = list ?: (id)NSFileHandle.fileHandleWithNullDevice;
    task.standardError = messages;
    dispatch_semaphore_t finished = dispatch_semaphore_create(0);
    task.terminationHandler = ^(NSTask *) {
        dispatch_semaphore_signal(finished);
    };
    if (![task launchAndReturnError:error]) return NO;
    dispatch_group_t group = dispatch_group_create();
    NSMutableData *failure = [NSMutableData new];
    capture(messages, failure, 4096, group);
    if (list) capture(list, output, listLimit + 1, group);
    BOOL paused = NO;
    while (dispatch_semaphore_wait(finished, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC))) {
        space = stagingSpace(destination);
        if (progress.cancelled || space) {
            if (paused) [task resume];
            if (task.running) [task terminate];
            dispatch_semaphore_wait(finished, DISPATCH_TIME_FOREVER);
            break;
        }
        if (task.running && progress.paused != paused) {
            if (paused)
                paused = ![task resume];
            else
                paused = [task suspend];
        }
    }
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    if (progress.cancelled) {
        if (error) *error = posixError(ECANCELED);
        return NO;
    }
    if (space || (space = stagingSpace(destination))) {
        if (error) *error = posixError(space);
        return NO;
    }
    if (task.terminationStatus != 0 || task.terminationReason != NSTaskTerminationReasonExit) {
        NSString *detail = [[NSString alloc] initWithData:failure encoding:NSUTF8StringEncoding];
        return problem(error, detail.length ? detail : @"This archive can’t be read or written.");
    }
    return YES;
}

BOOL sameFile(SPNode *item, NSString *revision) {
    return item.identity && [item.identity isEqual:fileIdentity(item.url)] &&
           (!revision || [revision isEqual:fileRevision(item.url)]);
}

BOOL compress(SPChange *change, NSURL *directory, NSURL *output, NSError **error) {
    NSString *format = change.archiveFormat ?: @"zip";
    if (![archiveFormats() containsObject:format] || !change.archiveItems.count)
        return problem(error, @"Choose items and a supported archive format.");
    NSMutableArray *args = [NSMutableArray arrayWithObjects:@"-c", @"-f", output.path, @"--format",
                                                            [format isEqual:@"zip"]  ? @"zip"
                                                            : [format isEqual:@"7z"] ? @"7zip"
                                                                                     : @"pax",
                                                            nil];
    NSDictionary *filters = @{@"tar.gz" : @"-z", @"tar.xz" : @"-J", @"tar.bz2" : @"-j"};
    if (filters[format]) [args addObject:filters[format]];
    if (change.portableArchive)
        [args addObjectsFromArray:@[
            @"--no-mac-metadata", @"--no-xattrs", @"--no-acls", @"--no-fflags", @"--exclude", @".DS_Store"
        ]];
    NSURL *base = change.source.URLByDeletingLastPathComponent;
    NSMutableData *names = [NSMutableData new];
    for (SPNode *item in change.archiveItems) {
        if (![item.url.URLByDeletingLastPathComponent.path isEqual:base.path] || !validName(item.name) ||
            ![item.name isEqual:leaf(item.url)] || !sameFile(item, nil))
            return problem(error, @"Choose unchanged items from a single folder.");
        if (item.folder || item.package) {
            if (!outsideFolder(item.url, directory))
                return problem(error, @"Choose a destination outside the folders being compressed.");
        }
        const char *name = item.name.fileSystemRepresentation;
        [names appendBytes:"./" length:2];
        [names appendBytes:name length:strlen(name) + 1];
    }
    NSURL *manifest = childURL(directory, @"items");
    if (![names writeToURL:manifest options:NSDataWritingWithoutOverwriting error:error]) return NO;
    [args addObjectsFromArray:@[ @"--null", @"-T", manifest.path ]];
    if (!runArchive(args, base, change.progress, nil, error, directory)) return NO;
    for (SPNode *item in change.archiveItems)
        if (!sameFile(item, nil)) return problem(error, @"The selection changed while compressing.");
    return YES;
}

BOOL checkExtracted(NSURL *folder, NSURL *source, NSProgress *progress, NSError **error) {
    char resolvedRoot[PATH_MAX];
    const char *root = realpath(folder.fileSystemRepresentation, resolvedRoot);
    if (!root) {
        if (error) *error = posixError(errno);
        return NO;
    }
    static const char *quarantine = "com.apple.quarantine";
    ssize_t length = getxattr(source.fileSystemRepresentation, quarantine, nullptr, 0, 0, XATTR_NOFOLLOW);
    if (length < 0 && errno != ENOATTR && errno != ENOTSUP)
        return problem(error, @"Couldn’t read the archive’s download information.");
    std::vector<char> value(length > 0 ? length : 0);
    if (length > 0 && getxattr(source.fileSystemRepresentation, quarantine, value.data(), value.size(), 0,
                               XATTR_NOFOLLOW) != length)
        return problem(error, @"The archive’s download information changed.");
    char *paths[] = {const_cast<char *>(root), nullptr};
    FTS *tree = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nullptr);
    if (!tree) {
        if (error) *error = posixError(errno);
        return NO;
    }
    BOOL ok = YES;
    while (ok) {
        if (!awaitTransfer(progress)) {
            if (error) *error = posixError(ECANCELED);
            ok = NO;
            break;
        }
        errno = 0;
        FTSENT *entry = fts_read(tree);
        if (!entry) {
            if (errno) {
                if (error) *error = posixError(errno);
                ok = NO;
            }
            break;
        }
        if (entry->fts_info == FTS_DP) continue;
        if (entry->fts_info == FTS_SL || entry->fts_info == FTS_SLNONE) {
            char resolved[PATH_MAX], target[PATH_MAX];
            ssize_t count = readlink(entry->fts_path, target, sizeof(target));
            if (count <= 0 || target[0] == '/' || !realpath(entry->fts_path, resolved) ||
                strncmp(root, resolved, strlen(root)) || (resolved[strlen(root)] && resolved[strlen(root)] != '/'))
                ok = problem(error, @"The archive contains a link outside its folder or a missing link target.");
            continue;
        }
        if (entry->fts_info != FTS_D && entry->fts_info != FTS_F) {
            ok = problem(error, @"The archive contains an unreadable or special item.");
            break;
        }
        if (length > 0 && setxattr(entry->fts_path, quarantine, value.data(), value.size(), 0, XATTR_NOFOLLOW))
            ok = problem(error, @"Couldn’t preserve the archive’s download information.");
    }
    fts_close(tree);
    return ok;
}
}

NSArray<NSString *> *archiveContents(SPNode *item, NSProgress *progress, NSError **error) {
    NSString *before = fileRevision(item.url);
    if (!before || !sameFile(item, before)) {
        problem(error, @"The archive changed. Refresh and try again.");
        return nil;
    }
    NSMutableData *bytes = [NSMutableData new];
    if (!runArchive(@[ @"-tf", item.url.path ], item.url.URLByDeletingLastPathComponent, progress, bytes, error))
        return nil;
    if (bytes.length > listLimit || !sameFile(item, before)) {
        problem(error, bytes.length > listLimit ? @"The list is too large to preview."
                                                : @"The archive changed during inspection.");
        return nil;
    }
    NSString *text = [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
    if (!text) {
        problem(error, @"Some names can’t be displayed as UTF-8.");
        return nil;
    }
    NSMutableArray *lines = [NSMutableArray new];
    __block BOOL limited = NO;
    [text enumerateLinesUsingBlock:^(NSString *line, BOOL *stop) {
        if (progress.cancelled || lines.count >= 100000) {
            limited = YES;
            *stop = YES;
            return;
        }
        if ([line hasPrefix:@"./"]) line = [line substringFromIndex:2];
        if (line.length) [lines addObject:line];
    }];
    if (limited) {
        problem(error, progress.cancelled
                           ? @"Cancelled"
                           : @"This archive has more than 100,000 entries. Extract it to browse all items.");
        return nil;
    }
    return lines;
}

@implementation SPChange (Archives)
- (BOOL)processArchive:(NSError **)error {
    BOOL extract = self.action == SPExtract;
    NSString *before = self.sourceRevision ?: fileRevision(self.source);
    if (!before || ![before isEqual:fileRevision(self.source)])
        return problem(error, @"The original changed before the operation started.");
    StagingDirectory stage(self.destination, error);
    NSURL *temporary = stage.url();
    if (!temporary) return NO;
    NSURL *output = [temporary URLByAppendingPathComponent:@"Contents" isDirectory:extract];
    BOOL ok;
    if (extract) {
        NSMutableArray *args = [@[
            @"-xkf", self.source.path, @"--no-same-owner", @"--no-same-permissions", @"--no-acls", @"--no-fflags"
        ] mutableCopy];
        NSString *member = archiveMemberPath(self.archiveMember);
        ok = !self.archiveMember || member != nil;
        if (!ok) problem(error, @"This entry can’t be extracted individually.");
        if (member) [args addObjectsFromArray:@[ @"--", member ]];
        if (ok)
            ok = [files() createDirectoryAtURL:output withIntermediateDirectories:NO attributes:nil error:error] &&
                 runArchive(args, output, self.progress, nil, error, temporary);
        if (ok && member) {
            for (NSString *part in [member pathComponents]) {
                output = childURL(output, part);
                struct stat st{};
                if (lstat(output.fileSystemRepresentation, &st) || !(S_ISDIR(st.st_mode) || S_ISREG(st.st_mode))) {
                    ok = problem(error, @"Select a regular file or folder to extract.");
                    break;
                }
            }
        }
        if (ok) ok = checkExtracted(output, self.source, self.progress, error);
    } else
        ok = compress(self, temporary, output, error);
    if (ok && ![before isEqual:fileRevision(self.source)])
        ok = problem(error, @"The original changed during the operation.");
    if (ok) ok = [self publish:output from:&stage error:error];
    return ok;
}
@end
