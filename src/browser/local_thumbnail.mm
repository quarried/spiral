#import "browser/local_thumbnail.hpp"
#import <ImageIO/ImageIO.h>
#include <fcntl.h>
#include <unistd.h>

namespace {
NSData *imageBytes(SPNode *item) {
    constexpr NSUInteger limit = 16 * 1024 * 1024;
    if (!item.changeTime || item.size.unsignedLongLongValue > limit) return nil;
    int fd = open(item.url.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (fd == -1) return nil;
    NSFileHandle *file = [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
    struct stat info{};
    if (fstat(fd, &info) || !S_ISREG(info.st_mode) || (info.st_flags & SF_DATALESS) || info.st_size <= 0 ||
        (uint64_t)info.st_size > limit || nanoseconds(info.st_ctimespec) != item.changeTime ||
        ![identityFor(info.st_dev, info.st_ino, info.st_mode) isEqual:item.identity])
        return nil;
    NSData *data = [file readDataUpToLength:info.st_size error:nil];
    if (data.length != (NSUInteger)info.st_size || fstat(file.fileDescriptor, &info) ||
        nanoseconds(info.st_ctimespec) != item.changeTime)
        return nil;
    return data;
}

CGImageRef downsample(CGImageSourceRef source, NSInteger pixels) {
    NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, nullptr));
    double width = [properties[(__bridge NSString *)kCGImagePropertyPixelWidth] doubleValue];
    double height = [properties[(__bridge NSString *)kCGImagePropertyPixelHeight] doubleValue];
    if (width <= 0 || height <= 0 || width * height > 32000000) return nullptr;
    NSDictionary *options = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize : @(pixels),
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform : @YES,
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately : @YES
    };
    return CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
}
}

NSImage *localThumbnail(SPNode *item, CGFloat size, CGFloat scale) {
    if (item.remote || item.cloud || item.unavailable || item.folder || item.alias || item.package || item.mount)
        return nil;
    static NSSet *raster = [NSSet setWithArray:@[ @"png", @"jpg", @"jpeg", @"heic", @"heif", @"webp" ]];
    if (![raster containsObject:item.name.pathExtension.lowercaseString]) return nil;
    NSData *data = imageBytes(item);
    if (!data) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, nullptr);
    if (!source) return nil;
    CGImageRef thumbnail = CGImageSourceGetCount(source) == 1 ? downsample(source, ceil(size * scale)) : nullptr;
    CFRelease(source);
    if (!thumbnail) return nil;
    NSSize points = NSMakeSize(CGImageGetWidth(thumbnail) / scale, CGImageGetHeight(thumbnail) / scale);
    NSImage *image = [[NSImage alloc] initWithCGImage:thumbnail size:points];
    CGImageRelease(thumbnail);
    return image;
}
