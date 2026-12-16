#import "browser/inspection.hpp"
#import "browser/file_views.hpp"

@implementation SPInspectionPanel {
    NSArray<NSURL *> *_urls;
}
- (SPFileContext *)commandContext {
    return self.contextProvider ? self.contextProvider() : nil;
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (self.recordShortcut && event.type == NSEventTypeKeyDown) {
        self.recordShortcut(event);
        return YES;
    }
    return [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent *)event {
    if (self.recordShortcut && event.type == NSEventTypeKeyDown) {
        self.recordShortcut(event);
        return;
    }
    [super sendEvent:event];
}
- (BOOL)acceptsPreviewPanelControl:(QLPreviewPanel *)panel {
    return _urls.count > 0;
}
- (void)beginPreviewPanelControl:(QLPreviewPanel *)panel {
    panel.dataSource = self;
}
- (void)endPreviewPanelControl:(QLPreviewPanel *)panel {
    panel.dataSource = nil;
    _urls = nil;
}
- (NSInteger)numberOfPreviewItemsInPreviewPanel:(QLPreviewPanel *)panel {
    return _urls.count;
}
- (id<QLPreviewItem>)previewPanel:(QLPreviewPanel *)panel previewItemAtIndex:(NSInteger)index {
    return (NSUInteger)index < _urls.count ? _urls[index] : nil;
}
- (void)previewFiles:(NSArray<SPNode *> *)files {
    QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanel;
    NSArray *urls = [files valueForKey:@"url"];
    if (panel.visible && panel.dataSource == self && [_urls isEqual:urls]) {
        [panel orderOut:nil];
        return;
    }
    _urls = urls;
    [panel updateController];
    [panel makeKeyAndOrderFront:nil];
    [panel reloadData];
    panel.currentPreviewItemIndex = 0;
}
@end

@implementation SPInspectionTable
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    [self setDraggingSourceOperationMask:NSDragOperationCopy forLocal:YES];
    [self setDraggingSourceOperationMask:NSDragOperationCopy forLocal:NO];
    return self;
}
- (NSMenu *)menuForRow:(NSInteger)row column:(NSInteger)column {
    if (!self.fileAt || row < 0 || row >= self.numberOfRows) return nil;
    NSString *key = column >= 0 && column < self.numberOfColumns ? self.tableColumns[column].identifier : nil;
    SPNode *item = self.fileAt(row, key);
    if (!item) return nil;
    [self selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    SPFileContext *context = [SPFileContext items:@[ item ]
                                        directory:item.url.URLByDeletingLastPathComponent
                                             pane:nil];
    context.inspectionWindow = self.window;
    return context.menu;
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    return [self menuForRow:[self rowAtPoint:point] column:[self columnAtPoint:point]];
}
- (void)presentSelectionMenu {
    NSInteger row = self.selectedRow;
    if (row >= 0) showMenu([self menuForRow:row column:0], self, [self rectOfRow:row]);
}
- (void)showContextMenuForSelection:(id)sender {
    [self presentSelectionMenu];
}
- (void)keyDown:(NSEvent *)event {
    if (contextKey(event)) {
        [self presentSelectionMenu];
        return;
    }
    if (event.keyCode == 49 && self.fileAt && self.selectedRow >= 0) {
        SPNode *file = self.fileAt(self.selectedRow, nil);
        if (file) [(SPInspectionPanel *)self.window previewFiles:@[ file ]];
        return;
    }
    [super keyDown:event];
}
@end

@implementation SPPreview {
    QLPreviewView *_preview;
    __weak SPPane *_pane;
    NSArray<SPNode *> *_items;
}
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _icon = [SPFileIcon new];
    _icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    [self addSubview:_icon];
    return self;
}
- (void)layout {
    [super layout];
    CGFloat side = MAX(0, MIN(160, MIN(NSWidth(self.bounds), NSHeight(self.bounds)) - 20));
    _icon.frame =
        NSMakeRect(floor(NSMidX(self.bounds) - side / 2), floor(NSMidY(self.bounds) - side / 2), side, side);
}
- (void)display:(NSArray<SPNode *> *)items pane:(SPPane *)pane {
    _pane = pane;
    _items = items;
    SPNode *item = items.firstObject;
    NSURL *url = items.count == 1 && !item.folder && !item.package ? automaticPreviewURL(item) : nil;
    if (url && !_preview) {
        _preview = [[QLPreviewView alloc] initWithFrame:self.bounds style:QLPreviewViewStyleNormal];
        _preview.autostarts = NO;
        pin(_preview, self);
        NSClickGestureRecognizer *menu =
            [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(showPreviewMenu:)];
        menu.buttonMask = 2;
        [_preview addGestureRecognizer:menu];
    }
    _preview.hidden = !url;
    if (url != _preview.previewItem) _preview.previewItem = url;
    _icon.hidden = url || !item;
    _icon.folderURL = nil;
    _icon.files = _icon.hidden ? nil : items;
    _icon.pane = pane;
    _icon.inspect = !pane;
    _icon.image = _icon.hidden ? nil : items.count == 1 ? typeIcon(item, 160) : symbol(@"doc.on.doc");
    _icon.toolTip = !item              ? nil
                    : items.count == 1 ? item.url.path
                                       : [number(items.count) stringByAppendingString:@" items"];
    [_icon setAccessibilityLabel:_icon.toolTip];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    return [self fileMenu];
}
- (NSMenu *)fileMenu {
    if (!_pane && !_items.count) return nil;
    SPFileContext *context =
        [SPFileContext items:_items
                   directory:_pane.url ?: _items.firstObject.url.URLByDeletingLastPathComponent
                        pane:_pane];
    if (!_pane) context.inspectionWindow = self.window;
    return context.menu;
}
- (void)showPreviewMenu:(NSClickGestureRecognizer *)gesture {
    [[self fileMenu] popUpMenuPositioningItem:nil atLocation:[gesture locationInView:self] inView:self];
}
@end
