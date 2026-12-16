#import "files/verification.hpp"
#include <CommonCrypto/CommonDigest.h>
#include <algorithm>
#include <cstring>
#include <dirent.h>
#include <fcntl.h>
#include <fts.h>
#include <string>
#include <sys/acl.h>
#include <sys/xattr.h>
#include <unistd.h>
#include <vector>

namespace {
struct Pair {
    NSURL *source, *destination;
};

NSSet<NSString *> *names(NSURL *directory, SPCancelled cancelled) {
    int fd = open(directory.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return nil;
    DIR *stream = fdopendir(fd);
    if (!stream) {
        close(fd);
        return nil;
    }
    NSMutableSet *result = [NSMutableSet new];
    while (!cancelled()) {
        errno = 0;
        auto entry = readdir(stream);
        if (!entry) {
            if (errno) result = nil;
            break;
        }
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        NSString *name = [files() stringWithFileSystemRepresentation:entry->d_name length:entry->d_namlen];
        if (!name || [result containsObject:name]) {
            result = nil;
            break;
        }
        [result addObject:name];
    }
    closedir(stream);
    return result;
}

struct Devices {
    dev_t source, destination;
};

struct VerifiedItem {
    NSString *relative;
    FileVersion source, copy;
};

// Compare ordered access rules without resolving account names or using a
// textual representation. An unreadable ACL is different from an absent ACL.
bool accessRules(NSURL *item, std::vector<unsigned char> &bytes) {
    acl_t acl = acl_get_link_np(item.fileSystemRepresentation, ACL_TYPE_EXTENDED);
    if (!acl) return errno == ENOENT || errno == ENOTSUP;
    ssize_t length = acl_size(acl);
    bool readable = length > 0 && length <= 1024 * 1024;
    if (readable) {
        bytes.resize(length);
        readable = acl_copy_ext(bytes.data(), acl, length) == length;
    }
    acl_free(acl);
    return readable;
}

bool sameAccess(const Pair &pair, const struct stat &left, const struct stat &right) {
    if (S_ISLNK(left.st_mode)) return true;
    if (left.st_uid != right.st_uid || left.st_gid != right.st_gid || left.st_mode != right.st_mode) return false;
    std::vector<unsigned char> from, to;
    return accessRules(pair.source, from) && accessRules(pair.destination, to) && from == to;
}

// Finder tags, comments and application attributes carry user data. Per-volume
// bookkeeping such as provenance, last access and compression need not match.
bool attributeNames(const char *path, std::vector<std::string> &names) {
    char small[512];
    char *data = small;
    std::vector<char> extra;
    ssize_t size = listxattr(path, data, sizeof(small), XATTR_NOFOLLOW);
    if (size < 0 && errno == ERANGE) {
        size = listxattr(path, nullptr, 0, XATTR_NOFOLLOW);
        if (size <= 0 || size > 1024 * 1024) return false;
        extra.resize(size);
        data = extra.data();
        size = listxattr(path, data, extra.size(), XATTR_NOFOLLOW);
    }
    if (size < 0) return errno == ENOTSUP;
    for (ssize_t offset = 0; offset < size;) {
        const char *name = data + offset;
        size_t length = strnlen(name, size - offset);
        if (!length || length >= size_t(size - offset)) return false;
        offset += length + 1;
        std::string_view key(name, length);
        if (key.find("com.apple.") != 0 || key.find("com.apple.metadata:") == 0 || key == XATTR_FINDERINFO_NAME ||
            key == "com.apple.TextEncoding" || key == "com.apple.quarantine")
            names.emplace_back(name, length);
    }
    std::sort(names.begin(), names.end());
    return true;
}

bool sameMetadata(const Pair &pair, SPCancelled cancelled) {
    const char *from = pair.source.fileSystemRepresentation, *to = pair.destination.fileSystemRepresentation;
    std::vector<std::string> left, right;
    if (!attributeNames(from, left) || !attributeNames(to, right) || left != right) return false;
    for (const auto &key : left) {
        if (cancelled()) return false;
        ssize_t size = getxattr(from, key.c_str(), nullptr, 0, 0, XATTR_NOFOLLOW);
        if (size < 0 || size > 16 * 1024 * 1024 ||
            getxattr(to, key.c_str(), nullptr, 0, 0, XATTR_NOFOLLOW) != size)
            return false;
        if (!size) continue;
        std::vector<char> bytes(2 * size);
        if (getxattr(from, key.c_str(), bytes.data(), size, 0, XATTR_NOFOLLOW) != size ||
            getxattr(to, key.c_str(), bytes.data() + size, size, 0, XATTR_NOFOLLOW) != size ||
            memcmp(bytes.data(), bytes.data() + size, size))
            return false;
    }
    return true;
}

BOOL compare(const Pair &pair, Devices devices, std::vector<Pair> &pending, SPCancelled cancelled,
             struct stat &left, struct stat &right, BOOL syncTarget) {
    if (lstat(pair.source.fileSystemRepresentation, &left) ||
        lstat(pair.destination.fileSystemRepresentation, &right) ||
        (left.st_mode & S_IFMT) != (right.st_mode & S_IFMT) || devices.source != left.st_dev ||
        devices.destination != right.st_dev || !sameMetadata(pair, cancelled))
        return NO;
    if (S_ISREG(left.st_mode)) return equalContents(pair.source, pair.destination, cancelled, nil, syncTarget);
    if (S_ISLNK(left.st_mode)) {
        NSString *target = [files() destinationOfSymbolicLinkAtPath:pair.source.path error:nil];
        return [target isEqual:[files() destinationOfSymbolicLinkAtPath:pair.destination.path error:nil]];
    }
    if (!S_ISDIR(left.st_mode)) return NO;
    NSSet *children = names(pair.source, cancelled);
    if (!children || ![children isEqual:names(pair.destination, cancelled)]) return NO;
    for (NSString *name in children) {
        if (cancelled()) return NO;
        pending.push_back({childURL(pair.source, name), childURL(pair.destination, name)});
    }
    return YES;
}
}

BOOL emptyDirectory(NSURL *folder) {
    NSSet *entries = names(folder, ^BOOL {
        return NO;
    });
    return entries && entries.count == 0;
}

// The parent directory's timestamp doesn't change when an existing child is
// edited. Keep a fixed-size digest of the subtree's names and file versions.
// Exclude the root itself, which acquires a new ctime when published.
NSData *contentsRevision(NSURL *folder, SPCancelled cancelled) {
    struct stat root{}, after{};
    const char *path = folder.fileSystemRepresentation;
    if (!path || lstat(path, &root) || !S_ISDIR(root.st_mode)) return nil;
    char *paths[] = {const_cast<char *>(path), nullptr};
    auto byName = [](const FTSENT **a, const FTSENT **b) { return strcmp((*a)->fts_name, (*b)->fts_name); };
    FTS *tree = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, byName);
    if (!tree) return nil;
    CC_SHA256_CTX digest;
    CC_SHA256_Init(&digest);
    bool complete = false;
    while (!(cancelled && cancelled())) {
        errno = 0;
        FTSENT *item = fts_read(tree);
        if (!item) {
            complete = !errno;
            break;
        }
        if (item->fts_info == FTS_DP) continue;
        if (item->fts_info != FTS_D && item->fts_info != FTS_F && item->fts_info != FTS_SL &&
            item->fts_info != FTS_SLNONE)
            break;
        if (item->fts_level == 0) continue;
        const auto &st = *item->fts_statp;
        if (st.st_dev != root.st_dev) break;
        auto add = [&](const auto &field) { CC_SHA256_Update(&digest, &field, sizeof(field)); };
        add(item->fts_level);
        CC_SHA256_Update(&digest, item->fts_name, item->fts_namelen + 1);
        add(st.st_ino);
        add(st.st_mode);
        add(st.st_size);
        add(st.st_mtimespec);
        add(st.st_ctimespec);
    }
    if (fts_close(tree) || !complete || lstat(path, &after) || !sameVersion(root, after)) return nil;
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(bytes, &digest);
    return [NSData dataWithBytes:bytes length:sizeof(bytes)];
}

