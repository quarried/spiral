#import "files/catalog.hpp"

NSArray<SPNode *> *readItems(NSArray<NSURL *> *urls, NSString **problem) {
    NSMutableArray *items = [NSMutableArray arrayWithCapacity:urls.count];
    for (NSURL *url in urls) {
        SPNode *node;
        @autoreleasepool {
            node = [SPNode read:url];
        }
        if (!node) {
            if (problem) *problem = [@"Can’t read " stringByAppendingString:url.path];
            return nil;
        }
        [items addObject:node];
    }
    return items;
}

// Expanded lists and search results can include a folder and its descendants.
// A recursive operation should visit each path once, in selection order.
NSArray<SPNode *> *topLevelItems(NSArray<SPNode *> *items) {
    if (items.count < 2) return items;
    NSMutableSet *folders = [NSMutableSet new];
    for (SPNode *node in items)
        if (node.folder || node.package) [folders addObject:node.url.path];
    NSMutableSet *seen = [NSMutableSet new];
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:items.count];
    for (SPNode *node in items) {
        @autoreleasepool {
            NSString *path = node.url.path;
            if ([seen containsObject:path]) continue;
            [seen addObject:path];
            BOOL covered = NO;
            while (folders.count && path.length > 1) {
                path = path.stringByDeletingLastPathComponent;
                if ([folders containsObject:path]) {
                    covered = YES;
                    break;
                }
            }
            if (!covered) [result addObject:node];
        }
    }
    return result;
}
