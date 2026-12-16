#import "files/staging.hpp"
#include <algorithm>
#include <fcntl.h>
#include <sys/mount.h>
#include <unistd.h>

// Preserve some breathing room while expanding archives and fetching remote data.
int stagingSpace(NSURL *location, uint64_t required) {
    if (!location) return 0;
    struct statfs volume{};
    if (statfs(location.fileSystemRepresentation, &volume)) return errno;
    if (!(volume.f_flags & MNT_LOCAL) || !volume.f_blocks) return 0;
    uint64_t reserve = std::min<uint64_t>(128 * 1024 * 1024, volume.f_blocks * volume.f_bsize / 20);
    uint64_t available = volume.f_bavail * volume.f_bsize;
    return available < reserve || available - reserve < required ? ENOSPC : 0;
}

StagingDirectory::StagingDirectory(NSURL *destination, NSError **error, bool beside) {
    if (beside) {
        NSString *name = [@".spiral-transfer-" stringByAppendingString:NSUUID.UUID.UUIDString];
        NSURL *candidate = [destination.URLByDeletingLastPathComponent URLByAppendingPathComponent:name
                                                                                       isDirectory:YES];
        if (mkdir(candidate.fileSystemRepresentation, 0700)) {
            if (error) *error = posixError(errno);
            return;
        }
        folder = candidate;
    } else {
        folder = [files() URLForDirectory:NSItemReplacementDirectory
                                 inDomain:NSUserDomainMask
                        appropriateForURL:destination
                                   create:YES
                                    error:error];
    }
    if (!folder) return;
    descriptor = open(folder.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC);
    if (descriptor < 0 || !current()) {
        if (error) *error = posixError(descriptor < 0 ? errno : ESTALE);
        folder = nil;
    }
}

bool StagingDirectory::current() const {
    struct stat original{}, now{};
    return folder && descriptor >= 0 && !fstat(descriptor, &original) &&
           !lstat(folder.fileSystemRepresentation, &now) && S_ISDIR(now.st_mode) &&
           now.st_dev == original.st_dev && now.st_ino == original.st_ino;
}

StagingDirectory::~StagingDirectory() {
    if (current()) [files() removeItemAtURL:folder error:nil];
    if (descriptor >= 0) close(descriptor);
}
