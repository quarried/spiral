#import "browser/artwork.hpp"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSCache<NSArray *, NSImage *> *typeImages() {
    static NSCache *cache = [] {
        NSCache *result = [NSCache new];
        result.countLimit = 256;
        result.totalCostLimit = 24 * 1024 * 1024;
        return result;
    }();
    return cache;
}

static void prepareIcon(NSImage *image, NSArray *key, CGFloat points, NSAppearance *appearance) {
    static NSOperationQueue *queue = [] {
        NSOperationQueue *work = [NSOperationQueue new];
        work.maxConcurrentOperationCount = 2;
        work.qualityOfService = NSQualityOfServiceUtility;
        return work;
    }();
    // NSImageView normally asks Icon Services to prepare the same representation for each cell.
    // Resolve it once on a private copy. Keep the native image if rendering fails.
    if ([typeImages() objectForKey:key] != image) return;
    NSImage *source = image.copy;
    [queue addOperationWithBlock:^{
        [appearance performAsCurrentDrawingAppearance:^{
            NSRect bounds = NSMakeRect(0, 0, points * 2, points * 2);
            NSDictionary *hints = @{NSImageHintCTM : [NSAffineTransform transform]};
            CGImageRef pixels = [source CGImageForProposedRect:&bounds context:nil hints:hints];
            if (!pixels) return;
            NSImage *prepared = [[NSImage alloc] initWithCGImage:pixels size:NSMakeSize(points, points)];
            NSUInteger cost = CGImageGetBytesPerRow(pixels) * CGImageGetHeight(pixels);
            dispatch_async(dispatch_get_main_queue(), ^{
                if ([typeImages() objectForKey:key] == image)
                    [typeImages() setObject:prepared forKey:key cost:cost];
            });
        }];
    }];
}

NSImage *typeIcon(SPNode *item, CGFloat size) {
    NSString *ext = item.folder ? @"/" : item.name.pathExtension.lowercaseString;
    // Cover List, common tile sizes and large tiles at Retina resolution.
    CGFloat points = size <= 24 ? 24 : size <= 96 ? 96 : 160;
    NSAppearance *appearance = NSApp.effectiveAppearance;
    NSArray *key = @[ ext, @(points), appearance.name ?: @"" ];
    NSImage *icon = [typeImages() objectForKey:key];
    if (icon) return icon;
    UTType *type = item.folder ? UTTypeFolder : ext.length ? [UTType typeWithFilenameExtension:ext] : nil;
    icon = [desktop() iconForContentType:type ?: UTTypeData];
    if (icon) {
        [typeImages() setObject:icon forKey:key];
        // Let the current layout finish before starting background work.
        dispatch_async(dispatch_get_main_queue(), ^{
            prepareIcon(icon, key, points, appearance);
        });
    }
    return icon;
}
