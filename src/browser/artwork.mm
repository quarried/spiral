#import "browser/artwork.hpp"
#import "browser/local_thumbnail.hpp"
#import <QuickLookThumbnailing/QuickLookThumbnailing.h>

static NSOperationQueue *artworkQueue() {
    static NSOperationQueue *queue = [] {
        NSOperationQueue *work = [NSOperationQueue new];
        work.maxConcurrentOperationCount = 4;
        work.qualityOfService = NSQualityOfServiceUserInitiated;
        return work;
    }();
    return queue;
}

static BOOL thumbnailAllowed(SPNode *item, CGFloat size) {
    if (!size || item.folder || item.package || item.alias || item.mount || !automaticPreviewURL(item) ||
        ![prefs() boolForKey:@"Thumbnails"])
        return NO;
    if (size > 24) return YES;
    // Only request small previews for visual files when browsing a list.
    static NSSet *visual = [NSSet setWithArray:@[
        @"jpg", @"jpeg", @"heic", @"heif", @"png", @"gif", @"webp", @"avif", @"tif", @"tiff", @"bmp", @"dng",
        @"pdf", @"mov", @"mp4", @"m4v"
    ]];
    return [visual containsObject:item.name.pathExtension.lowercaseString];
}

static NSCache<NSArray *, SPArtwork *> *artworkCache() {
    static NSCache *cache = [] {
        NSCache *items = [NSCache new];
        items.countLimit = 768;
        items.totalCostLimit = 96 * 1024 * 1024;
        return items;
    }();
    return cache;
}

// Quick Look setup can cross a process boundary. Keep submission off the main thread
// and handle cancellation both before and during registration.
@interface SPThumbnail : NSObject
@property BOOL cancelled;
@property QLThumbnailGenerationRequest *request;
- (void)cancel;
- (void)start:(SPNode *)item size:(CGFloat)size scale:(CGFloat)scale receive:(void (^)(NSImage *, BOOL))receive;
@end

@implementation SPThumbnail
- (void)cancel {
    self.cancelled = YES;
    QLThumbnailGenerationRequest *request = self.request;
    if (request) [QLThumbnailGenerator.sharedGenerator cancelRequest:request];
}
- (void)start:(SPNode *)item size:(CGFloat)size scale:(CGFloat)scale receive:(void (^)(NSImage *, BOOL))receive {
    __weak SPThumbnail *weak = self;
    [artworkQueue() addOperationWithBlock:^{
        SPThumbnail *task = weak;
        if (!task || task.cancelled) return;
        NSImage *photo = localThumbnail(item, size, scale);
        if (task.cancelled) return;
        if (photo) {
            dispatch_async(dispatch_get_main_queue(), ^{
                SPThumbnail *source = weak;
                if (source && !source.cancelled) receive(photo, YES);
            });
            return;
        }
        QLThumbnailGenerationRequest *request = [[QLThumbnailGenerationRequest alloc]
              initWithFileAtURL:item.url
                           size:NSMakeSize(size, size)
                          scale:scale
            representationTypes:QLThumbnailGenerationRequestRepresentationTypeLowQualityThumbnail |
                                QLThumbnailGenerationRequestRepresentationTypeThumbnail];
        [QLThumbnailGenerator.sharedGenerator
            generateRepresentationsForRequest:request
                                updateHandler:^(QLThumbnailRepresentation *thumb,
                                                QLThumbnailRepresentationType type, NSError *) {
                                    dispatch_async(dispatch_get_main_queue(), ^{
                                        SPThumbnail *source = weak;
                                        if (source && !source.cancelled)
                                            receive(thumb.NSImage, type == QLThumbnailRepresentationTypeThumbnail);
                                    });
                                }];
        task.request = request;
        if (task.cancelled) [QLThumbnailGenerator.sharedGenerator cancelRequest:request];
    }];
}
@end

@implementation SPArtwork {
    NSArray *_key;
    NSHashTable<id<SPArtworkView>> *_views;
    NSOperation *_metadata;
    NSArray<NSString *> *_tags;
    NSImage *_icon;
    SPThumbnail *_request;
    BOOL _loadingIcon;
    NSUInteger _prefetches;
    CGFloat _requestedPixels, _pixels;
}

