#import "browser/drag.hpp"
#import "files/receipt.hpp"
#import "browser/file_views.hpp"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSPasteboardType const SPIdentityType = @"io.spiral.file-identity";

NSArray<NSPasteboardType> *fileDropTypes() {
    return [@[ NSPasteboardTypeFileURL ] arrayByAddingObjectsFromArray:NSFilePromiseReceiver.readableDraggedTypes];
}

void configureFileDrag(id view, BOOL accepts) {
    if (accepts) [view registerForDraggedTypes:fileDropTypes()];
    [view setDraggingSourceOperationMask:NSDragOperationCopy | NSDragOperationMove forLocal:YES];
    [view setDraggingSourceOperationMask:NSDragOperationCopy | NSDragOperationLink forLocal:NO];
}

@interface SPFilePromise : NSObject <NSFilePromiseProviderDelegate>
@property NSString *name;
@property(copy) NSError * (^writeFile)(NSURL *);
@end

@implementation SPFilePromise
- (NSString *)filePromiseProvider:(NSFilePromiseProvider *)provider fileNameForType:(NSString *)type {
    return self.name;
}
- (NSOperationQueue *)operationQueueForFilePromiseProvider:(NSFilePromiseProvider *)provider {
    static NSOperationQueue *writes = [] {
        NSOperationQueue *queue = [NSOperationQueue new];
        queue.maxConcurrentOperationCount = 2;
        return queue;
    }();
    return writes;
}
- (void)filePromiseProvider:(NSFilePromiseProvider *)provider
          writePromiseToURL:(NSURL *)url
          completionHandler:(void (^)(NSError *))complete {
    complete(url.isFileURL ? self.writeFile(url) : posixError(EINVAL));
}
@end

NSFilePromiseProvider *promisedFile(NSString *name, BOOL folder, NSError * (^writeFile)(NSURL *)) {
    if (!validName(name)) return nil;
    SPFilePromise *writer = [SPFilePromise new];
    writer.name = name;
    writer.writeFile = writeFile;
    UTType *type = folder ? UTTypeFolder : [UTType typeWithFilenameExtension:name.pathExtension];
    if (!folder && ![type conformsToType:UTTypeData]) type = UTTypeData;
    NSFilePromiseProvider *promise = [[NSFilePromiseProvider alloc] initWithFileType:type.identifier
                                                                            delegate:writer];
    promise.userInfo = writer;
    return promise;
}

static NSPasteboardItem *urlWriter(NSURL *url, NSString *identity) {
    if (!url.isFileURL) return nil;
    NSPasteboardItem *writer = [NSPasteboardItem new];
    [writer setString:url.absoluteString forType:NSPasteboardTypeFileURL];
    if (identity) [writer setString:identity forType:SPIdentityType];
    return writer;
}

NSPasteboardItem *fileWriter(SPNode *node) {
    return urlWriter(node.url, node.identity);
}

NSPasteboardItem *folderWriter(NSURL *url) {
    BOOL remote = [url.path hasPrefix:@"/Volumes/"] ||
                  [volumeContaining(spiralApp().volumes, url.path)[@"remote"] boolValue];
    return urlWriter(url, remote ? nil : fileIdentity(url));
}

static NSString *disk(NSString *path, NSDictionary *volume) {
    if (volume) return volume[@"path"];
    if ([path hasPrefix:@"/Volumes/"] && path.pathComponents.count >= 3)
        return [@"/Volumes" stringByAppendingPathComponent:path.pathComponents[2]];
    return @"/";
}

NSDragOperation fileOperation(NSArray<NSURL *> *urls, NSURL *destination, NSDragOperation allowed, BOOL local,
                              NSEventModifierFlags flags) {
    if (!destination.isFileURL || !urls.count) return NSDragOperationNone;
    NSString *path = destination.path;
    NSArray *volumes = spiralApp().volumes;
    NSDictionary *volume = volumeContaining(volumes, path);
    if ([volume[@"readOnly"] boolValue] || [path isEqual:[@"~/.Trash" stringByExpandingTildeInPath]])
        return NSDragOperationNone;
    BOOL move = local && (allowed & NSDragOperationMove);
    BOOL canMove = move, sameParent = YES;
    NSString *target = disk(path, volume);
    NSInteger policy = [prefs() integerForKey:@"DragBehavior"];
    for (NSURL *source in urls) {
        NSString *original = source.path;
        if (!source.isFileURL || [original isEqual:path] ||
            [path hasPrefix:[original stringByAppendingString:@"/"]] || [original isEqual:@"/"])
            return NSDragOperationNone;
        if (![source.URLByDeletingLastPathComponent.path isEqual:path]) sameParent = NO;
        NSDictionary *sourceVolume = volumeContaining(volumes, original);
        if ([sourceVolume[@"readOnly"] boolValue] || [original isEqual:sourceVolume[@"path"]] ||
            !canRelocate(source))
            canMove = NO;
        if (![target isEqual:disk(original, sourceVolume)]) move = NO;
    }
    if (flags & NSEventModifierFlagOption) return allowed & NSDragOperationCopy;
    if ((flags & NSEventModifierFlagCommand) && local)
        move = canMove;
    else if (policy == 1)
        move = NO;
    else if (policy == 2)
        move = canMove;
    if (move && canMove) return sameParent ? NSDragOperationNone : NSDragOperationMove;
    return allowed & NSDragOperationCopy;
}

