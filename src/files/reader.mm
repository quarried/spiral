#import "files/reader.hpp"
#include <algorithm>
#include <sys/mount.h>

BOOL usesSpotlight(NSString *query) {
    return [query hasPrefix:@"content:"] || [query hasPrefix:@"recent:"] || [query hasPrefix:@"mac:"];
}

static NSMetadataQuery *spotlightQuery(NSString *text, NSURL *folder) {
    NSMetadataQuery *search = [NSMetadataQuery new];
    BOOL mac = [text hasPrefix:@"mac:"];
    NSString *value = [text substringFromIndex:NSMaxRange([text rangeOfString:@":"])];
    search.searchScopes = mac ? @[ NSMetadataQueryLocalComputerScope ] : @[ folder ];
    if ([text hasPrefix:@"recent:"]) {
        NSDate *since =
            [NSDate dateWithTimeIntervalSinceNow:-86400 * std::clamp<double>(value.doubleValue, 1, 3650)];
        search.predicate = [NSPredicate predicateWithFormat:@"%K >= %@", NSMetadataItemLastUsedDateKey, since];
        search.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:NSMetadataItemLastUsedDateKey
                                                                  ascending:NO] ];
    } else if (value.length) {
        NSString *key = mac ? NSMetadataItemFSNameKey : NSMetadataItemTextContentKey;
        search.predicate = [NSPredicate predicateWithFormat:@"%K CONTAINS[cd] %@", key, value];
    }
    return search;
}

using ReadBlock = SPListing * (^)(SPCancelled);

// A warm visit can restore the correct sort, selection and scroll position
// before a large folder finishes reading. Always enumerate again. Writing
// to a file need not change the parent directory's modification time.
static NSCache<NSArray *, SPListing *> *recentFolders() {
    static NSCache *recent = [] {
        NSCache *cache = [NSCache new];
        cache.countLimit = 6;
        cache.totalCostLimit = 24000;
        return cache;
    }();
    return recent;
}

static NSArray *folderKey(NSURL *folder, SPReadOptions options) {
    const char *path = folder.fileSystemRepresentation;
    struct stat info{};
    struct statfs volume{};
    if (!path || lstat(path, &info) || !S_ISDIR(info.st_mode) || statfs(path, &volume) ||
        !(volume.f_flags & MNT_LOCAL) || access(path, R_OK | X_OK))
        return nil;
    return @[
        folder.path, @(info.st_dev), @(info.st_ino), @(nanoseconds(info.st_ctimespec)),
        @(nanoseconds(info.st_mtimespec)), @(options.hidden), @(options.foldersFirst), options.sort ?: NSNull.null
    ];
}

static BOOL cacheable(SPListing *listing) {
    if (listing.problem || listing.skipped || listing.limited || listing.items.count < 256 ||
        listing.items.count > 12000)
        return NO;
    for (SPNode *node in listing.items)
        if (node.mount || node.remote || node.cloud || node.unavailable || !node.changeTime) return NO;
    return YES;
}

static BOOL reusable(SPListing *fresh, SPListing *recent) {
    if (!recent || fresh.items.count != recent.items.count) return NO;
    NSUInteger i = 0;
    for (SPNode *node in fresh.items) {
        SPNode *old = recent.items[i++];
        if (node.changeTime != old.changeTime || ![node.identity isEqual:old.identity] ||
            ![node.name isEqual:old.name] || node.readOnly != old.readOnly || ![node.kind isEqual:old.kind])
            return NO;
    }
    return YES;
}

@implementation SPFolderReader {
    NSURL *_folder;
    NSOperationQueue *_queue;
    NSProgress *_search;
    NSMetadataQuery *_spotlight;
    id _observer;
    SPListing *_snapshot;
    BOOL _includesHidden;
    NSUInteger _revision;
    NSUInteger _generation;
}

- (instancetype)initWithFolder:(NSURL *)folder {
    if (!(self = [super init])) return nil;
    _folder = folder;
    _queue = [NSOperationQueue new];
    _queue.name = @"io.spiral.directory";
    _queue.maxConcurrentOperationCount = 3;
    _queue.qualityOfService = NSQualityOfServiceUserInitiated;
    return self;
}

- (void)stopSpotlight {
    if (_observer) [NSNotificationCenter.defaultCenter removeObserver:_observer];
    _observer = nil;
    [_spotlight stopQuery];
    _spotlight = nil;
}

- (void)cancelSearch {
    [_search cancel];
    _search = nil;
    [self stopSpotlight];
}

- (void)stop {
    [self cancelSearch];
    ++_generation;
    [_queue cancelAllOperations];
    [self invalidate];
}

- (void)dealloc {
    [self stop];
}

- (void)invalidate {
    _snapshot = nil;
    ++_revision;
}

- (BOOL)hasSnapshot {
    return _snapshot != nil;
}