@implementation SPCopyVerification {
    NSURL *_source;
    std::vector<VerifiedItem> _versions;
}

- (BOOL)check:(NSURL *)source
         against:(NSURL *)copy
    trackChanges:(BOOL)track
       cancelled:(SPCancelled)cancelled
           error:(NSError **)error {
    _versions.clear();
    _source = source;
    NSUInteger prefix = source.path.length + 1;
    struct stat root{}, target{};
    if (lstat(source.fileSystemRepresentation, &root) || lstat(copy.fileSystemRepresentation, &target)) {
        if (error) *error = posixError(errno);
        return NO;
    }
    if (!cancelled)
        cancelled = ^BOOL {
            return NO;
        };
    const Devices devices{root.st_dev, target.st_dev};
    std::vector<Pair> pending{{source, copy}};
    NSURL *failed = nil;
    BOOL permissions = NO;
    while (!pending.empty()) {
        @autoreleasepool {
            Pair pair = pending.back();
            pending.pop_back();
            struct stat left{}, right{};
            if (cancelled() || !compare(pair, devices, pending, cancelled, left, right, self.syncTarget)) {
                failed = pair.source;
                break;
            }
            if ((track || self.syncTarget) && !sameAccess(pair, left, right)) {
                permissions = YES;
                failed = pair.source;
                break;
            }
            if (track) {
                NSString *relative = _versions.empty() ? @"" : [pair.source.path substringFromIndex:prefix];
                _versions.push_back({relative, FileVersion(left), FileVersion(right)});
            }
        }
    }
    if (!failed) return YES;
    _versions.clear();
    if (error) {
        NSString *message = permissions ? [@"Couldn’t preserve ownership or permissions. The original was kept at "
                                              stringByAppendingString:failed.path]
                                        : [@"Couldn’t verify the copy of " stringByAppendingString:failed.path];
        *error = cancelled()
                     ? posixError(ECANCELED)
                     : [NSError errorWithDomain:@"Spiral" code:2 userInfo:@{NSLocalizedDescriptionKey : message}];
    }
    return NO;
}

// A nested file can change while the rest of a large transfer is verified.
// Only the published root was renamed, so only its change time may differ.
- (BOOL)unchangedAt:(NSURL *)destination cancelled:(SPCancelled)cancelled {
    for (const VerifiedItem &item : _versions) {
        @autoreleasepool {
            if (cancelled && cancelled()) return NO;
            bool root = !item.relative.length;
            NSURL *source = root ? _source : childURL(_source, item.relative);
            NSURL *target = root ? destination : childURL(destination, item.relative);
            struct stat original{}, published{};
            if (lstat(source.fileSystemRepresentation, &original) || !item.source.matches(original) ||
                lstat(target.fileSystemRepresentation, &published) || !item.copy.matches(published, root))
                return NO;
        }
    }
    return !_versions.empty();
}
@end
