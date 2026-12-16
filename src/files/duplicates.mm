#import "files/duplicates.hpp"
#include <chrono>

@implementation SPDuplicateGroup {
    NSDictionary<NSString *, NSString *> *_revisions;
    NSDictionary<NSString *, NSString *> *_parents;
}

- (instancetype)initWithCopies:(NSArray<SPNode *> *)copies
                     revisions:(NSDictionary<NSString *, NSString *> *)revisions {
    if (!(self = [super init])) return nil;
    _copies = [copies sortedArrayUsingComparator:^NSComparisonResult(SPNode *a, SPNode *b) {
        NSComparisonResult order = [a.created compare:b.created];
        return order == NSOrderedSame ? [a.url.path localizedStandardCompare:b.url.path] : order;
    }];
    _bytesPerCopy = _copies.firstObject.size.unsignedLongLongValue;
    NSMutableDictionary *stamps = [NSMutableDictionary new];
    NSMutableDictionary *parents = [NSMutableDictionary new];
    for (SPNode *item in copies) {
        stamps[item.identity] = revisions[item.identity];
        parents[item.identity] = directoryIdentity(item.url.URLByDeletingLastPathComponent);
    }
    _revisions = stamps.copy;
    _parents = parents.copy;
    return self;
}

- (SPChange *)trash:(SPNode *)copy keeping:(SPNode *)keeper {
    if (copy == keeper || ![_copies containsObject:copy] || ![_copies containsObject:keeper]) return nil;
    SPChange *change = [SPChange new];
    change.action = SPTrash;
    change.source = copy.url;
    change.identity = copy.identity;
    change.sourceParentIdentity = _parents[copy.identity];
    change.sourceRevision = _revisions[copy.identity];
    change.keepURL = keeper.url;
    change.keepRevision = _revisions[keeper.identity];
    return change;
}
@end

namespace {
using Candidates = NSMutableDictionary<NSNumber *, NSMutableArray<NSURL *> *>;
using Clock = std::chrono::steady_clock;

BOOL eligible(NSURL *url, uint64_t size) {
    struct stat info{};
    return !lstat(url.fileSystemRepresentation, &info) && S_ISREG(info.st_mode) && info.st_nlink == 1 &&
           !(info.st_flags & SF_DATALESS) && uint64_t(info.st_size) == size && !hasResourceFork(url);
}
}

@implementation SPDuplicateScan {
    Clock::time_point _reported;
}

- (void)report:(SPScanProgress)progress url:(NSURL *)url {
    if (!progress) return;
    auto now = Clock::now();
    if (now - _reported < std::chrono::milliseconds(120)) return;
    _reported = now;
    progress(_visited, _compared, leaf(url));
}

- (Candidates *)collect:(NSURL *)folder
                 hidden:(BOOL)hidden
              cancelled:(SPCancelled)cancelled
               progress:(SPScanProgress)progress {
    Candidates *sizes = [NSMutableDictionary new];
    NSMutableArray<NSURL *> *stack = [NSMutableArray arrayWithObject:folder];
    NSMutableDictionary *kinds = [NSMutableDictionary new];
    NSMutableSet *seen = [NSMutableSet new];
    NSString *root = fileIdentity(folder);
    if (root) [seen addObject:root];
    while (stack.count && !cancelled()) {
        @autoreleasepool {
            NSURL *directory = stack.lastObject;
            [stack removeLastObject];
            DirectoryResult result = readDirectory(
                directory, directory == folder, hidden, kinds,
                ^BOOL(SPNode *item) {
                    ++self->_visited;
                    [self report:progress url:item.url];
                    if (item.mount || item.unavailable || item.alias || item.package || item.link) return YES;
                    if (item.folder) {
                        if (![seen containsObject:item.identity] && ![item.name isEqual:@".Trash"] &&
                            ![item.name isEqual:@".Trashes"] && ![item.name hasPrefix:@".spiral-transfer-"]) {
                            [seen addObject:item.identity];
                            [stack addObject:item.url];
                        }
                    } else if (item.size.unsignedLongLongValue) {
                        NSMutableArray *bucket = sizes[item.size];
                        if (!bucket) sizes[item.size] = bucket = [NSMutableArray new];
                        [bucket addObject:item.url];
                    }
                    return YES;
                },
                cancelled);
            _skipped += result.skipped;
            if (result.error) {
                if (directory == folder)
                    _error = result.error;
                else
                    ++_skipped;
            }
        }
    }
    return sizes;
}

