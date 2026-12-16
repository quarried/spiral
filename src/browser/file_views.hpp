#pragma once
#import "browser/artwork.hpp"

inline CGFloat tileIconSize(SPPane *pane) {
    return pane.mode == 3 ? 58 : pane.iconSize;
}

@class SPOutline;
@interface SPTable : NSOutlineView
@property(weak) SPPane *pane;
@property BOOL hierarchical;
@property(readonly) SPPane *owner;
@property(readonly) NSURL *folder;
@property SPOutline *outline;
@end

@interface SPTable (Content)
- (void)showItems:(NSArray<SPNode *> *)items;
- (BOOL)showsFolders:(NSSet<NSString *> *)paths;
@end

@interface SPColumn : SPTable
@property(readonly) NSTextField *notice;
- (NSView *)containerInPane:(SPPane *)pane;
- (void)showDirectory:(NSURL *)folder inPane:(SPPane *)owner selected:(NSString *)path;
- (void)reset;
@end

@interface SPGrid : NSCollectionView <NSCollectionViewPrefetching>
@property(weak) SPPane *pane;
- (void)clearPrefetch;
- (void)finishPrefetch:(NSIndexPath *)path;
- (void)updatePreviews;
@end

@interface SPFileCell : NSTableCellView <SPArtworkView>
@property NSImageView *badge;
@property SPArtwork *artwork;
@property SPNode *node;
+ (instancetype)cellIn:(NSTableView *)table column:(NSTableColumn *)column item:(SPNode *)item;
@end

@interface SPTile : NSCollectionViewItem <SPArtworkView>
@property SPArtwork *artwork;
@property SPNode *node;
- (void)display:(SPNode *)item size:(CGFloat)size;
- (void)refreshArtworkAtSize:(CGFloat)size;
- (void)stopObserving;
@end
