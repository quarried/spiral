#import "files/match.hpp"
#import "files/catalog.hpp"

static NSArray *metadataKeys() {
    static NSArray *keys = @[
        NSURLIsDirectoryKey, NSURLIsPackageKey, NSURLIsSymbolicLinkKey, NSURLIsAliasFileKey,
        NSURLContentModificationDateKey, NSURLCreationDateKey, NSURLAddedToDirectoryDateKey, NSURLFileSizeKey,
        NSURLLocalizedTypeDescriptionKey, NSURLTagNamesKey, NSURLIsHiddenKey, NSURLIsUbiquitousItemKey,
        NSURLFileAllocatedSizeKey, NSURLLabelNumberKey, NSURLIsVolumeKey, NSURLVolumeIsLocalKey,
        NSURLVolumeIsReadOnlyKey
    ];
    return keys;
}
@implementation SPNode
+ (instancetype)read:(NSURL *)url {
    struct stat info{};
    if (!url.isFileURL || !url.fileSystemRepresentation || lstat(url.fileSystemRepresentation, &info)) return nil;
    // NSURL caches resource values. A reused destination can now be a file
    // where the same URL previously described a folder, or vice versa.
    url = [NSURL fileURLWithPath:url.path isDirectory:S_ISDIR(info.st_mode)];
    NSDictionary *values = [url resourceValuesForKeys:metadataKeys() error:nil];
    SPNode *node = [self new];
    node.url = url;
    node.name = leaf(url);
    node.identity = identityFor(info.st_dev, info.st_ino, info.st_mode);
    node.link = S_ISLNK(info.st_mode);
    node.alias = node.link || [values[NSURLIsAliasFileKey] boolValue];
    node.package = S_ISDIR(info.st_mode) && [values[NSURLIsPackageKey] boolValue];
    node.folder = S_ISDIR(info.st_mode) && !node.package && !node.alias;
    node.hidden = [node.name hasPrefix:@"."] || [values[NSURLIsHiddenKey] boolValue];
    node.ubiquitous = [values[NSURLIsUbiquitousItemKey] boolValue];
    node.cloud = node.ubiquitous || [url.path containsString:@"/Library/CloudStorage/"];
    node.tags = values[NSURLTagNamesKey] ?: @[];
    node.modified = values[NSURLContentModificationDateKey] ?: NSDate.distantPast;
    node.created = values[NSURLCreationDateKey] ?: NSDate.distantPast;
    node.added = values[NSURLAddedToDirectoryDateKey] ?: node.created;
    node.kind = values[NSURLLocalizedTypeDescriptionKey] ?: (node.folder ? @"Folder" : @"File");
    node.size = values[NSURLFileSizeKey] ?: @0;
    node.allocated = values[NSURLFileAllocatedSizeKey];
    node.label = [values[NSURLLabelNumberKey] unsignedIntegerValue];
    node.mount = [values[NSURLIsVolumeKey] boolValue];
    node.remote = [values[NSURLVolumeIsLocalKey] isEqual:@NO];
    node.readOnly = [values[NSURLVolumeIsReadOnlyKey] boolValue];
    node.unavailable = (info.st_flags & SF_DATALESS) != 0;
    node.changeTime = nanoseconds(info.st_ctimespec);
    return node;
}
- (NSArray<NSString *> *)resolvedTags {
    NSArray *cached = self.tags;
    if (!cached) {
        if (![self.url getResourceValue:&cached forKey:NSURLTagNamesKey error:nil]) return @[];
        self.tags = cached ?: @[];
    }
    return cached ?: @[];
}
@end

