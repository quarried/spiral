#pragma once
#import "browser/context.hpp"

void configureFileDrag(id view, BOOL accepts = NO);
NSPasteboardItem *fileWriter(SPNode *node);
NSPasteboardItem *folderWriter(NSURL *url);
NSFilePromiseProvider *promisedFile(NSString *name, BOOL folder, NSError * (^writeFile)(NSURL *));
NSArray<NSPasteboardType> *fileDropTypes();
NSDragOperation fileOperation(NSArray<NSURL *> *urls, NSURL *destination, NSDragOperation allowed, BOOL local,
                              NSEventModifierFlags flags);
NSDragOperation validateFileDrop(id<NSDraggingInfo> info, NSURL *destination);
void readDraggedFiles(id<NSDraggingInfo> info, void (^completion)(NSArray<SPNode *> *, NSString *));
BOOL acceptFileDrop(id<NSDraggingInfo> info, NSURL *destination, SPPane *pane);

@interface SPFileIcon : NSImageView <NSDraggingSource>
@property NSArray<SPNode *> *files;
@property NSURL *folderURL;
@property(weak) SPPane *pane;
@property BOOL inspect;
- (void)showFolder:(NSURL *)url size:(CGFloat)size;
@end

@interface SPPathBar : NSPathControl <NSPathControlDelegate>
@property(weak) SPPane *pane;
- (void)displayFolder:(NSURL *)url;
- (NSURL *)locationForItem:(NSPathControlItem *)item;
@end
