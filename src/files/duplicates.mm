#import "files/duplicates.hpp"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include "local_io.hpp"
#include <algorithm>
#include <chrono>
#include <cstring>
#include <sys/syslimits.h>
#include <unordered_map>

using namespace spiral;
using Clock = std::chrono::steady_clock;

namespace {
enum class Scope { Eligible, Protected, Unavailable };

bool excludedName(NSString *name) {
    if ([name caseInsensitiveCompare:@".Trash"] == NSOrderedSame ||
        [name caseInsensitiveCompare:@".Trashes"] == NSOrderedSame)
        return true;
    NSString *extension = name.pathExtension;
    if (!extension.length) return false;
    UTType *type = [UTType typeWithFilenameExtension:extension conformingToType:UTTypeDirectory];
    return [type conformsToType:UTTypePackage];
}

Scope checkFolder(NSURL *folder) {
    if (!folder.fileSystemRepresentation) return Scope::Unavailable;
    if (excludedName(folder.lastPathComponent)) return Scope::Protected;
    NSNumber *package = nil;
    if (![folder getResourceValue:&package forKey:NSURLIsPackageKey error:nil]) return Scope::Unavailable;
    return package.boolValue ? Scope::Protected : Scope::Eligible;
}

Scope checkFolderPath(NSURL *folder) {
    if (!folder.fileSystemRepresentation) return Scope::Unavailable;
    auto check = [](NSURL *path) {
        if (!path.fileSystemRepresentation) return Scope::Unavailable;
        if (rootGroup(path.fileSystemRepresentation) == CleanupGroup::Protected) return Scope::Protected;
        for (; path.pathComponents.count > 1; path = path.URLByDeletingLastPathComponent) {
            if (auto scope = checkFolder(path); scope != Scope::Eligible) return scope;
        }
        return Scope::Eligible;
    };
    if (auto scope = check(folder); scope != Scope::Eligible) return scope;
    char resolved[PATH_MAX];
    if (!realpath(folder.fileSystemRepresentation, resolved)) return Scope::Unavailable;
    if (!strcmp(resolved, folder.fileSystemRepresentation)) return Scope::Eligible;
    return check([NSURL fileURLWithFileSystemRepresentation:resolved isDirectory:YES relativeToURL:nil]);
}
}

@implementation SPDuplicateFile {
    struct stat _version;
}
- (instancetype)initWithScan:(const Scan &)scan item:(Item)item unread:(BOOL *)unread {
    *unread = YES;
    if (!(self = [super init])) return nil;
    auto path = pathOf(scan, *item.owner, item.entry);
    _url = [NSURL fileURLWithFileSystemRepresentation:path.c_str() isDirectory:NO relativeToURL:nil];
    const auto &file = *item.entry;
    if (!_url || lstat(path.c_str(), &_version) || !S_ISREG(_version.st_mode) || _version.st_nlink != 1 ||
        (_version.st_flags & SF_DATALESS) || uint64_t(_version.st_dev) != scan.device ||
        _version.st_ino != file.inode || _version.st_mtime != file.modified ||
        _version.st_mtimespec.tv_nsec != file.modifiedNanos ||
        uint64_t(_version.st_size) != scan.sizeOf(file, Measure::Logical))
        return nil;
    if (hasResourceFork(_url, unread)) return nil;
    *unread = YES;
    NSNumber *alias = nil;
    if (![_url getResourceValue:&alias forKey:NSURLIsAliasFileKey error:nil]) return nil;
    *unread = NO;
    if (alias.boolValue) return nil;
    _parent = item.owner->inode;
    _created = [NSDate dateWithTimeIntervalSince1970:_version.st_birthtimespec.tv_sec];
    _modified = [NSDate dateWithTimeIntervalSince1970:_version.st_mtime];
    return self;
}
- (NSString *)name {
    return leaf(_url);
}
- (uint64_t)bytes {
    return _version.st_size;
}
- (dev_t)device {
    return _version.st_dev;
}
- (ino_t)inode {
    return _version.st_ino;
}
- (BOOL)unchanged {
    LocalIO local;
    struct stat current{}, directory{};
    return !lstat(_url.fileSystemRepresentation, &current) && sameVersion(_version, current) &&
           current.st_nlink == 1 && !(current.st_flags & SF_DATALESS) &&
           !lstat(_url.URLByDeletingLastPathComponent.fileSystemRepresentation, &directory) &&
           S_ISDIR(directory.st_mode) && directory.st_dev == self.device && directory.st_ino == _parent &&
           !hasResourceFork(_url);
}
- (BOOL)compare:(SPDuplicateFile *)other cancelled:(SPCancelled)cancelled unread:(NSURL **)unread {
    auto failed = [&](NSURL *url) {
        if (unread) *unread = url;
        return NO;
    };
    if (!other || (self.device == other.device && self.inode == other.inode)) return NO;
    if (!self.unchanged) return failed(self.url);
    if (!other.unchanged) return failed(other.url);
    BOOL equal = equalContents(self.url, other.url, cancelled, unread);
    if (!self.unchanged) return failed(self.url);
    if (!other.unchanged) return failed(other.url);
    return equal;
}
- (BOOL)canMove {
    LocalIO local;
    return checkFolderPath(self.url.URLByDeletingLastPathComponent) == Scope::Eligible;
}
- (BOOL)matches:(SPDuplicateFile *)keeper cancelled:(SPCancelled)cancelled {
    LocalIO local;
    return self.canMove && keeper.canMove && [self compare:keeper cancelled:cancelled unread:nil];
}
@end