- (NSProgress *)read:(ReadBlock)load completion:(SPListingHandler)completion {
    NSProgress *task = [NSProgress discreteProgressWithTotalUnitCount:1];
    __weak SPFolderReader *weak = self;
    NSUInteger generation = _generation;
    [_queue addOperationWithBlock:^{
        @autoreleasepool {
            if (task.cancelled) return;
            SPListing *result = load(^BOOL {
                return task.cancelled;
            });
            if (task.cancelled) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                SPFolderReader *reader = weak;
                if (!reader || generation != reader->_generation || task.cancelled) return;
                task.completedUnitCount = 1;
                completion(result);
            });
        }
    }];
    return task;
}

- (NSProgress *)contentsOf:(NSURL *)directory
                   options:(SPReadOptions)options
                completion:(SPListingHandler)completion {
    return [self
              read:^SPListing *(SPCancelled cancelled) {
                  SPListing *listing = [SPListing new];
                  [listing load:directory
                             query:@""
                         recursive:NO
                            hidden:options.hidden
                              sort:options.sort
                      foldersFirst:options.foldersFirst
                         cancelled:cancelled];
                  return listing;
              }
        completion:completion];
}

- (void)search:(NSString *)text
     recursive:(BOOL)recursive
       options:(SPReadOptions)options
     firstPage:(SPListingHandler)firstPage
    completion:(SPListingHandler)completion {
    [self cancelSearch];
    if (usesSpotlight(text)) {
        [self searchIndex:text options:options completion:completion];
        return;
    }

    recursive = recursive && text.length;
    NSUInteger revision = _revision;
    NSURL *folder = _folder;
    __block SPListing *base = !recursive && options.hidden == _includesHidden ? _snapshot : nil;
    __weak SPFolderReader *weak = self;
    _search = [self
        read:^SPListing *(SPCancelled cancelled) {
            BOOL needsFilter = base || text.length;
            if (!base) {
                base = [SPListing new];
                NSArray *key =
                    options.previewRecent && firstPage && !text.length ? folderKey(folder, options) : nil;
                SPListing *recent = key ? [recentFolders() objectForKey:key] : nil;
                if (recent) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (weak && !cancelled()) firstPage(recent);
                    });
                } else if (firstPage && (recursive || !text.length)) {
                    base.firstPage = ^(NSArray *items) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            if (!weak || cancelled()) return;
                            SPListing *early = [SPListing new];
                            early.items = items;
                            early.limited = YES;
                            firstPage(early);
                        });
                    };
                }
                [base load:folder
                           query:recursive ? text : @""
                       recursive:recursive
                          hidden:options.hidden
                            sort:options.sort
                    foldersFirst:options.foldersFirst
                       cancelled:cancelled];
                base.firstPage = nil;
                if (key && !cancelled() && cacheable(base) && [key isEqual:folderKey(folder, options)]) {
                    if (reusable(base, recent)) base.items = recent.items;
                    [recentFolders() setObject:base forKey:key cost:base.items.count];
                }
            }
            if (recursive || !needsFilter || cancelled()) return base;
            SPListing *filtered = [SPListing new];
            [filtered filter:base
                       query:text
                        sort:options.sort
                foldersFirst:options.foldersFirst
                   cancelled:cancelled];
            return filtered;
        }
        completion:^(SPListing *listing) {
            SPFolderReader *reader = weak;
            if (!reader) return;
            if (!recursive && !base.problem && revision == reader->_revision) {
                reader->_snapshot = text.length ? base : listing;
                reader->_includesHidden = options.hidden;
            }
            completion(listing);
        }];
}

- (void)searchIndex:(NSString *)text options:(SPReadOptions)options completion:(SPListingHandler)completion {
    if ([text hasPrefix:@"recent:"] && [options.sort.key isEqual:@"name"]) options.sort = nil;
    _spotlight = spotlightQuery(text, _folder);
    __weak SPFolderReader *weak = self;
    _observer = [NSNotificationCenter.defaultCenter
        addObserverForName:NSMetadataQueryDidFinishGatheringNotification
                    object:_spotlight
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) {
                    [weak collectResults:note.object options:options completion:completion];
                }];
    if (_spotlight.predicate && [_spotlight startQuery]) return;
    [self stopSpotlight];
    SPListing *empty = [SPListing new];
    empty.problem = [text hasSuffix:@":"] ? @"Enter a search term" : @"Spotlight is unavailable";
    completion(empty);
}

- (void)collectResults:(NSMetadataQuery *)query
               options:(SPReadOptions)options
            completion:(SPListingHandler)completion {
    if (query != _spotlight) return;
    [query disableUpdates];
    constexpr NSUInteger limit = 5000;
    NSUInteger count = query.resultCount;
    NSMutableArray *urls = [NSMutableArray new];
    for (NSUInteger i = 0; i < MIN(count, limit); ++i) {
        NSURL *url = [query valueOfAttribute:NSMetadataItemURLKey forResultAtIndex:i];
        if (url.isFileURL) [urls addObject:url];
    }
    [self stopSpotlight];
    _search = [self
              read:^SPListing *(SPCancelled cancelled) {
                  SPListing *listing = [SPListing new];
                  listing.limited = count > limit;
                  [listing loadURLs:urls
                             hidden:options.hidden
                               sort:options.sort
                       foldersFirst:options.foldersFirst
                          cancelled:cancelled];
                  return listing;
              }
        completion:completion];
}
@end
