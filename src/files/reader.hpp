#pragma once
#import "files/catalog.hpp"

struct SPReadOptions {
    NSSortDescriptor *sort;
    BOOL hidden, foldersFirst;
    BOOL previewRecent = NO;
};

using SPListingHandler = void (^)(SPListing *listing);
BOOL usesSpotlight(NSString *query);

// One reader owns the snapshot and outstanding reads for one folder. Callbacks
// run on the main queue. Cancelling a read also discards its queued callbacks.
@interface SPFolderReader : NSObject
@property(readonly) BOOL hasSnapshot;
- (instancetype)initWithFolder:(NSURL *)folder;
- (void)search:(NSString *)text
     recursive:(BOOL)recursive
       options:(SPReadOptions)options
     firstPage:(SPListingHandler)firstPage
    completion:(SPListingHandler)completion;
- (NSProgress *)contentsOf:(NSURL *)directory
                   options:(SPReadOptions)options
                completion:(SPListingHandler)completion;
- (void)invalidate;
- (void)cancelSearch;
- (void)stop;
@end

@interface SPFolderWatch : NSObject
- (instancetype)initWithFolder:(NSURL *)folder changed:(dispatch_block_t)changed;
- (instancetype)initWithFolder:(NSURL *)folder ready:(dispatch_block_t)ready changed:(dispatch_block_t)changed;
@end
