#import "files/locations.hpp"
#include <algorithm>
#include <vector>

BOOL isServerLocation(NSString *text) {
    return [text hasPrefix:@"//"] || [text hasPrefix:@"\\\\"] ||
           ([text containsString:@"://"] && ![text.lowercaseString hasPrefix:@"file://"]);
}

NSString *localPath(NSString *text, NSURL *base) {
    if (!text.length || isServerLocation(text)) return nil;
    if ([text.lowercaseString hasPrefix:@"file://"]) {
        NSURL *url = [NSURL URLWithString:text];
        if (!url.isFileURL || (url.host.length && ![url.host.lowercaseString isEqual:@"localhost"]) || url.user ||
            url.password || url.query || url.fragment || !url.path.isAbsolutePath)
            return nil;
        text = url.path;
    }
    if ([text containsString:[NSString stringWithFormat:@"%C", (unichar)0]]) return nil;
    NSString *path = text.stringByExpandingTildeInPath;
    if (!path.isAbsolutePath) path = [base.path stringByAppendingPathComponent:path];
    // Preserve the user's spelling of a mounted path (including /private/var)
    // when resolving relative components. Selection and history use that path.
    return directoryURL(path).standardizedURL.path;
}

NSArray<SPNode *> *pathSuggestions(NSString *text, NSURL *base, BOOL hidden, SPCancelled cancelled,
                                   SPListing *snapshot) {
    NSString *path = localPath(text, base);
    if (!path || cancelled()) return @[];
    BOOL complete = [text hasSuffix:@"/"] || [text isEqual:@"~"] || [text.lastPathComponent isEqual:@"."] ||
                    [text.lastPathComponent isEqual:@".."];
    NSString *prefix = complete ? @"" : path.lastPathComponent;
    NSURL *parent = directoryURL(complete ? path : path.stringByDeletingLastPathComponent);
    BOOL includeHidden = hidden || [prefix hasPrefix:@"."];
    BOOL reuse = snapshot.items && !snapshot.problem && !snapshot.skipped && !snapshot.limited &&
                 hidden == includeHidden && [parent.path isEqual:base.path];
    BOOL ordered = reuse && snapshot.foldersThenNames;
    unichar initial = prefix.length ? [prefix characterAtIndex:0] : 0;
    unichar letter = initial | 0x20;
    BOOL startsWithLetter = letter >= 'a' && letter <= 'z';
    constexpr size_t limit = 64;
    __block std::vector<SPNode *> best;
    best.reserve(limit);
    auto before = [prefix](SPNode *a, SPNode *b) {
        bool exactA = [a.name isEqual:prefix], exactB = [b.name isEqual:prefix];
        if (exactA != exactB) return exactA;
        if (a.folder != b.folder) return bool(a.folder);
        return [a.name localizedStandardCompare:b.name] == NSOrderedAscending;
    };
    // Retain only the suggestions that can be shown. In a naturally ordered
    // listing only an exact match can displace one of the first 64 results.
    __block BOOL exact = NO;
    SPVisitor consider = ^BOOL(SPNode *item) {
        NSString *name = item.name;
        if (ordered && best.size() == limit) {
            if (exact || !prefix.length) return NO;
            if (![name isEqual:prefix]) return YES;
        } else if (prefix.length) {
            if (startsWithLetter && name.length) {
                unichar first = [name characterAtIndex:0];
                if (first < 128 && (first | 0x20) != letter) return YES;
            }
            if ([name rangeOfString:prefix
                            options:NSAnchoredSearch | NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch]
                    .location == NSNotFound)
                return YES;
        }
        if (best.size() == limit) {
            if (!before(item, best.front())) return YES;
            std::pop_heap(best.begin(), best.end(), before);
            best.pop_back();
        }
        if ([name isEqual:prefix]) exact = YES;
        best.push_back(item);
        std::push_heap(best.begin(), best.end(), before);
        return YES;
    };
    if (reuse) {
        NSUInteger index = 0;
        for (SPNode *item in snapshot.items) {
            if (!(index++ % 64) && cancelled()) return @[];
            if (!consider(item)) break;
        }
    } else {
        readDirectory(parent, YES, includeHidden, [NSMutableDictionary new], consider, cancelled);
    }
    if (cancelled()) return @[];
    std::sort_heap(best.begin(), best.end(), before);
    NSMutableArray *matches = [NSMutableArray arrayWithCapacity:best.size()];
    for (SPNode *item : best) [matches addObject:item];
    return matches;
}

NSString *completedPath(SPNode *item) {
    NSString *path = item.url.path.stringByAbbreviatingWithTildeInPath;
    return item.folder && ![path hasSuffix:@"/"] ? [path stringByAppendingString:@"/"] : path;
}