static NSArray<NSURL *> *dragURLs(id<NSDraggingInfo> info) {
    return [info.draggingPasteboard readObjectsForClasses:@[ NSURL.class ]
                                                  options:@{
                                                      NSPasteboardURLReadingFileURLsOnlyKey : @YES
                                                  }];
}

NSDragOperation validateFileDrop(id<NSDraggingInfo> info, NSURL *destination) {
    NSArray *urls = dragURLs(info);
    if (!urls.count && destination.isFileURL &&
        [info.draggingPasteboard availableTypeFromArray:NSFilePromiseReceiver.readableDraggedTypes] &&
        ![volumeContaining(spiralApp().volumes, destination.path)[@"readOnly"] boolValue] &&
        ![destination.path isEqual:[@"~/.Trash" stringByExpandingTildeInPath]])
        return info.draggingSourceOperationMask & NSDragOperationCopy;
    return fileOperation(urls, destination, info.draggingSourceOperationMask, info.draggingSource != nil,
                         NSEvent.modifierFlags);
}

void readDraggedFiles(id<NSDraggingInfo> info, void (^completion)(NSArray<SPNode *> *, NSString *)) {
    NSArray<NSURL *> *urls = dragURLs(info);
    NSMutableDictionary *original = [NSMutableDictionary new];
    // A local drag may cross a live refresh. Never pick up a replacement at the same path.
    if (info.draggingSource) {
        for (NSPasteboardItem *item in info.draggingPasteboard.pasteboardItems) {
            NSString *identity = [item stringForType:SPIdentityType];
            NSString *file = [item stringForType:NSPasteboardTypeFileURL];
            if (identity && file) original[[NSURL URLWithString:file].path] = identity;
        }
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *problem = urls.count ? nil : @"Choose a file or folder.";
        NSArray<SPNode *> *items = readItems(urls, &problem);
        for (SPNode *node in items) {
            NSString *identity = original[node.url.path];
            if (identity && ![identity isEqual:node.identity]) {
                problem = [@"The dragged item changed. " stringByAppendingString:node.url.path];
                break;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(problem ? nil : items, problem);
        });
    });
}

BOOL acceptFileDrop(id<NSDraggingInfo> info, NSURL *destination, SPPane *pane) {
    NSDragOperation op = validateFileDrop(info, destination);
    if (!op || !pane || pane.host.window.attachedSheet) return NO;
    [pane focus];
    __weak SPWorkspace *weak = pane.host;
    if (!dragURLs(info).count) {
        NSArray *providers = [info.draggingPasteboard readObjectsForClasses:@[ NSFilePromiseReceiver.class ]
                                                                    options:nil];
        static NSOperationQueue *receipts = [] {
            NSOperationQueue *queue = [NSOperationQueue new];
            queue.maxConcurrentOperationCount = 2;
            return queue;
        }();
        if (providers.count)
            [receipts addOperationWithBlock:^{
                NSError *issue = nil;
                SPDropReceipt *drop = [[SPDropReceipt alloc] initForFolder:destination error:&issue];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!drop) {
                        [weak alert:@"Couldn’t receive these files" detail:issue.localizedDescription];
                        return;
                    }
                    for (NSFilePromiseReceiver *promise in providers) {
                        [promise receivePromisedFilesAtDestination:drop.url
                            options:@{}
                            operationQueue:receipts
                            reader:^(NSURL *file, NSError *error) {
                                NSError *problem = error;
                                SPChange *change = error ? nil : [drop receive:file error:&problem];
                                dispatch_async(dispatch_get_main_queue(), ^{
                                    if (change)
                                        [spiralApp() submit:@[ change ] title:@"Receive File"];
                                    else
                                        [weak alert:@"Couldn’t receive this item"
                                             detail:problem.localizedDescription];
                                });
                            }];
                    }
                });
            }];
        return providers.count > 0;
    }
    readDraggedFiles(info, ^(NSArray<SPNode *> *items, NSString *problem) {
        SPWorkspace *host = weak;
        if (!host || ![spiralApp().windows containsObject:host]) return;
        if (problem)
            [host alert:@"Couldn’t transfer these items" detail:problem];
        else
            [host transfer:items to:destination move:op == NSDragOperationMove];
    });
    return YES;
}

