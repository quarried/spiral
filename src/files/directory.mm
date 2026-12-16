#import "files/catalog.hpp"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <array>
#include <cstring>
#include <dirent.h>
#include <fcntl.h>
#include <sys/attr.h>
#include <sys/mount.h>
#include <sys/vnode.h>
#include <unistd.h>

namespace {
// The kernel packs attributes on four-byte boundaries. Read only fields present
// in this particular record, including when the volume omits optional metadata.
struct Record {
    const char *cursor, *end;
    bool valid = true;
    template <class T> T take() {
        T value{};
        if (size_t(end - cursor) < sizeof(T)) {
            valid = false;
            return value;
        }
        std::memcpy(&value, cursor, sizeof(T));
        cursor += sizeof(T);
        return value;
    }
    NSString *name() {
        const char *base = cursor;
        auto ref = take<attrreference_t>();
        if (!valid || ref.attr_dataoffset < 0 || ref.attr_dataoffset > end - base || ref.attr_length < 2 ||
            ref.attr_length > end - base - ref.attr_dataoffset)
            return nil;
        const char *bytes = base + ref.attr_dataoffset;
        if (bytes[ref.attr_length - 1] || memchr(bytes, '/', ref.attr_length - 1) ||
            memchr(bytes, 0, ref.attr_length - 1))
            return nil;
        return [files() stringWithFileSystemRepresentation:bytes length:ref.attr_length - 1];
    }
};

NSDate *date(timespec value) {
    return [NSDate dateWithTimeIntervalSinceReferenceDate:(double(value.tv_sec) - NSTimeIntervalSince1970) +
                                                          value.tv_nsec * 1e-9];
}

NSString *kind(NSString *ext, NSMutableDictionary *kinds) {
    if (!ext.length) return @"File";
    NSString *description = kinds[ext];
    if (!description) {
        static NSCache *descriptions = [] {
            NSCache *cache = [NSCache new];
            cache.countLimit = 512;
            return cache;
        }();
        description = [descriptions objectForKey:ext];
        if (!description) {
            UTType *type = [UTType typeWithFilenameExtension:ext];
            description = type.localizedDescription ?: [ext.uppercaseString stringByAppendingString:@" File"];
            [descriptions setObject:description forKey:ext];
        }
        kinds[ext] = description;
    }
    return description;
}

SPNode *nodeFor(Record &record, NSURL *directory, BOOL hidden, BOOL remote, BOOL provider,
                NSMutableDictionary *kinds, BOOL *skip) {
    auto a = record.take<attribute_set_t>();
    auto common = a.commonattr;
    if ((common & ATTR_CMN_ERROR) && record.take<uint32_t>()) return nil;
    if (!(common & ATTR_CMN_NAME)) return nil;
    NSString *name = record.name();
    if (!name) return nil;
    BOOL dot = [name hasPrefix:@"."];
    if ((dot && !hidden) || [name isEqual:@"."] || [name isEqual:@".."]) {
        *skip = YES;
        return nil;
    }
    constexpr auto required = ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_FILEID | ATTR_CMN_MODTIME;
    if ((common & required) != required) return [SPNode read:childURL(directory, name)];
    auto device = record.take<dev_t>();
    auto type = record.take<fsobj_type_t>();
    auto created = common & ATTR_CMN_CRTIME ? record.take<timespec>() : timespec{};
    auto modified = record.take<timespec>();
    auto changed = common & ATTR_CMN_CHGTIME ? record.take<timespec>() : timespec{};
    unsigned finder = 0;
    if (common & ATTR_CMN_FNDRINFO) {
        auto info = record.take<std::array<uint8_t, 32>>();
        finder = (unsigned(info[8]) << 8) | info[9];
    }
    auto flags = common & ATTR_CMN_FLAGS ? record.take<uint32_t>() : 0;
    auto inode = record.take<uint64_t>();
    auto added = common & ATTR_CMN_ADDEDTIME ? record.take<timespec>() : timespec{};
    BOOL mount = (a.dirattr & ATTR_DIR_MOUNTSTATUS) && (record.take<uint32_t>() & DIR_MNTSTATUS_MNTPOINT);
    auto allocated = a.fileattr & ATTR_FILE_ALLOCSIZE ? record.take<off_t>() : 0;
    auto length = a.fileattr & ATTR_FILE_DATALENGTH ? record.take<off_t>() : 0;
    if (!record.valid) return nil;
    BOOL invisible = dot || (flags & UF_HIDDEN) || (finder & 0x4000);
    if (!hidden && invisible) {
        *skip = YES;
        return nil;
    }
    BOOL folder = type == VDIR;
    NSURL *url = [directory URLByAppendingPathComponent:name isDirectory:folder];
    NSString *ext = name.pathExtension.lowercaseString;
    SPNode *node;
    if (mount || !inode || (flags & SF_DATALESS) || (finder & 0xa000) ||
        (folder ? ext.length != 0 : type != VREG || !(a.fileattr & ATTR_FILE_DATALENGTH))) {
        // Launch Services handles packages, file aliases, mounted volumes and provider placeholders.
        node = [SPNode read:url];
    } else {
        node = [SPNode new];
        node.url = url;
        node.name = name;
        node.kind = folder ? @"Folder" : kind(ext, kinds);
        node.folder = folder;
        node.hidden = invisible;
        node.modified = date(modified);
        node.changeTime = nanoseconds(changed);
        node.created = created.tv_sec ? date(created) : node.modified;
        node.added = added.tv_sec ? date(added) : node.created;
        node.size = @(length);
        node.allocated = @(allocated);
        node.identity = identityFor(device, inode, folder ? S_IFDIR : S_IFREG);
    }
    node.cloud = node.cloud || provider;
    node.unavailable = node.unavailable || (flags & SF_DATALESS);
    node.mount = node.mount || mount;
    if (common & ATTR_CMN_FNDRINFO) node.label = (finder >> 1) & 7;
    node.remote = node.remote || remote;
    node.customIcon = (finder & 0x0400) != 0;
    return node;
}

NSError *directoryError(NSURL *url, int code) {
    return [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:@{NSFilePathErrorKey : url.path}];
}

DirectoryResult fallback(int fd, NSURL *directory, BOOL hidden, BOOL remote, SPVisitor visit,
                         SPCancelled cancelled) {
    DirectoryResult result;
    DIR *list = fdopendir(fd);
    if (!list) {
        result.error = directoryError(directory, errno);
        close(fd);
        return result;
    }
    while (!cancelled()) {
        @autoreleasepool {
            errno = 0;
            auto entry = readdir(list);
            if (!entry) {
                if (errno) result.error = directoryError(directory, errno);
                break;
            }
            if ((!hidden && entry->d_name[0] == '.') || !strcmp(entry->d_name, ".") ||
                !strcmp(entry->d_name, ".."))
                continue;
            NSString *name = [files() stringWithFileSystemRepresentation:entry->d_name length:entry->d_namlen];
            SPNode *node = name ? [SPNode read:childURL(directory, name)] : nil;
            if (!node) {
                ++result.skipped;
                continue;
            }
            node.remote = node.remote || remote;
            if ((hidden || !node.hidden) && !visit(node)) break;
        }
    }
    closedir(list);
    return result;
}
}

