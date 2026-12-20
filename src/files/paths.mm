#import "files/paths.hpp"
#include <fcntl.h>
#include <unistd.h>

static NSString *identityFor(dev_t device, ino_t inode, mode_t type) {
    return [NSString stringWithFormat:@"%d-%llu-%d", device, (unsigned long long)inode, type & S_IFMT];
}
NSString *fileIdentity(NSURL *url) {
    struct stat st{};
    if (!url.fileSystemRepresentation || lstat(url.fileSystemRepresentation, &st)) return nil;
    return identityFor(st.st_dev, st.st_ino, st.st_mode);
}
// An entry is identified without following a link. Its parent, in contrast,
// must identify the directory that will actually receive the write.
NSString *directoryIdentity(NSURL *url) {
    struct stat st{};
    if (!url.fileSystemRepresentation || stat(url.fileSystemRepresentation, &st) || !S_ISDIR(st.st_mode))
        return nil;
    return identityFor(st.st_dev, st.st_ino, st.st_mode);
}

BOOL canTrashPath(NSURL *url) {
    static NSString *home = NSHomeDirectory();
    static NSSet *protectedPaths = [] {
        NSMutableSet *paths = [NSMutableSet setWithArray:@[
            @"/", @"/Applications", @"/System", @"/Library", @"/Users", @"/Users/Shared", @"/Volumes", @"/private",
            @"/bin", @"/sbin", @"/usr", @"/dev", @"/etc", @"/var", @"/tmp", @"/private/var", @"/private/etc",
            @"/private/tmp"
        ]];
        [paths addObject:home];
        for (NSString *name in @[
                 @".Trash", @"Desktop", @"Documents", @"Downloads", @"Library", @"Music", @"Movies", @"Pictures",
                 @"Public", @"Library/CloudStorage", @"Library/Mobile Documents"
             ])
            [paths addObject:[home stringByAppendingPathComponent:name]];
        return paths.copy;
    }();
    static NSString *data = @"/System/Volumes/Data";
    NSString *path = url.path;
    if (!url.isFileURL || !path.length || [path isEqual:data]) return NO;
    if ([path hasPrefix:@"/System/Volumes/Data/"]) path = [path substringFromIndex:data.length];
    if ([path hasSuffix:@"/.Trashes"] ||
        ([path containsString:@"/.Trashes/"] && [path.stringByDeletingLastPathComponent hasSuffix:@"/.Trashes"]))
        return NO;
    return ![protectedPaths containsObject:path] && ![home hasPrefix:[path stringByAppendingString:@"/"]];
}
static BOOL canTrashTarget(NSURL *url) {
    if (!canTrashPath(url)) return NO;
    struct stat item{}, parent{};
    if (lstat(url.fileSystemRepresentation, &item) || (item.st_flags & SF_DATALESS)) return NO;
    if (!S_ISDIR(item.st_mode)) return YES;
    char path[PATH_MAX];
    if (!realpath(url.fileSystemRepresentation, path) ||
        !canTrashPath(directoryURL([files() stringWithFileSystemRepresentation:path length:strlen(path)])))
        return NO;
    if (stat(url.URLByDeletingLastPathComponent.fileSystemRepresentation, &parent) ||
        item.st_dev != parent.st_dev || item.st_ino == parent.st_ino)
        return NO;
    static NSURL *home = files().homeDirectoryForCurrentUser;
    static NSURL *trash = childURL(home, @".Trash");
    for (NSURL *protectedFolder in @[ home, trash ]) {
        struct stat other{};
        if (!stat(protectedFolder.fileSystemRepresentation, &other) && other.st_dev == item.st_dev &&
            other.st_ino == item.st_ino)
            return NO;
    }
    return YES;
}
BOOL isTrashLocation(NSURL *url) {
    if (!url.isFileURL) return NO;
    for (NSString *component in url.pathComponents) {
        if ([component caseInsensitiveCompare:@".Trash"] == NSOrderedSame ||
            [component caseInsensitiveCompare:@".Trashes"] == NSOrderedSame)
            return YES;
    }
    return NO;
}
BOOL canTrashOnDisk(NSURL *url) {
    if (!canTrashTarget(url) || isTrashLocation(url)) return NO;
    char parent[PATH_MAX];
    if (!realpath(url.URLByDeletingLastPathComponent.fileSystemRepresentation, parent)) return NO;
    return !isTrashLocation(directoryURL([files() stringWithFileSystemRepresentation:parent
                                                                              length:strlen(parent)]));
}
NSString *fileRevision(NSURL *url) {
    struct stat st{};
    if (!url.fileSystemRepresentation || lstat(url.fileSystemRepresentation, &st)) return nil;
    return [NSString stringWithFormat:@"%@-%lld-%ld-%lld-%lld-%ld", identityFor(st.st_dev, st.st_ino, st.st_mode),
                                      (long long)st.st_ctimespec.tv_sec, st.st_ctimespec.tv_nsec,
                                      (long long)st.st_size, (long long)st.st_mtimespec.tv_sec,
                                      st.st_mtimespec.tv_nsec];
}

bool sameVersion(const struct stat &a, const struct stat &b) {
    auto equal = [](timespec a, timespec b) { return a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec; };
    return a.st_dev == b.st_dev && a.st_mode == b.st_mode && a.st_ino == b.st_ino && a.st_size == b.st_size &&
           equal(a.st_mtimespec, b.st_mtimespec) && equal(a.st_ctimespec, b.st_ctimespec);
}

NSError *posixError(int code) {
    return [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
}
