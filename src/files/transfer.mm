#import "files/verification.hpp"
#import "files/changes.hpp"
#import "files/staging.hpp"
#include <chrono>
#include <copyfile.h>
#include <cstring>
#include <fcntl.h>
#include <sys/mount.h>
#include <unistd.h>

BOOL awaitTransfer(NSProgress *progress) {
    while (progress.paused && !progress.cancelled) [NSThread sleepForTimeInterval:.06];
    return !progress.cancelled;
}

namespace {
using Clock = std::chrono::steady_clock;
struct CopyContext {
    SPChange *__unsafe_unretained change;
    NSProgress *__unsafe_unretained progress;
    off_t total;
    Clock::time_point updated{};
    int error = 0;
    uint64_t prior = 0;
    uint64_t bytes = 0;
};
int copyStatus(int what, int stage, copyfile_state_t state, const char *from, const char *, void *context) {
    auto &copy = *static_cast<CopyContext *>(context);
    if (stage == COPYFILE_ERR || what == COPYFILE_RECURSE_ERROR) {
        copy.error = errno ?: EIO;
        return COPYFILE_QUIT;
    }
    if (!awaitTransfer(copy.progress)) return COPYFILE_QUIT;
    if (!copy.change.report) return COPYFILE_CONTINUE;
    if (what == COPYFILE_RECURSE_FILE && stage == COPYFILE_START) {
        copy.prior += copy.bytes;
        copy.bytes = 0;
    }
    if (what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS) {
        off_t bytes = 0;
        if (copyfile_state_get(state, COPYFILE_STATE_COPIED, &bytes) == 0 && bytes > 0) copy.bytes = bytes;
    }
    auto now = Clock::now();
    if (now - copy.updated < std::chrono::milliseconds(80)) return COPYFILE_CONTINUE;
    copy.updated = now;
    @autoreleasepool {
        NSString *path = from ? [files() stringWithFileSystemRepresentation:from length:strlen(from)] : nil;
        copy.change.report(path ?: copy.change.source.path, copy.prior + copy.bytes, copy.total);
    }
    return awaitTransfer(copy.progress) ? COPYFILE_CONTINUE : COPYFILE_QUIT;
}
}

