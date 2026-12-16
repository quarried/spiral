#import "files/document.hpp"
#import "files/staging.hpp"
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <algorithm>
#include <cmath>

BOOL convertibleImage(SPNode *item) {
    static NSSet *extensions = [NSSet setWithArray:@[
        @"png", @"jpeg", @"jpg", @"jpe", @"heic", @"heif", @"tif", @"tiff", @"webp", @"avif", @"gif", @"bmp",
        @"ico", @"icns", @"dng"
    ]];
    return !item.folder && !item.package && !item.alias && !item.unavailable &&
           [extensions containsObject:item.name.pathExtension.lowercaseString];
}

namespace {
NSDictionary<NSString *, UTType *> *formats() {
    return @{@"png" : UTTypePNG, @"jpg" : UTTypeJPEG, @"heic" : UTTypeHEIC, @"tiff" : UTTypeTIFF};
}
NSError *problem(NSString *message) {
    return [NSError errorWithDomain:@"Spiral" code:1 userInfo:@{NSLocalizedDescriptionKey : message}];
}
BOOL current(SPNode *node) {
    struct stat state{};
    return node.url.isFileURL && node.url.fileSystemRepresentation &&
           !lstat(node.url.fileSystemRepresentation, &state) && S_ISREG(state.st_mode) &&
           !(state.st_flags & SF_DATALESS) && node.changeTime == nanoseconds(state.st_ctimespec) &&
           [node.identity isEqual:identityFor(state.st_dev, state.st_ino, state.st_mode)];
}
CGImageRef copyImage(SPNode *node, NSUInteger limit) {
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)node.url, nullptr);
    if (!source) return nullptr;
    NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, nullptr));
    double width = [properties[(__bridge NSString *)kCGImagePropertyPixelWidth] doubleValue];
    double height = [properties[(__bridge NSString *)kCGImagePropertyPixelHeight] doubleValue];
    double longest = std::max(width, height);
    double scale = limit && limit < longest ? limit / longest : 1;
    CGImageRef image = nullptr;
    if (width > 0 && height > 0 && longest * scale <= 32768 && width * scale * height * scale <= 80000000) {
        NSDictionary *options = @{
            (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
            (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform : @YES,
            (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize : @(ceil(longest * scale)),
            (__bridge NSString *)kCGImageSourceShouldCacheImmediately : @YES
        };
        image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    }
    CFRelease(source);
    return image;
}

CGImageRef opaqueCopy(CGImageRef image) {
    size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(nullptr, width, height, 8, 0, space, kCGImageAlphaNoneSkipLast);
    CGColorSpaceRelease(space);
    if (!context) return nullptr;
    CGRect box = CGRectMake(0, 0, width, height);
    CGContextSetGrayFillColor(context, 1, 1);
    CGContextFillRect(context, box);
    CGContextDrawImage(context, box, image);
    CGImageRef flat = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    return flat;
}

NSError *writeImage(CGImageRef image, NSURL *output, NSString *format, double quality) {
    UTType *type = formats()[format];
    if (!type) return problem(@"Choose a supported image format.");
    CGImageDestinationRef destination = CGImageDestinationCreateWithURL(
        (__bridge CFURLRef)output, (__bridge CFStringRef)type.identifier, 1, nullptr);
    if (!destination) return problem(@"Couldn’t create the image.");
    NSDictionary *options =
        @{(__bridge NSString *)kCGImageDestinationLossyCompressionQuality : @(std::clamp(quality, 0., 1.))};
    CGImageRef pixels = [format isEqual:@"jpg"] ? opaqueCopy(image) : CGImageRetain(image);
    if (pixels) CGImageDestinationAddImage(destination, pixels, (__bridge CFDictionaryRef)options);
    bool done = pixels && CGImageDestinationFinalize(destination);
    CGImageRelease(pixels);
    CFRelease(destination);
    return done ? nil : problem(@"Couldn’t encode the image. Try a smaller size or another format.");
}

NSError *appendPDF(SPNode *node, CGContextRef context, NSProgress *progress, size_t &pages) {
    CGPDFDocumentRef input = CGPDFDocumentCreateWithURL((__bridge CFURLRef)node.url);
    if (!input) return problem([@"Couldn’t open " stringByAppendingString:node.name]);
    NSError *issue = nil;
    size_t count = CGPDFDocumentGetNumberOfPages(input);
    if (!CGPDFDocumentIsUnlocked(input) || !CGPDFDocumentAllowsCopying(input))
        issue = problem(@"Unlock the PDF and make sure copying is allowed before merging it.");
    else if (!count)
        issue = problem(@"A PDF has no readable pages.");
    for (size_t i = 1; !issue && i <= count; ++i) {
        if (!awaitTransfer(progress)) {
            issue = posixError(ECANCELED);
            break;
        }
        CGPDFPageRef page = CGPDFDocumentGetPage(input, i);
        CGRect box = page ? CGPDFPageGetBoxRect(page, kCGPDFCropBox) : CGRectZero;
        if (CGRectIsEmpty(box) || !std::isfinite(box.size.width) || !std::isfinite(box.size.height)) {
            issue = problem(@"A PDF page has an invalid crop box.");
            break;
        }
        box.origin = CGPointZero;
        if (CGPDFPageGetRotationAngle(page) % 180) std::swap(box.size.width, box.size.height);
        CGContextBeginPage(context, &box);
        CGContextSaveGState(context);
        CGContextConcatCTM(context, CGPDFPageGetDrawingTransform(page, kCGPDFCropBox, box, 0, true));
        CGContextDrawPDFPage(context, page);
        CGContextRestoreGState(context);
        CGContextEndPage(context);
        ++pages;
    }
    CGPDFDocumentRelease(input);
    return issue;
}
}

NSArray<NSString *> *imageFormats() {
    NSArray *types = CFBridgingRelease(CGImageDestinationCopyTypeIdentifiers());
    NSMutableArray *result = [NSMutableArray new];
    for (NSString *key in @[ @"png", @"jpg", @"heic", @"tiff" ])
        if ([types containsObject:formats()[key].identifier]) [result addObject:key];
    return result;
}

@implementation SPDocument
- (NSError *)write:(NSURL *)output change:(SPChange *)change {
    BOOL pdf = [self.format isEqual:@"pdf"];
    if (!self.inputs.count || (!pdf && self.inputs.count != 1) ||
        ![self.inputs.firstObject.url.path isEqual:change.source.path])
        return problem(@"Choose the original files again.");
    CGContextRef context = pdf ? CGPDFContextCreateWithURL((__bridge CFURLRef)output, nullptr, nullptr) : nullptr;
    if (pdf && !context) return problem(@"Couldn’t create the PDF.");
    NSError *issue = nil;
    NSDictionary *quarantine = nil;
    size_t pages = 0;
    NSUInteger index = 0;
    for (SPNode *node in self.inputs) {
        @autoreleasepool {
            if (!awaitTransfer(change.progress))
                issue = posixError(ECANCELED);
            else if (!current(node))
                issue = problem(
                    [@"The original changed or isn’t downloaded. Check " stringByAppendingString:node.name]);
            if (issue) break;
            if (change.report) change.report(node.name, index++, self.inputs.count);
            if (!quarantine) [node.url getResourceValue:&quarantine forKey:NSURLQuarantinePropertiesKey error:nil];
            if (pdf && [node.name.pathExtension.lowercaseString isEqual:@"pdf"]) {
                issue = appendPDF(node, context, change.progress, pages);
            } else {
                CGImageRef image = convertibleImage(node) ? copyImage(node, self.longestSide) : nullptr;
                if (!image)
                    issue = problem(
                        [NSString stringWithFormat:
                                      @"Couldn’t read “%@” at this size. Check the file or choose a smaller size.",
                                      node.name]);
                else if (pdf) {
                    CGRect page = CGRectMake(0, 0, CGImageGetWidth(image), CGImageGetHeight(image));
                    CGContextBeginPage(context, &page);
                    CGContextDrawImage(context, page, image);
                    CGContextEndPage(context);
                    ++pages;
                } else
                    issue = writeImage(image, output, self.format, self.quality);
                CGImageRelease(image);
            }
            if (issue) break;
        }
    }
    if (context) {
        CGPDFContextClose(context);
        CGContextRelease(context);
        if (!issue) {
            CGPDFDocumentRef check = CGPDFDocumentCreateWithURL((__bridge CFURLRef)output);
            if (!check || !pages || CGPDFDocumentGetNumberOfPages(check) != pages)
                issue = problem(@"Couldn’t verify the new PDF.");
            if (check) CGPDFDocumentRelease(check);
        }
    }
    if (!issue && quarantine)
        [output setResourceValue:quarantine forKey:NSURLQuarantinePropertiesKey error:&issue];
    if (!issue)
        for (SPNode *input in self.inputs)
            if (!current(input)) return problem(@"A source changed while exporting. Try again.");
    return issue;
}
- (BOOL)writeForChange:(SPChange *)change error:(NSError **)error {
    StagingDirectory stage(change.destination, error);
    NSURL *directory = stage.url();
    if (!directory) return NO;
    NSURL *output = childURL(directory, @"Result");
    NSError *issue = [self write:output change:change];
    if (issue && error) *error = issue;
    return !issue && [change publish:output from:&stage error:error];
}
@end