@implementation SPDuplicateGroup
- (instancetype)initWithCopies:(NSArray<SPDuplicateFile *> *)copies {
    if (!(self = [super init])) return nil;
    _copies = [copies sortedArrayUsingComparator:^NSComparisonResult(SPDuplicateFile *a, SPDuplicateFile *b) {
        NSComparisonResult order = [a.created compare:b.created];
        return order == NSOrderedSame ? [a.url.path localizedStandardCompare:b.url.path] : order;
    }];
    _bytesPerCopy = _copies.firstObject.bytes;
    return self;
}
@end

namespace {
bool excluded(const Directory &owner, const Entry &entry) {
    if (entry.folder->cleanup == CleanupGroup::Protected || entry.folder->unread) return true;
    std::string_view name = owner.name(entry);
    if (name.find('.') == name.npos) return false;
    @autoreleasepool {
        NSString *component = @(owner.name(entry));
        return component && excludedName(component);
    }
}
}

@implementation SPDuplicateScan {
    Clock::time_point _reported;
}
- (void)report:(SPScanProgress)progress filename:(const char *)name {
    if (!progress) return;
    auto now = Clock::now();
    if (now - _reported < std::chrono::milliseconds(120)) return;
    _reported = now;
    progress(_visited, _compared, @(name));
}
- (void)scan:(const Scan &)scan
       folder:(const Directory &)folder
    cancelled:(SPCancelled)cancelled
     progress:(SPScanProgress)progress {
    LocalIO local;
    _groups = @[];
    _blockedReason = nil;
    _visited = _compared = 0;
    _skipped = folder.skipped;
    _reported = {};
    const auto path = pathOf(scan, folder);
    NSURL *root = [NSURL fileURLWithFileSystemRepresentation:path.c_str() isDirectory:YES relativeToURL:nil];
    auto scope = folder.cleanup == CleanupGroup::Protected ? Scope::Protected
                 : folder.unread                           ? Scope::Unavailable
                                                           : checkFolderPath(root);
    if (scope != Scope::Eligible) {
        _blockedReason = scope == Scope::Protected ? @"This folder is excluded from duplicate review."
                                                   : @"This folder could not be checked.";
        return;
    }
    std::unordered_map<const Directory *, Scope> checked{{&folder, Scope::Eligible}};
    auto candidate = [&](Item item) {
        // Check only directories containing equal-length candidates. Reuse the
        // result for their siblings so large scans don't stat every directory.
        std::vector<const Directory *> pending;
        auto *dir = item.owner;
        auto known = checked.find(dir);
        while (known == checked.end()) {
            pending.push_back(dir);
            dir = dir->parent;
            known = checked.find(dir);
        }
        auto result = known->second;
        for (auto where = pending.rbegin(); where != pending.rend(); ++where) {
            if (result == Scope::Eligible) {
                const auto path = pathOf(scan, **where);
                result = checkFolder([NSURL fileURLWithFileSystemRepresentation:path.c_str()
                                                                    isDirectory:YES
                                                                  relativeToURL:nil]);
            }
            checked.emplace(*where, result);
        }
        if (result != Scope::Eligible) {
            if (result == Scope::Unavailable) ++_skipped;
            return (SPDuplicateFile *)nil;
        }
        BOOL unread = NO;
        auto *file = [[SPDuplicateFile alloc] initWithScan:scan item:item unread:&unread];
        if (unread) ++_skipped;
        return file;
    };
    // Use the existing index. Only equal-length candidates need any disk I/O.
    std::vector<Item> candidates;
    std::vector<const Directory *> stack{&folder};
    while (!stack.empty()) {
        auto *dir = stack.back();
        stack.pop_back();
        for (const auto &entry : dir->items) {
            if (cancelled && cancelled()) return;
            if (!(++_visited % 1024)) [self report:progress filename:dir->name(entry)];
            if (entry.folder) {
                if (!excluded(*dir, entry)) stack.push_back(entry.folder.get());
            } else if (entry.regular && !entry.linked && !dir->isOffline(entry) &&
                       scan.sizeOf(entry, Measure::Logical)) {
                candidates.push_back({dir, &entry});
            }
        }
    }
    auto size = [&](Item item) { return scan.sizeOf(*item.entry, Measure::Logical); };
    std::sort(candidates.begin(), candidates.end(), [&](Item a, Item b) { return size(a) > size(b); });
    NSMutableArray<SPDuplicateGroup *> *groups = [NSMutableArray new];
    for (size_t start = 0, end; start < candidates.size(); start = end) {
        if (cancelled && cancelled()) return;
        end = start + 1;
        while (end < candidates.size() && size(candidates[start]) == size(candidates[end])) ++end;
        if (end == start + 1) continue;
        @autoreleasepool {
            // For a pair, a single comparison can stop at the first difference.
            // Hashing both files would read even unrelated large images in full.
            if (end == start + 2) {
                auto left = candidates[start], right = candidates[start + 1];
                SPDuplicateFile *a = candidate(left);
                SPDuplicateFile *b = candidate(right);
                if (!a || !b) continue;
                _compared += 2;
                NSURL *unread = nil;
                if ([a compare:b
                        cancelled:^BOOL {
                            [self report:progress filename:left.owner->name(*left.entry)];
                            return cancelled && cancelled();
                        }
                           unread:&unread])
                    [groups addObject:[[SPDuplicateGroup alloc] initWithCopies:@[ a, b ]]];
                else if (unread)
                    ++_skipped;
                continue;
            }
            NSMutableDictionary<NSString *, NSMutableArray<SPDuplicateFile *> *> *digests =
                [NSMutableDictionary new];
            for (size_t index = start; index < end; ++index) {
                @autoreleasepool {
                    if (cancelled && cancelled()) return;
                    Item item = candidates[index];
                    SPDuplicateFile *file = candidate(item);
                    if (!file) continue;
                    ++_compared;
                    NSString *digest = sha256(
                        file.url,
                        ^BOOL {
                            [self report:progress filename:item.owner->name(*item.entry)];
                            return cancelled && cancelled();
                        },
                        nil);
                    if (!digest || !file.unchanged) {
                        ++_skipped;
                        continue;
                    }
                    if (!digests[digest]) digests[digest] = [NSMutableArray new];
                    [digests[digest] addObject:file];
                }
            }
            // Hashes only narrow the candidates. Verify the bytes before presenting a match.
            for (NSMutableArray<SPDuplicateFile *> *copies in digests.objectEnumerator) {
                while (copies.count > 1) {
                    SPDuplicateFile *first = copies.lastObject;
                    [copies removeLastObject];
                    NSMutableArray *verified = [NSMutableArray arrayWithObject:first];
                    BOOL firstUnread = NO;
                    for (NSUInteger index = copies.count; index-- > 0;) {
                        if (cancelled && cancelled()) return;
                        SPDuplicateFile *file = copies[index];
                        NSURL *unread = nil;
                        if ([first compare:file cancelled:cancelled unread:&unread]) {
                            [verified addObject:file];
                            [copies removeObjectAtIndex:index];
                        } else if (unread) {
                            ++_skipped;
                            if ([unread isEqual:first.url]) {
                                firstUnread = YES;
                                break;
                            }
                            [copies removeObjectAtIndex:index];
                        }
                    }
                    if (verified.count > 1 && !firstUnread && !first.unchanged) {
                        firstUnread = YES;
                        ++_skipped;
                    }
                    if (firstUnread) {
                        [verified removeObjectAtIndex:0];
                        [copies addObjectsFromArray:verified];
                    } else if (verified.count > 1) {
                        [groups addObject:[[SPDuplicateGroup alloc] initWithCopies:verified]];
                    }
                }
            }
        }
    }
    if (cancelled && cancelled()) return;
    _groups = [groups sortedArrayUsingComparator:^NSComparisonResult(SPDuplicateGroup *a, SPDuplicateGroup *b) {
        uint64_t left = a.bytesPerCopy * (a.copies.count - 1), right = b.bytesPerCopy * (b.copies.count - 1);
        if (left != right) return left > right ? NSOrderedAscending : NSOrderedDescending;
        return [a.copies.firstObject.url.path localizedStandardCompare:b.copies.firstObject.url.path];
    }];
}
@end
