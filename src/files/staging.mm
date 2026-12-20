#import "files/staging.hpp"
#include <fcntl.h>
#include <unistd.h>

StagingDirectory::StagingDirectory(NSURL *destination, NSError **error) {
    folder = [files() URLForDirectory:NSItemReplacementDirectory
                             inDomain:NSUserDomainMask
                    appropriateForURL:destination
                               create:YES
                                error:error];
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
    if (!keep && current()) [files() removeItemAtURL:folder error:nil];
    if (descriptor >= 0) close(descriptor);
}
