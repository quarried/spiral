#import "files/compare.hpp"
#import "files/verification.hpp"

@implementation SPDifference
@end

namespace {
SPComparison *fail(NSError *__strong *error, NSString *reason) {
    if (error) *error = [NSError errorWithDomain:@"Spiral" code:1 userInfo:@{NSLocalizedDescriptionKey : reason}];
    return nil;
}

NSDictionary<NSString *, SPNode *> *children(NSURL *url, BOOL hidden, NSMutableDictionary *kinds,
                                             SPCancelled cancelled, NSError *__strong *error) {
    NSMutableDictionary *items = [NSMutableDictionary new];
    DirectoryResult read = readDirectory(
        url, NO, hidden, kinds,
        ^BOOL(SPNode *node) {
            items[node.name] = node;
            return YES;
        },
        cancelled);
    if (read.error || read.skipped || cancelled()) {
        if (read.error || cancelled()) {
            if (error) *error = cancelled() ? posixError(ECANCELED) : read.error;
        } else
            fail(error, [@"Couldn’t read every item in " stringByAppendingString:url.path]);
        return nil;
    }
    return items;
}

BOOL disjoint(NSURL *one, NSURL *two) {
    NSURLRelationship relation;
    return [files() getRelationship:&relation ofDirectoryAtURL:one toItemAtURL:two error:nil] &&
           relation == NSURLRelationshipOther;
}

BOOL ordinary(SPNode *node) {
    if (!node || node.package || node.alias || node.mount || node.unavailable || node.link) return NO;
    struct stat info{};
    return !lstat(node.url.fileSystemRepresentation, &info) &&
           (node.folder ? S_ISDIR(info.st_mode) : S_ISREG(info.st_mode)) &&
           [node.identity isEqual:identityFor(info.st_dev, info.st_ino, info.st_mode)] &&
           (!node.changeTime || node.changeTime == nanoseconds(info.st_ctimespec));
}

void inspect(SPDifference *entry, NSURL *target, BOOL bytes, SPCancelled cancelled) {
    SPNode *a = entry.source, *b = entry.destination;
    entry.kind = SPNotComparable;
    if (!a) {
        entry.kind = SPDestinationOnly;
        entry.note = @"Destination only";
        return;
    }
    if (!ordinary(a) || (b && !ordinary(b))) {
        entry.note = @"Unavailable, special or changed";
        return;
    }
    if (b && a.folder != b.folder) {
        entry.note = @"Types differ";
        return;
    }
    NSString *source = fileRevision(a.url);
    NSString *previous = fileRevision(target);
    if (!source || (b ? !previous : previous != nil)) {
        entry.note = @"Name conflict or changed item";
        return;
    }
    if (!b) {
        entry.kind = SPNewItem;
        entry.note = a.folder ? @"New folder and contents" : @"New file";
    } else {
        NSComparisonResult order = [a.modified compare:b.modified];
        BOOL same = [a.size isEqual:b.size];
        if (bytes && same) {
            NSError *error = nil;
            same = equalContents(a.url, b.url, cancelled, &error);
            if (error) {
                entry.note = @"Couldn’t read contents";
                return;
            }
        } else
            same = same && order == NSOrderedSame;
        if (same) return;
        entry.kind = order == NSOrderedSame         ? SPModified
                     : order == NSOrderedDescending ? SPSourceNewer
                                                    : SPDestinationNewer;
        entry.note = order == NSOrderedSame         ? @"Different"
                     : order == NSOrderedDescending ? @"Source newer"
                                                    : @"Destination newer";
    }
    NSData *children = a.folder ? contentsRevision(a.url, cancelled) : nil;
    if (a.folder && !children) {
        entry.kind = SPNotComparable;
        entry.note = @"Couldn’t verify all folder contents";
        return;
    }
    if (![source isEqual:fileRevision(a.url)] || (b && ![previous isEqual:fileRevision(target)]) || !ordinary(a) ||
        (b && !ordinary(b))) {
        entry.kind = SPNotComparable;
        entry.note = @"Changed during comparison";
        return;
    }
    SPChange *copy = [SPChange action:SPCopy node:a to:target];
    copy.sourceRevision = source;
    copy.childrenRevision = children;
    copy.replaceRevision = previous;
    entry.proposal = copy;
    // Whole folders may contain hidden items. Let the user opt into those copies.
    entry.checked = (entry.kind == SPNewItem && !a.folder) || entry.kind == SPSourceNewer;
}
}