+ (instancetype)entry:(SPNode *)item preview:(BOOL)preview {
    // A path alone can be reused by another file. A change time also catches an edit with a restored mtime.
    NSArray *key = item.identity && item.changeTime
                       ? @[ item.url.path, item.identity, @(item.changeTime), item.modified ?: NSDate.distantPast,
                            item.size ?: @0, @(preview), @(item.unavailable), @(item.remote), @(item.cloud) ]
                       : nil;
    SPArtwork *art = key ? [artworkCache() objectForKey:key] : nil;
    if (!art) {
        art = [self new];
        art->_views = [NSHashTable weakObjectsHashTable];
        art->_key = key;
        if (key) [artworkCache() setObject:art forKey:key];
    }
    return art;
}

+ (instancetype)observe:(id<SPArtworkView>)view size:(CGFloat)size scale:(CGFloat)scale {
    SPNode *item = view.node;
    BOOL preview = thumbnailAllowed(item, size);
    SPArtwork *art = [self entry:item preview:preview];
    [art->_views addObject:view];
    if (size && !art->_icon && !art->_thumbnail) view.imageView.image = typeIcon(item, size);
    [art apply:view];
    [art loadMetadata:item icon:size > 0];
    if (preview) [art preview:item size:size scale:scale ?: 2];
    return art;
}

+ (instancetype)prefetch:(SPNode *)item size:(CGFloat)size scale:(CGFloat)scale {
    if (item.remote || item.cloud || !item.changeTime || !thumbnailAllowed(item, size)) return nil;
    SPArtwork *art = [self entry:item preview:YES];
    art->_prefetches++;
    [art preview:item size:size scale:scale ?: 2];
    return art;
}

- (void)endPrefetch {
    if (_prefetches) _prefetches--;
    [self cancelIfUnused];
}

- (void)apply:(id<SPArtworkView>)view {
    SPNode *item = view.node;
    if (!item) return;
    if (!item.tags && _tags) item.tags = _tags;
    if (view.imageView && (_thumbnail || _icon)) view.imageView.image = _thumbnail ?: _icon;
    [view showMetadata];
}

- (void)publish {
    if (_key) {
        CGFloat side = _thumbnail ? MAX(_pixels, _requestedPixels) : 0;
        NSUInteger cost = side * side * 4 + (_icon ? 128 * 1024 : 0);
        [artworkCache() setObject:self forKey:_key cost:cost];
    }
    for (id<SPArtworkView> view in _views) [self apply:view];
}

- (void)remove:(id<SPArtworkView>)view {
    [_views removeObject:view];
    [self cancelIfUnused];
}

- (void)cancelIfUnused {
    if (_views.count || _prefetches) return;
    [_metadata cancel];
    _metadata = nil;
    [_request cancel];
    _request = nil;
}

- (void)loadMetadata:(SPNode *)item icon:(BOOL)showIcon {
    BOOL icon = showIcon && !_icon && automaticPreviewURL(item) &&
                (item.customIcon || item.alias || item.package || item.mount || (item.folder && !item.remote));
    BOOL tags = (!item.remote || !showIcon) && !_tags && !item.tags;
    if (!icon && !tags) return;
    if (_metadata) {
        if (!icon || _loadingIcon) return;
        [_metadata cancel];
    }
    NSBlockOperation *job = [NSBlockOperation new];
    _metadata = job;
    _loadingIcon = icon;
    __weak NSBlockOperation *weakJob = job;
    __weak SPArtwork *weak = self;
    [job addExecutionBlock:^{
        NSBlockOperation *work = weakJob;
        if (work.cancelled) return;
        NSImage *image = icon ? [desktop() iconForFile:item.url.path] : nil;
        if (tags && !work.cancelled) [item resolvedTags];
        if (work.cancelled) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            SPArtwork *art = weak;
            if (!art || art->_metadata != work) return;
            art->_metadata = nil;
            if (image) art->_icon = image;
            if (item.tags) art->_tags = item.tags;
            if (image || item.tags.count) [art publish];
        });
    }];
    [artworkQueue() addOperation:job];
}

- (void)preview:(SPNode *)item size:(CGFloat)size scale:(CGFloat)scale {
    // Reuse a preview across small zoom steps and between List and the default icon size.
    size = MAX(96, ceil(size / 32) * 32);
    CGFloat pixels = ceil(size * scale);
    if (_pixels >= pixels || (_request && _requestedPixels >= pixels)) return;
    [_request cancel];
    _requestedPixels = pixels;
    _request = [SPThumbnail new];
    __weak SPArtwork *weak = self;
    [_request start:item
               size:size
              scale:scale
            receive:^(NSImage *image, BOOL final) {
                SPArtwork *art = weak;
                if (!art) return;
                if (final) art->_request = nil;
                if (!image || (!final && art->_thumbnail)) return;
                art->_thumbnail = image;
                if (final) art->_pixels = pixels;
                [art publish];
            }];
}
@end