- (void)match:(NSArray<NSURL *> *)candidates
         size:(uint64_t)size
       groups:(NSMutableArray<SPDuplicateGroup *> *)groups
    cancelled:(SPCancelled)cancelled
     progress:(SPScanProgress)progress {
    NSMutableDictionary<NSString *, NSMutableArray<SPNode *> *> *digests = [NSMutableDictionary new];
    NSMutableDictionary<NSString *, NSString *> *revisions = [NSMutableDictionary new];
    for (NSURL *url in candidates) {
        @autoreleasepool {
            if (cancelled()) return;
            if (!eligible(url, size)) continue;
            NSString *stamp = fileRevision(url);
            ++_compared;
            NSString *digest = sha256(
                url,
                ^BOOL {
                    [self report:progress url:url];
                    return cancelled();
                },
                nil);
            SPNode *file = digest ? [SPNode read:url] : nil;
            if (!file || file.alias || ![stamp isEqual:fileRevision(url)]) {
                ++_skipped;
                continue;
            }
            if (revisions[file.identity]) continue;
            revisions[file.identity] = stamp;
            NSMutableArray *matches = digests[digest];
            if (!matches) digests[digest] = matches = [NSMutableArray new];
            [matches addObject:file];
        }
    }
    // Hashes only narrow the candidates. Verify the bytes before presenting a match.
    for (NSArray<SPNode *> *matches in digests.objectEnumerator) {
        if (cancelled()) return;
        if (matches.count < 2) continue;
        SPNode *first = matches.firstObject;
        NSMutableArray *verified = [NSMutableArray arrayWithObject:first];
        for (SPNode *copy in matches) {
            if (copy == first) continue;
            if (cancelled()) return;
            if (equalContents(first.url, copy.url, cancelled, nil) &&
                [revisions[copy.identity] isEqual:fileRevision(copy.url)])
                [verified addObject:copy];
            else
                ++_skipped;
        }
        if (verified.count > 1 && [revisions[first.identity] isEqual:fileRevision(first.url)])
            [groups addObject:[[SPDuplicateGroup alloc] initWithCopies:verified revisions:revisions]];
    }
}

- (void)scan:(NSURL *)folder
       hidden:(BOOL)hidden
    cancelled:(SPCancelled)cancelled
     progress:(SPScanProgress)progress {
    _groups = @[];
    _visited = _compared = _skipped = 0;
    _error = nil;
    _reported = {};
    Candidates *sizes = [self collect:folder hidden:hidden cancelled:cancelled progress:progress];
    NSMutableArray<SPDuplicateGroup *> *groups = [NSMutableArray new];
    for (NSNumber *size in sizes) {
        @autoreleasepool {
            if (cancelled()) return;
            if (sizes[size].count < 2) continue;
            [self match:sizes[size]
                     size:size.unsignedLongLongValue
                   groups:groups
                cancelled:cancelled
                 progress:progress];
        }
    }
    if (cancelled()) return;
    _groups = [groups sortedArrayUsingComparator:^NSComparisonResult(SPDuplicateGroup *a, SPDuplicateGroup *b) {
        uint64_t left = a.bytesPerCopy * (a.copies.count - 1), right = b.bytesPerCopy * (b.copies.count - 1);
        if (left != right) return left > right ? NSOrderedAscending : NSOrderedDescending;
        return [a.copies.firstObject.url.path localizedStandardCompare:b.copies.firstObject.url.path];
    }];
}
@end