@implementation SPChange (StagedTransfer)
- (BOOL)stageIn:(const StagingDirectory *)area moving:(BOOL)moving error:(NSError **)error {
    NSURL *stage = childURL(area->url(), @"incoming");
    NSURL *source = self.source;
    struct stat before{};
    if (lstat(source.fileSystemRepresentation, &before)) {
        if (error) *error = posixError(errno);
        return NO;
    }
    if (!S_ISDIR(before.st_mode) && !S_ISREG(before.st_mode) && !S_ISLNK(before.st_mode)) {
        if (error) *error = posixError(ENOTSUP);
        return NO;
    }
    if (![identityFor(before.st_dev, before.st_ino, before.st_mode) isEqual:self.identity]) {
        if (error) *error = posixError(ESTALE);
        return NO;
    }
    copyfile_state_t state = copyfile_state_alloc();
    if (!state) {
        if (error) *error = posixError(ENOMEM);
        return NO;
    }
    CopyContext context{self, self.progress, S_ISREG(before.st_mode) ? before.st_size : 0};
    bool forbid = true;
    uint32_t forbidLinks = 1;
    // Older system copyfile versions may not have this additional guard.
    copyfile_state_set(state, COPYFILE_STATE_FORBID_DST_EXISTING_SYMLINKS, &forbidLinks);
    int configured = copyfile_state_set(state, COPYFILE_STATE_STATUS_CB, (const void *)copyStatus) ||
                     copyfile_state_set(state, COPYFILE_STATE_STATUS_CTX, &context) ||
                     copyfile_state_set(state, COPYFILE_STATE_FORBID_CROSS_MOUNT, &forbid);
    copyfile_flags_t flags = COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW | COPYFILE_DATA_SPARSE;
    if (S_ISDIR(before.st_mode)) flags |= COPYFILE_RECURSIVE;
    if (!self.stream) flags |= COPYFILE_CLONE;
    int result =
        configured ? -1 : copyfile(source.fileSystemRepresentation, stage.fileSystemRepresentation, state, flags);
    int code = context.error ?: errno;
    bool cloned = false;
    if (S_ISREG(before.st_mode)) copyfile_state_get(state, COPYFILE_STATE_WAS_CLONED, &cloned);
    copyfile_state_free(state);
    if (!awaitTransfer(self.progress)) {
        if (error) *error = posixError(ECANCELED);
        return NO;
    }
    if (result || context.error) {
        if (error) *error = posixError(code ?: EIO);
        return NO;
    }
    SPCopyVerification *verification = nil;
    SPCancelled cancelled = ^BOOL {
        return !awaitTransfer(self.progress);
    };
    if (moving || self.replaceRevision || self.sourceRevision || (self.verify && !cloned)) {
        if (self.report) self.report(source.path, context.total, context.total);
        verification = [SPCopyVerification new];
        verification.syncTarget = moving || !!self.replaceRevision;
        if (![verification check:source against:stage trackChanges:moving cancelled:cancelled error:error])
            return NO;
    }
    struct stat after{}, copy{};
    if (lstat(source.fileSystemRepresentation, &after) || lstat(stage.fileSystemRepresentation, &copy) ||
        !sameVersion(before, after) || (copy.st_mode & S_IFMT) != (before.st_mode & S_IFMT) ||
        (S_ISREG(before.st_mode) && before.st_size != copy.st_size)) {
        if (error) *error = posixError(ESTALE);
        return NO;
    }
    if (![self publish:stage from:area error:error]) return NO;
    if (!moving) return YES;
    // A move between volumes must never unlink a source after a failed or interrupted copy.
    // Keep a recoverable source in Trash. Leave both copies when the share has no Trash.
    NSError *failure = nil;
    struct stat finalSource{}, published{};
    NSURL *backup = nil;
    if (![verification unchangedAt:self.destination cancelled:cancelled] || cancelled() ||
        lstat(self.destination.fileSystemRepresentation, &published) ||
        !FileVersion(copy).matches(published, true) || lstat(source.fileSystemRepresentation, &finalSource) ||
        !sameVersion(before, finalSource)) {
        self.copiedInsteadOfMoved = YES;
        self.needsReview = YES;
        if (error) {
            NSString *detail = [NSString stringWithFormat:@"Couldn’t confirm both copies after publishing %@. The "
                                                          @"original was kept. Review both locations.",
                                                          self.destination.path];
            *error = [NSError errorWithDomain:@"Spiral" code:3 userInfo:@{NSLocalizedDescriptionKey : detail}];
        }
        return NO;
    }
    if (!canTrashOnDisk(source) || ![files() trashItemAtURL:source resultingItemURL:&backup error:&failure]) {
        self.copiedInsteadOfMoved = YES;
        self.warning = [NSString stringWithFormat:@"Copied but kept the original at %@. %@", source.path,
                                                  failure.localizedDescription ?: @"Trash is unavailable."];
    } else {
        SPNode *original = backup ? [SPNode read:backup] : nil;
        if ([original.identity isEqual:self.identity]) {
            self.restoreSource = [SPChange action:SPMove node:original to:source];
            self.restoreSource.parentIdentity = self.sourceParentIdentity;
            self.restoreSource.restoringTrash = YES;
            self.restoreSource.pairedCopy = self.destination;
        } else {
            self.needsReview = YES;
            if (error)
                *error = [NSError errorWithDomain:@"Spiral"
                                             code:3
                                         userInfo:@{
                                             NSLocalizedDescriptionKey :
                                                 @"The new copy was verified, but the original could not be "
                                                 @"located in Trash. Check both locations before continuing."
                                         }];
            return NO;
        }
    }
    return YES;
}
- (BOOL)copyOnTargetVolume:(BOOL)moving error:(NSError **)error {
    StagingDirectory stage(self.destination, error, true);
    return stage.url() && [self stageIn:&stage moving:moving error:error];
}
@end
