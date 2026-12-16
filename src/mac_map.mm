#import "mac.hpp"

@implementation BrowserWindow
- (BOOL)acceptsPreviewPanelControl:(QLPreviewPanel *)panel {
    return YES;
}
- (void)beginPreviewPanelControl:(QLPreviewPanel *)panel {
    panel.dataSource = self;
}
- (void)endPreviewPanelControl:(QLPreviewPanel *)panel {
    panel.dataSource = nil;
}
- (NSInteger)numberOfPreviewItemsInPreviewPanel:(QLPreviewPanel *)panel {
    return self.previewURL ? 1 : 0;
}
- (id<QLPreviewItem>)previewPanel:(QLPreviewPanel *)panel previewItemAtIndex:(NSInteger)index {
    return self.previewURL;
}
@end

@implementation UsageCell
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    if (self.fraction <= 0) return;
    [self.ink setFill];
    NSRect r = self.bounds;
    r.origin.x = 23;
    r.origin.y = self.isFlipped ? r.size.height - 2 : 0;
    r.size = NSMakeSize(MAX(1, (r.size.width - 26) * self.fraction), 2);
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:1 yRadius:1] fill];
}
@end

@implementation FileTable
- (void)keyDown:(NSEvent *)ev {
    if (ev.keyCode == 36 || ev.keyCode == 76)
        [self.app activateRow:self];
    else if (ev.keyCode == 49)
        [self.app preview:self];
    else
        [super keyDown:ev];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSInteger row = [self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    if (row < 0 || self.app->listing.type(row)) return nil;
    [self.window makeFirstResponder:self];
    [self selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    return [self.app contextMenu];
}
@end

@implementation MapView {
    std::vector<Tile> _tiles;
    HitIndex _index;
    NSSize _size;
    NSTrackingArea *_tracking;
    const Tile *_hover;
    BOOL _valid;
    NSMutableDictionary<NSNumber *, NSColor *> *_inks;
}
- (BOOL)isFlipped {
    return YES;
}
- (BOOL)acceptsFirstResponder {
    return YES;
}
- (BOOL)isOpaque {
    return YES;
}
- (instancetype)initWithFrame:(NSRect)r {
    if ((self = [super initWithFrame:r])) {
        _inks = [NSMutableDictionary new];
        [self registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
        [self setAccessibilityElement:YES];
        [self setAccessibilityRole:NSAccessibilityGroupRole];
        [self setAccessibilityLabel:@"Disk usage treemap"];
    }
    return self;
}
- (void)invalidateMap {
    _hover = nullptr;
    _valid = NO;
    _tiles.clear();
    [self setNeedsDisplay:YES];
}
- (void)redrawEntry:(const Entry *)entry {
    if (!entry || !_valid) return;
    auto it = std::find_if(_tiles.begin(), _tiles.end(), [&](const Tile &t) { return t.entry == entry; });
    if (it == _tiles.end()) return;
    auto r = it->rect;
    [self setNeedsDisplayInRect:NSMakeRect(r.x, r.y, r.w, r.h)];
}
- (void)prepare {
    NSSize size = self.bounds.size;
    if (_valid && NSEqualSizes(_size, size)) return;
    _hover = nullptr;
    _valid = YES;
    _size = size;
    _tiles.clear();
    if (self.app->folder) _tiles = layout(*self.app->folder, {4, 4, size.width - 8, size.height - 8});
    _index.build(_tiles, {4, 4, size.width - 8, size.height - 8});
    [self removeAllToolTips];
    [self addToolTipRect:self.bounds owner:self userData:nullptr];
}
- (NSColor *)ink:(unsigned)c {
    NSColor *ink = _inks[@(c)];
    if (!ink) {
        ink = rgb(c);
        _inks[@(c)] = ink;
    }
    return ink;
}
- (void)drawRect:(NSRect)dirty {
    App *app = self.app;
    [(app->folder && app->folder->bytes ? [self ink:0x15232E] : NSColor.windowBackgroundColor) setFill];
    NSRectFill(NSIntersectionRect(dirty, self.bounds));
    [self prepare];
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.lineBreakMode = NSLineBreakByTruncatingMiddle;
    NSDictionary *labels = @{
        NSFontAttributeName : [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName : NSColor.whiteColor,
        NSParagraphStyleAttributeName : style
    };
    NSDictionary *sizes = @{
        NSFontAttributeName : [NSFont monospacedDigitSystemFontOfSize:10 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName : [NSColor colorWithWhite:1 alpha:.87],
        NSParagraphStyleAttributeName : style
    };
    NSRect selected = NSZeroRect;
    for (const auto &t : _tiles) {
        const auto r = t.rect;
        NSRect box = NSInsetRect(NSMakeRect(r.x, r.y, r.w, r.h), .65, .65);
        if (NSIsEmptyRect(box) || !NSIntersectsRect(dirty, box)) continue;
        unsigned c = t.entry ? colorOf(*t.owner, *t.entry, app->mode, app->colorTime, app->folder) : 0x516371;
        bool dim = app->highlight && t.entry && !t.entry->folder &&
                   !app->listing.matches(*app->highlight, *t.owner, *t.entry);
        CGContextSetAlpha(ctx, dim ? .28 : 1);
        CGContextSetFillColorWithColor(ctx, [self ink:c].CGColor);
        if (r.w > 18 && r.h > 18) {
            auto shape = CGPathCreateWithRoundedRect(box, 3, 3, nullptr);
            CGContextAddPath(ctx, shape);
            CGContextFillPath(ctx);
            CGPathRelease(shape);
        } else
            CGContextFillRect(ctx, box);
        if (!t.entry) continue;
        if (t.entry == app->selection) selected = box;
        if (r.w < 51 || r.h < 20 || (t.entry->folder && !t.header)) continue;
        CGFloat width = r.w - 14;
        if (t.header && r.w > 136) {
            NSString *size = sizeText(t.entry->bytes);
            CGFloat w = ceil([size sizeWithAttributes:sizes].width);
            [size drawAtPoint:NSMakePoint(r.x + r.w - w - 7, r.y + 4) withAttributes:sizes];
            width -= w + 7;
        }
        [native(t.owner->name(*t.entry)) drawInRect:NSMakeRect(r.x + 7, r.y + (t.header ? 3 : 4), width, 15)
                                     withAttributes:labels];
        if (!t.entry->folder && r.w >= 68 && r.h >= 39)
            [sizeText(t.entry->bytes) drawInRect:NSMakeRect(r.x + 7, r.y + 20, width, 14) withAttributes:sizes];
    }
    CGContextSetAlpha(ctx, 1);
    if (selected.size.width > 3 && selected.size.height > 3) {
        [NSColor.whiteColor setStroke];
        NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(selected, 1, 1)
                                                                xRadius:2
                                                                yRadius:2];
        outline.lineWidth = 2;
        [outline stroke];
    }
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                             options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
                                                     NSTrackingInVisibleRect | NSTrackingActiveInKeyWindow
                                               owner:self
                                            userInfo:nil];
    [self addTrackingArea:_tracking];
}
- (void)mouseMoved:(NSEvent *)event {
    auto *t = [self tileAt:[self convertPoint:event.locationInWindow fromView:nil]];
    if (_hover == t) return;
    _hover = t;
    [self refreshDescription];
}
- (void)refreshDescription {
    if (_hover && _hover->entry)
        [self.app describe:_hover->owner entry:_hover->entry];
    else
        [self.app describe:self.app->owner entry:self.app->selection];
}
- (void)mouseExited:(NSEvent *)event {
    _hover = nullptr;
    [self refreshDescription];
}
- (const Tile *)tileAt:(NSPoint)p {
    [self prepare];
    return _index.at(_tiles, p.x, p.y);
}
- (NSString *)view:(NSView *)v stringForToolTip:(NSToolTipTag)tag point:(NSPoint)p userData:(void *)data {
    auto *t = [self tileAt:p];
    if (t && !t->entry)
        return [NSString stringWithFormat:@"%@ small items · %@\n%@\nDouble-click to browse these items.",
                                          number(t->count), sizeText(t->bytes()),
                                          native(pathOf(*self.app->snapshot, *t->owner))];
    return t ? [self.app tip:t->owner entry:t->entry] : nil;
}
- (void)keyDown:(NSEvent *)ev {
    if (ev.keyCode == 49)
        [self.app preview:self];
    else if (ev.keyCode == 36 || ev.keyCode == 76)
        [self.app activateRow:self];
    else
        [super keyDown:ev];
}
- (void)mouseDown:(NSEvent *)ev {
    [self.window makeFirstResponder:self];
    auto *t = [self tileAt:[self convertPoint:ev.locationInWindow fromView:nil]];
    if (!t || !t->entry) {
        [self.app selectOwner:nullptr entry:nullptr];
        if (t && ev.clickCount == 2 && !self.app.moving) {
            auto first = t->first;
            [self.app navigate:t->owner];
            self.app.split.splitViewItems.firstObject.collapsed = NO;
            [self.app.table scrollRowToVisible:first];
        }
        return;
    }
    [self.app selectOwner:t->owner entry:t->entry];
    if (ev.clickCount == 2) [self.app activateRow:self];
}
- (NSMenu *)menuForEvent:(NSEvent *)ev {
    auto *t = [self tileAt:[self convertPoint:ev.locationInWindow fromView:nil]];
    if (!t || !t->entry) return nil;
    [self.window makeFirstResponder:self];
    [self.app selectOwner:t->owner entry:t->entry];
    return [self.app contextMenu];
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return NSDragOperationCopy;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSURL *url = [[sender.draggingPasteboard readObjectsForClasses:@[ NSURL.class ]
                                                           options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}]
        firstObject];
    NSNumber *isDir = nil;
    [url getResourceValue:&isDir forKey:NSURLIsDirectoryKey error:nil];
    if (isDir.boolValue) [self.app start:url];
    return isDir.boolValue;
}
@end