static BOOL contains(NSString *haystack, NSString *needle) {
    return
        [haystack rangeOfString:needle options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location !=
        NSNotFound;
}

@implementation SPQuery {
    NSMutableArray *_predicates;
    SPNameSearch *_names;
}
- (instancetype)initWithText:(NSString *)text {
    if (!(self = [super init])) return nil;
    _predicates = [NSMutableArray new];
    NSMutableArray *plain = [NSMutableArray new];
    static NSRegularExpression *words =
        [NSRegularExpression regularExpressionWithPattern:@"(?:[^\\s\"]+|\"[^\"]*\")+" options:0 error:nil];
    for (NSTextCheckingResult *hit in [words matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        NSString *term = [[text substringWithRange:hit.range] stringByReplacingOccurrencesOfString:@"\""
                                                                                        withString:@""];
        BOOL exclude = [term hasPrefix:@"-"] && term.length > 1;
        if (exclude) term = [term substringFromIndex:1];
        NSString *key = @"", *value = term;
        NSRange split = [term rangeOfString:@":"];
        if (split.location != NSNotFound) {
            key = [term substringToIndex:split.location].lowercaseString;
            value = [term substringFromIndex:NSMaxRange(split)];
        }
        if (!exclude && !key.length && ![term hasPrefix:@">"] && ![term hasPrefix:@"<"] &&
            ![[text substringWithRange:hit.range] containsString:@"\""]) {
            [plain addObject:term];
            continue;
        }
        BOOL (^test)(SPNode *) = ^BOOL(SPNode *n) {
            return contains(n.name, term);
        };
        if ([key isEqual:@"ext"])
            test = ^BOOL(SPNode *n) {
                return [n.name.pathExtension caseInsensitiveCompare:value] == NSOrderedSame;
            };
        else if ([key isEqual:@"tag"])
            test = ^BOOL(SPNode *n) {
                for (NSString *tag in n.resolvedTags)
                    if ([tag caseInsensitiveCompare:value] == NSOrderedSame) return YES;
                return NO;
            };
        else if ([key isEqual:@"path"])
            test = ^BOOL(SPNode *n) {
                return contains(n.url.path, value);
            };
        else if ([key isEqual:@"kind"]) {
            NSString *type = value.lowercaseString;
            test = ^BOOL(SPNode *n) {
                if ([type isEqual:@"folder"]) return n.folder;
                if ([type isEqual:@"file"]) return !n.folder;
                if ([type isEqual:@"alias"]) return n.alias;
                if ([type isEqual:@"package"]) return n.package;
                if ([type isEqual:@"hidden"]) return n.hidden;
                if ([type isEqual:@"cloud"]) return n.cloud;
                return contains(n.kind, type);
            };
        } else if ([key isEqual:@"modified"] || [key isEqual:@"created"] || [key isEqual:@"added"]) {
            NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-86400.0 * MAX(0, value.doubleValue)];
            test = ^BOOL(SPNode *n) {
                return [[n valueForKey:key] compare:cutoff] != NSOrderedAscending;
            };
        } else if ([term hasPrefix:@">"] || [term hasPrefix:@"<"]) {
            BOOL greater = [term hasPrefix:@">"];
            NSScanner *scanner = [NSScanner scannerWithString:[term substringFromIndex:1]];
            double amount;
            if ([scanner scanDouble:&amount]) {
                NSString *suffix = [[scanner.string substringFromIndex:scanner.scanLocation] uppercaseString];
                double scale = [suffix hasPrefix:@"K"]   ? 1e3
                               : [suffix hasPrefix:@"M"] ? 1e6
                               : [suffix hasPrefix:@"G"] ? 1e9
                               : [suffix hasPrefix:@"T"] ? 1e12
                                                         : 1;
                test = ^BOOL(SPNode *n) {
                    return !n.folder &&
                           (greater ? n.size.doubleValue > amount * scale : n.size.doubleValue < amount * scale);
                };
            }
        }
        [_predicates addObject:[^BOOL(SPNode *n) {
                         return test(n) != exclude;
                     } copy]];
    }
    if (plain.count) _names = [[SPNameSearch alloc] initWithText:[plain componentsJoinedByString:@" "]];
    return self;
}
- (void)rank:(NSMutableArray *)results sort:(NSSortDescriptor *)sort {
    if (!sort || (sort.ascending && [sort.key isEqual:@"name"])) [_names rank:results];
}
- (BOOL)matches:(SPNode *)item {
    for (BOOL (^test)(SPNode *) in _predicates)
        if (!test(item)) return NO;
    return !_names || [_names accept:item name:item.name];
}
@end

@implementation SPListing {
    NSSortDescriptor *_order;
    BOOL _foldersFirst;
}
- (BOOL)foldersThenNames {
    return _foldersFirst && _order.ascending && [_order.key isEqual:@"name"] &&
           _order.selector == @selector(localizedStandardCompare:);
}
- (void)filter:(SPListing *)snapshot
           query:(NSString *)query
            sort:(NSSortDescriptor *)sort
    foldersFirst:(BOOL)first
       cancelled:(SPCancelled)cancelled {
    self.available = snapshot.available;
    self.problem = snapshot.problem;
    self.skipped = snapshot.skipped;
    self.limited = snapshot.limited;
    BOOL sorted = [snapshot->_order isEqual:sort] && snapshot->_foldersFirst == first;
    _order = sort;
    _foldersFirst = first;
    if (!query.length && sorted) {
        self.items = snapshot.items;
        return;
    }
    NSMutableArray *results;
    SPQuery *filter = nil;
    if (query.length) {
        filter = [[SPQuery alloc] initWithText:query];
        results = [NSMutableArray new];
        for (SPNode *n in snapshot.items) {
            if (cancelled()) return;
            if ([filter matches:n]) [results addObject:n];
        }
    } else {
        results = snapshot.items.mutableCopy;
    }
    if (!sorted) [self finish:results sort:sort foldersFirst:first];
    [filter rank:results sort:sort];
    self.items = results;
}
- (void)load:(NSURL *)folder
           query:(NSString *)query
       recursive:(BOOL)recursive
          hidden:(BOOL)hidden
            sort:(NSSortDescriptor *)sort
    foldersFirst:(BOOL)first
       cancelled:(SPCancelled)cancelled {
    SPQuery *filter = query.length ? [[SPQuery alloc] initWithText:query] : nil;
    NSMutableArray *results = [NSMutableArray new];
    NSMutableArray<NSURL *> *pending = [NSMutableArray arrayWithObject:folder];
    NSMutableSet *seen = [NSMutableSet new];
    NSMutableDictionary *kinds = [NSMutableDictionary new];
    if (recursive) {
        NSString *root = fileIdentity(folder);
        if (root) [seen addObject:root];
    }
    while (pending.count && !cancelled() && !self.limited) {
        @autoreleasepool {
            NSURL *directory = pending.lastObject;
            [pending removeLastObject];
            DirectoryResult result = readDirectory(
                directory, directory == folder, hidden, kinds,
                ^BOOL(SPNode *item) {
                    if (recursive && item.folder && !item.mount && !item.unavailable &&
                        ![seen containsObject:item.identity]) {
                        [pending addObject:item.url];
                        [seen addObject:item.identity];
                    }
                    if (filter && ![filter matches:item]) return YES;
                    [results addObject:item];
                    if (results.count == 256 && self.firstPage) self.firstPage(results.copy);
                    if (recursive && results.count >= 20000) {
                        self.limited = YES;
                        return NO;
                    }
                    return YES;
                },
                cancelled);
            self.skipped += result.skipped;
            if (result.error) {
                if (directory == folder)
                    self.problem = result.error.localizedDescription;
                else
                    self.skipped++;
            }
        }
    }
    if (cancelled()) return;
    [self finish:results sort:sort foldersFirst:first];
    [filter rank:results sort:sort];
    self.items = results;
    self.available = [files() attributesOfFileSystemForPath:folder.path error:nil][NSFileSystemFreeSize];
}
- (void)loadURLs:(NSArray<NSURL *> *)urls
          hidden:(BOOL)hidden
            sort:(NSSortDescriptor *)sort
    foldersFirst:(BOOL)first
       cancelled:(SPCancelled)cancelled {
    NSMutableArray *results = [NSMutableArray new];
    for (NSURL *url in urls) {
        @autoreleasepool {
            if (cancelled()) return;
            SPNode *item = [SPNode read:url];
            if (!item) {
                self.skipped++;
                continue;
            }
            if (!hidden && (item.hidden || [url.path containsString:@"/."])) continue;
            [results addObject:item];
        }
    }
    [self finish:results sort:sort foldersFirst:first];
}
- (void)finish:(NSMutableArray *)results sort:(NSSortDescriptor *)sort foldersFirst:(BOOL)first {
    _order = sort;
    _foldersFirst = first;
    BOOL byName = [sort.key isEqual:@"name"] && sort.selector == @selector(localizedStandardCompare:);
    BOOL descending = !sort.ascending;
    if (sort)
        [results sortUsingComparator:^NSComparisonResult(SPNode *a, SPNode *b) {
            if (first && a.folder != b.folder) return a.folder ? NSOrderedAscending : NSOrderedDescending;
            NSComparisonResult result;
            if (byName)
                result = descending ? [b.name localizedStandardCompare:a.name]
                                    : [a.name localizedStandardCompare:b.name];
            else {
                result = [sort compareObject:a toObject:b];
                if (result == NSOrderedSame) result = [a.name localizedStandardCompare:b.name];
            }
            return result == NSOrderedSame ? [a.url.path compare:b.url.path] : result;
        }];
    self.items = results;
}
@end
