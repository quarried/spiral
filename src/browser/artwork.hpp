#pragma once
#import "browser/pane.hpp"

NSImage *typeIcon(SPNode *item, CGFloat size);

@protocol SPArtworkView <NSObject>
@property(readonly) SPNode *node;
@property(readonly) NSImageView *imageView;
- (void)showMetadata;
@end

// Views displaying the same file version share work until the last one scrolls away.
@interface SPArtwork : NSObject
@property(readonly) NSImage *thumbnail;
+ (instancetype)observe:(id<SPArtworkView>)view size:(CGFloat)size scale:(CGFloat)scale;
- (void)remove:(id<SPArtworkView>)view;
+ (instancetype)prefetch:(SPNode *)item size:(CGFloat)size scale:(CGFloat)scale;
- (void)endPrefetch;
@end