static SPComparison *compareFolders(NSURL *from, NSURL *to, BOOL contents, BOOL hidden, NSProgress *progress,
                                    NSError *__strong *error) {
    if (!from.isFileURL || !to.isFileURL) return fail(error, @"Choose two folders on mounted volumes.");
    from = from.URLByResolvingSymlinksInPath;
    to = to.URLByResolvingSymlinksInPath;
    if (!disjoint(from, to) || !disjoint(to, from))
        return fail(error, @"Choose two different folders. Neither folder can contain the other.");
    SPComparison *result = [SPComparison new];
    NSMutableArray *differences = [NSMutableArray new];
    NSMutableArray<NSString *> *pending = [NSMutableArray arrayWithObject:@""];
    NSMutableDictionary *kinds = [NSMutableDictionary new];
    SPCancelled cancelled = ^BOOL {
        return progress.cancelled;
    };
    while (pending.count) {
        @autoreleasepool {
            NSString *path = pending.lastObject;
            [pending removeLastObject];
            NSURL *left = path.length ? [from URLByAppendingPathComponent:path isDirectory:YES] : from;
            NSURL *right = path.length ? [to URLByAppendingPathComponent:path isDirectory:YES] : to;
            NSString *leftID = directoryIdentity(left), *rightID = directoryIdentity(right);
            if (!leftID || !rightID || [leftID isEqual:rightID])
                return fail(error, @"A folder is unavailable or points to the same location as its counterpart.");
            NSDictionary<NSString *, SPNode *> *source = children(left, hidden, kinds, cancelled, error);
            if (!source) return nil;
            NSDictionary<NSString *, SPNode *> *destination = children(right, hidden, kinds, cancelled, error);
            if (!destination) return nil;
            NSMutableSet *names = [NSMutableSet setWithArray:source.allKeys];
            [names addObjectsFromArray:destination.allKeys];
            for (NSString *name in names) {
                @autoreleasepool {
                    if (cancelled()) {
                        if (error) *error = posixError(ECANCELED);
                        return nil;
                    }
                    SPNode *a = source[name], *b = destination[name];
                    NSString *relative = [path stringByAppendingPathComponent:name];
                    if (a.folder && b.folder && ordinary(a) && ordinary(b)) {
                        [pending addObject:relative];
                        continue;
                    }
                    ++result.compared;
                    if ((result.compared & 255) == 0) progress.completedUnitCount = result.compared;
                    SPDifference *entry = [SPDifference new];
                    entry.source = a;
                    entry.destination = b;
                    entry.path = relative;
                    inspect(entry, b.url ?: childURL(right, name), contents, cancelled);
                    if (!entry.note) {
                        ++result.matched;
                        continue;
                    }
                    if (entry.proposal && (![leftID isEqual:entry.proposal.sourceParentIdentity] ||
                                           ![rightID isEqual:entry.proposal.parentIdentity]))
                        return fail(error, @"A folder moved during comparison. Compare again.");
                    [differences addObject:entry];
                }
            }
            if (![leftID isEqual:directoryIdentity(left)] || ![rightID isEqual:directoryIdentity(right)])
                return fail(error, @"A folder changed during comparison. Compare again.");
        }
    }
    if (cancelled()) {
        if (error) *error = posixError(ECANCELED);
        return nil;
    }
    [differences sortUsingComparator:^NSComparisonResult(SPDifference *a, SPDifference *b) {
        return [a.path localizedStandardCompare:b.path];
    }];
    result.differences = differences;
    progress.completedUnitCount = result.compared;
    return result;
}
@implementation SPComparison
+ (instancetype)compare:(NSURL *)from
                     to:(NSURL *)to
               contents:(BOOL)contents
                 hidden:(BOOL)hidden
               progress:(NSProgress *)progress
                  error:(NSError **)error {
    NSError *problem = nil;
    SPComparison *result = compareFolders(from, to, contents, hidden, progress, &problem);
    if (!result && error) *error = problem;
    return result;
}
- (NSArray<SPChange *> *)changes {
    NSMutableArray *changes = [NSMutableArray new];
    for (SPDifference *item in self.differences)
        if (item.checked && item.proposal) [changes addObject:item.proposal];
    return changes;
}
@end