DirectoryResult readDirectory(NSURL *directory, BOOL root, BOOL hidden, NSMutableDictionary *kinds,
                              SPVisitor visit, SPCancelled cancelled) {
    DirectoryResult result;
    if (cancelled()) return result;
    int fd =
        open(directory.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC | (root ? 0 : O_NOFOLLOW));
    if (fd == -1) {
        result.error = directoryError(directory, errno);
        return result;
    }
    struct statfs volume{};
    BOOL remote = fstatfs(fd, &volume) == 0 && !(volume.f_flags & MNT_LOCAL);
    BOOL iCloud = [directory.path containsString:@"/Library/Mobile Documents/"];
    BOOL provider = iCloud || [directory.path containsString:@"/Library/CloudStorage/"];
    struct attrlist attributes{};
    attributes.bitmapcount = ATTR_BIT_MAP_COUNT;
    attributes.commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_ERROR | ATTR_CMN_NAME | ATTR_CMN_DEVID |
                            ATTR_CMN_OBJTYPE | ATTR_CMN_CRTIME | ATTR_CMN_MODTIME | ATTR_CMN_CHGTIME |
                            ATTR_CMN_FNDRINFO | ATTR_CMN_FLAGS | ATTR_CMN_FILEID | ATTR_CMN_ADDEDTIME;
    attributes.dirattr = ATTR_DIR_MOUNTSTATUS;
    attributes.fileattr = ATTR_FILE_ALLOCSIZE | ATTR_FILE_DATALENGTH;
    alignas(8) char buffer[64 * 1024];
    BOOL started = NO, more = YES;
    while (more && !cancelled()) {
        int count = getattrlistbulk(fd, &attributes, buffer, sizeof(buffer), 0);
        if (count < 0) {
            if (errno == EINTR) continue;
            if (!started) {
                return fallback(fd, directory, hidden, remote, visit, cancelled);
            }
            result.error = directoryError(directory, errno);
            break;
        }
        if (!count) break;
        started = YES;
        const char *next = buffer;
        for (int i = 0; i < count && more; ++i) {
            @autoreleasepool {
                if (cancelled()) {
                    more = NO;
                    break;
                }
                Record record{next, buffer + sizeof(buffer)};
                auto size = record.take<uint32_t>();
                if (size < sizeof(uint32_t) + sizeof(attribute_set_t) || size > record.end - next) {
                    result.error = directoryError(directory, EIO);
                    more = NO;
                    break;
                }
                record.end = (next += size);
                BOOL skip = NO;
                SPNode *item = nodeFor(record, directory, hidden, remote, provider, kinds, &skip);
                if (item) {
                    if (iCloud && !item.ubiquitous && ![item.name hasSuffix:@".nosync"]) item.ubiquitous = YES;
                    if (!item.mount && (volume.f_flags & MNT_RDONLY)) item.readOnly = YES;
                    if (hidden || !item.hidden) more = visit(item);
                } else if (!skip) {
                    ++result.skipped;
                }
            }
        }
    }
    close(fd);
    return result;
}