@implementation SPFileIcon {
    NSPoint _start;
    NSArray<SPNode *> *_pressed;
    NSURL *_pressedFolder;
    BOOL _receiving;
}
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    [self registerForDraggedTypes:fileDropTypes()];
    return self;
}
- (NSURL *)dropTarget {
    if (self.inspect || !self.pane || self.window.attachedSheet) return nil;
    if (self.folderURL) return self.folderURL;
    return self.files.count == 1 && self.files.firstObject.folder ? self.files.firstObject.url : nil;
}
- (void)highlightDrop:(BOOL)active {
    if (active == _receiving) return;
    _receiving = active;
    self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    if (_receiving) {
        [NSColor.controlAccentColor setStroke];
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 1, 1)
                                                             xRadius:4
                                                             yRadius:4];
        ring.lineWidth = 2;
        [ring stroke];
    }
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info {
    return [self draggingUpdated:info];
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info {
    NSURL *folder = self.dropTarget;
    NSDragOperation op =
        folder && info.draggingSource != self ? validateFileDrop(info, folder) : NSDragOperationNone;
    [self highlightDrop:op != NSDragOperationNone];
    return op;
}
- (void)draggingExited:(id<NSDraggingInfo>)info {
    [self highlightDrop:NO];
}
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)info {
    return _receiving && self.dropTarget;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
    [self highlightDrop:NO];
    return acceptFileDrop(info, self.dropTarget, self.pane);
}
- (BOOL)accessibilityPerformPress {
    if (!self.folderURL || !self.pane) return NO;
    [self.pane focus];
    return YES;
}
- (void)showFolder:(NSURL *)url size:(CGFloat)size {
    self.files = nil;
    self.folderURL = url;
    SPNode *node = [SPNode new];
    node.folder = YES;
    self.image = typeIcon(node, size);
    self.toolTip = url.path;
    [self setAccessibilityLabel:titleFor(url)];
}
- (void)mouseDown:(NSEvent *)event {
    _pressed = self.files;
    _pressedFolder = self.folderURL;
    _start = event.locationInWindow;
}
- (void)mouseUp:(NSEvent *)event {
    _pressed = nil;
    if (_pressedFolder) [self.pane focus];
    _pressedFolder = nil;
}
- (void)mouseDragged:(NSEvent *)event {
    NSPoint location = event.locationInWindow;
    if ((!_pressed.count && !_pressedFolder) || hypot(location.x - _start.x, location.y - _start.y) < 3) return;
    NSArray *items = _pressed;
    _pressed = nil;
    NSMutableArray *writers = [NSMutableArray new];
    if (_pressedFolder) {
        NSDraggingItem *drag = [[NSDraggingItem alloc] initWithPasteboardWriter:folderWriter(_pressedFolder)];
        [drag setDraggingFrame:self.bounds contents:self.image];
        [writers addObject:drag];
        _pressedFolder = nil;
    }
    for (SPNode *node in items) {
        NSDraggingItem *drag = [[NSDraggingItem alloc] initWithPasteboardWriter:fileWriter(node)];
        NSImage *image = items.count == 1 ? self.image : typeIcon(node, 32);
        [drag setDraggingFrame:self.bounds contents:image];
        [writers addObject:drag];
    }
    [self beginDraggingSessionWithItems:writers event:event source:self];
}
- (NSDragOperation)draggingSession:(NSDraggingSession *)session
    sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    return context == NSDraggingContextWithinApplication && !self.inspect
               ? NSDragOperationCopy | NSDragOperationMove
               : NSDragOperationCopy;
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    return [self fileMenu];
}
- (NSMenu *)fileMenu {
    if (!self.files.count && !self.folderURL) return nil;
    SPFileContext *context = self.folderURL
                                 ? [SPFileContext folder:self.folderURL pane:self.pane]
                                 : [SPFileContext items:self.files
                                              directory:self.files.firstObject.url.URLByDeletingLastPathComponent
                                                   pane:self.pane];
    if (self.inspect) context.inspectionWindow = self.window;
    return context.menu;
}
- (BOOL)accessibilityPerformShowMenu {
    NSMenu *menu = [self fileMenu];
    if (!menu) return NO;
    showMenu(menu, self, self.bounds);
    return YES;
}
@end

