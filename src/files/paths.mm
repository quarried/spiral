#import "files/paths.hpp"
#include <fcntl.h>
#include <unistd.h>

NSString *identityFor(dev_t device, ino_t inode, mode_t type) {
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

BOOL outsideFolder(NSURL *source, NSURL *destinationFolder) {
    struct stat origin{}, here{};
    if (!source.fileSystemRepresentation || !destinationFolder.fileSystemRepresentation ||
        lstat(source.fileSystemRepresentation, &origin))
        return NO;
    if (!S_ISDIR(origin.st_mode)) return YES;
    constexpr int flags = O_SEARCH | O_DIRECTORY | O_CLOEXEC;
    int fd = open(destinationFolder.fileSystemRepresentation, flags);
    if (fd < 0) return NO;
    bool outside = false;
    if (!fstat(fd, &here)) {
        for (int depth = 0; depth < PATH_MAX; ++depth) {
            if (here.st_dev == origin.st_dev && here.st_ino == origin.st_ino) break;
            int parent = openat(fd, "..", flags);
            if (parent < 0) break;
            close(fd);
            fd = parent;
            struct stat previous = here;
            if (fstat(fd, &here)) break;
            if (here.st_dev == previous.st_dev && here.st_ino == previous.st_ino) {
                outside = true;
                break;
            }
        }
    }
    close(fd);
    return outside;
}
BOOL canRelocate(NSURL *url) {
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
BOOL canRelocateOnDisk(NSURL *url) {
    if (!canRelocate(url)) return NO;
    struct stat item{}, parent{};
    if (lstat(url.fileSystemRepresentation, &item)) return NO;
    if (!S_ISDIR(item.st_mode)) return YES;
    char path[PATH_MAX];
    if (!realpath(url.fileSystemRepresentation, path) ||
        !canRelocate(directoryURL([files() stringWithFileSystemRepresentation:path length:strlen(path)])))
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
    static NSString *home = [NSHomeDirectory() stringByAppendingPathComponent:@".Trash"];
    static NSString *contents = [home stringByAppendingString:@"/"];
    static NSString *volume = [NSString stringWithFormat:@"/.Trashes/%u", getuid()];
    static NSString *external = [volume stringByAppendingString:@"/"];
    NSString *path = url.path;
    if ([path hasPrefix:@"/System/Volumes/Data/"])
        path = [path substringFromIndex:[@"/System/Volumes/Data" length]];
    return [path isEqual:home] || [path hasPrefix:contents] || [path hasSuffix:volume] ||
           [path containsString:external];
}
BOOL canTrashOnDisk(NSURL *url) {
    if (!canRelocateOnDisk(url) || isTrashLocation(url)) return NO;
    char parent[PATH_MAX];
    if (!realpath(url.URLByDeletingLastPathComponent.fileSystemRepresentation, parent)) return NO;
    return !isTrashLocation(directoryURL([files() stringWithFileSystemRepresentation:parent
                                                                              length:strlen(parent)]));
}
BOOL validName(NSString *name) {
    return name.length && ![name isEqual:@"."] && ![name isEqual:@".."] && ![name containsString:@"/"] &&
           ![name containsString:[NSString stringWithFormat:@"%C", (unichar)0]] &&
           [name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 255;
}
NSString *nextName(NSURL *folder, NSString *name, NSMutableSet<NSString *> *reserved) {
    NSString *candidate = name;
    NSString *ext = name.pathExtension;
    for (NSUInteger i = 1; i < 10000; i++) {
        NSString *key = candidate.precomposedStringWithCanonicalMapping.lowercaseString;
        if (![reserved containsObject:key] && (!folder || !fileIdentity(childURL(folder, candidate)))) {
            [reserved addObject:key];
            return candidate;
        }
        candidate = [name.stringByDeletingPathExtension
            stringByAppendingString:i == 1 ? @" copy"
                                           : [NSString stringWithFormat:@" copy %lu", (unsigned long)i]];
        if (ext.length) candidate = [candidate stringByAppendingPathExtension:ext];
    }
    return nil;
}

NSString *fileRevision(NSURL *url) {
    struct stat st{};
    if (!url.fileSystemRepresentation || lstat(url.fileSystemRepresentation, &st)) return nil;
    return [NSString stringWithFormat:@"%@-%lld-%ld-%lld-%lld-%ld", identityFor(st.st_dev, st.st_ino, st.st_mode),
                                      (long long)st.st_ctimespec.tv_sec, st.st_ctimespec.tv_nsec,
                                      (long long)st.st_size, (long long)st.st_mtimespec.tv_sec,
                                      st.st_mtimespec.tv_nsec];
}

FileVersion::FileVersion(const struct stat &info)
    : device(info.st_dev), mode(info.st_mode), owner(info.st_uid), group(info.st_gid), inode(info.st_ino),
      size(info.st_size), modified(info.st_mtimespec), changed(info.st_ctimespec) {}

bool FileVersion::matches(const struct stat &now, bool renamed) const {
    auto equal = [](timespec a, timespec b) { return a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec; };
    return device == now.st_dev && mode == now.st_mode && owner == now.st_uid && group == now.st_gid &&
           inode == now.st_ino && size == now.st_size && equal(modified, now.st_mtimespec) &&
           (renamed || equal(changed, now.st_ctimespec));
}

NSError *posixError(int code) {
    return [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
}
