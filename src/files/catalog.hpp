#pragma once
#import "files/paths.hpp"

@interface SPNode : NSObject
@property NSURL *url;
@property NSString *name, *kind;
@property NSArray<NSString *> *tags;
@property NSDate *modified, *created, *added;
@property NSNumber *size, *allocated;
@property uint64_t changeTime;
@property BOOL unavailable, mount, remote, customIcon, readOnly;
@property NSUInteger label;
- (NSArray<NSString *> *)resolvedTags;
@property BOOL folder, package, alias, hidden, link, cloud, ubiquitous;
@property NSString *identity;
+ (instancetype)read:(NSURL *)url;
@end

NSArray<SPNode *> *readItems(NSArray<NSURL *> *urls, NSString **problem);
NSArray<SPNode *> *topLevelItems(NSArray<SPNode *> *items);

typedef BOOL (^SPCancelled)(void);
typedef BOOL (^SPVisitor)(SPNode *);
struct DirectoryResult {
    NSUInteger skipped = 0;
    NSError *error = nil;
};
DirectoryResult readDirectory(NSURL *directory, BOOL root, BOOL hidden, NSMutableDictionary *kinds,
                              SPVisitor visit, SPCancelled cancelled);

@interface SPQuery : NSObject
- (instancetype)initWithText:(NSString *)text;
- (BOOL)matches:(SPNode *)item;
@end

@interface SPListing : NSObject
@property(readonly) BOOL foldersThenNames;
@property NSArray<SPNode *> *items;
@property NSString *problem;
@property NSUInteger skipped;
@property BOOL limited;
@property NSNumber *available;
@property(copy) void (^firstPage)(NSArray<SPNode *> *);
- (void)filter:(SPListing *)snapshot
           query:(NSString *)query
            sort:(NSSortDescriptor *)sort
    foldersFirst:(BOOL)first
       cancelled:(SPCancelled)cancelled;
- (void)loadURLs:(NSArray<NSURL *> *)urls
          hidden:(BOOL)hidden
            sort:(NSSortDescriptor *)sort
    foldersFirst:(BOOL)first
       cancelled:(SPCancelled)cancelled;
- (void)load:(NSURL *)folder
           query:(NSString *)query
       recursive:(BOOL)recursive
          hidden:(BOOL)hidden
            sort:(NSSortDescriptor *)sort
    foldersFirst:(BOOL)first
       cancelled:(SPCancelled)cancelled;
@end