// NSPathControl draws every component into the same icon slot.
static NSImage *pathSymbol(NSString *name) {
    NSImage *source = [symbol(name)
        imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:13
                                                                                     weight:NSFontWeightRegular]];
    NSSize size = source.size;
    if (size.width <= 0 || size.height <= 0) return nil;
    CGFloat scale = 15 / MAX(size.width, size.height);
    NSSize fit = NSMakeSize(size.width * scale, size.height * scale);
    NSImage *image = [NSImage imageWithSize:NSMakeSize(16, 16)
                                    flipped:NO
                             drawingHandler:^BOOL(NSRect box) {
                                 NSRect rect = NSMakeRect(NSMidX(box) - fit.width / 2,
                                                          NSMidY(box) - fit.height / 2, fit.width, fit.height);
                                 [source drawInRect:rect];
                                 return YES;
                             }];
    [image setTemplate:YES];
    return image;
}

@implementation SPPathBar {
    NSArray<NSURL *> *_locations;
}
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.editable = NO;
    self.delegate = self;
    configureFileDrag(self, YES);
    return self;
}
- (void)displayFolder:(NSURL *)url {
    if (!url || [_locations.lastObject.path isEqual:url.path]) return;
    // Setting the control's URL asks AppKit for an icon and metadata for every
    // ancestor on the main thread. Reuse the shared components when possible.
    NSMutableArray *items = [NSMutableArray new], *locations = [NSMutableArray new];
    NSArray<NSPathControlItem *> *previous = self.pathItems;
    NSString *path = @"";
    for (NSString *name in url.path.pathComponents) {
        path = [path stringByAppendingPathComponent:name];
        NSUInteger i = items.count;
        if (i < _locations.count && i < previous.count && [_locations[i].path isEqual:path]) {
            [items addObject:previous[i]];
            [locations addObject:_locations[i]];
            continue;
        }
        NSURL *location = directoryURL(path);
        NSPathControlItem *item = [NSPathControlItem new];
        item.title = titleFor(location);
        if (!i)
            item.image = pathSymbol(@"internaldrive");
        else if ([path isEqual:NSHomeDirectory()])
            item.image = pathSymbol(@"house");
        else {
            SPNode *folder = [SPNode new];
            folder.folder = YES;
            item.image = typeIcon(folder, 16);
        }
        [items addObject:item];
        [locations addObject:location];
    }
    _locations = locations;
    self.pathItems = items;
}
- (NSURL *)locationForItem:(NSPathControlItem *)item {
    if (!item) return nil;
    NSUInteger index = [self.pathItems indexOfObjectIdenticalTo:item];
    return index < _locations.count ? _locations[index] : item.URL;
}
- (NSURL *)locationAtPoint:(NSPoint)point {
    NSPathCell *cell = self.cell;
    NSPathComponentCell *part = [cell pathComponentCellAtPoint:[self convertPoint:point fromView:nil]
                                                     withFrame:self.bounds
                                                        inView:self];
    if (!part) return nil;
    NSUInteger index = [cell.pathComponentCells indexOfObjectIdenticalTo:part];
    return index < self.pathItems.count ? [self locationForItem:self.pathItems[index]] : nil;
}
- (void)mouseDown:(NSEvent *)event {
    if (event.clickCount == 2 && !(event.modifierFlags & NSEventModifierFlagControl)) {
        [self.pane.host editLocation:self.pane fromView:self];
        return;
    }
    [super mouseDown:event];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSURL *folder = [self locationAtPoint:event.locationInWindow] ?: self.pane.url;
    NSMenu *menu = [SPFileContext folder:folder pane:self.pane].menu;
    [menu addItem:NSMenuItem.separatorItem];
    addCommand(menu, @"location", @selector(editPath:), self);
    return menu;
}
- (void)editPath:(id)sender {
    [self.pane.host editLocation:self.pane fromView:self];
}
- (BOOL)pathControl:(NSPathControl *)pathControl
     shouldDragItem:(NSPathControlItem *)item
     withPasteboard:(NSPasteboard *)pasteboard {
    NSURL *folder = [self locationForItem:item];
    if (!folder) return NO;
    [pasteboard clearContents];
    return [pasteboard writeObjects:@[ folderWriter(folder) ]];
}
- (NSDragOperation)pathControl:(NSPathControl *)control validateDrop:(id<NSDraggingInfo>)info {
    return validateFileDrop(info, [self locationAtPoint:info.draggingLocation]);
}
- (BOOL)pathControl:(NSPathControl *)control acceptDrop:(id<NSDraggingInfo>)info {
    return acceptFileDrop(info, [self locationAtPoint:info.draggingLocation], self.pane);
}
@end
