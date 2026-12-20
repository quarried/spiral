#import "storage/analyzer.hpp"
#import "storage/map_tip.hpp"

#import "storage/map_render.hpp"
#include "viewport.hpp"
#include <cmath>

static NSRect focusArea(const Tile &tile, NSRect bounds) {
    auto r = tile.rect;
    if (tile.header) r.h = std::min(19., r.h);
    return NSIntersectionRect(NSMakeRect(r.x, r.y, r.w, r.h), bounds);
}
static NSString *singleLine(NSString *text) {
    return [[text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]
        componentsJoinedByString:@" "];
}

@implementation SPMapView {
    std::vector<Tile> _tiles;
    HitIndex _index;
    NSSize _size;
    NSTrackingArea *_tracking;
    const Tile *_hover;
    SPMapTip *_tip;
    CGFloat _wheelSpeed;
    BOOL _valid;
    SPMapRenderer *_renderer;
    MapViewport _viewport;
    NSPoint _pressed, _lastDrag;
    BOOL _dragging, _waitingForClick, _enteringPan, _acceptMomentum;
}
- (BOOL)isFlipped {
    return YES;
}
- (BOOL)acceptsFirstResponder {
    return YES;
}
- (BOOL)isOpaque {
    SPAnalyzer *app = self.app;
    return app && app->folder;
}
- (instancetype)initWithFrame:(NSRect)r {
    if ((self = [super initWithFrame:r])) {
        _renderer = [SPMapRenderer new];
        _tip = [[SPMapTip alloc] initWithFrame:NSMakeRect(0, 0, 290, 66)];
        __weak SPMapView *weak = self;
        _tip.content = ^NSString * {
            return [weak hoverText];
        };
        [self addSubview:_tip];
        [self applyControls];
        [self registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
        [self setAccessibilityElement:YES];
        [self setAccessibilityRole:NSAccessibilityGroupRole];
        [self setAccessibilityLabel:@"Disk usage treemap"];
        [self setAccessibilityHelp:
                  @"Use arrow keys to select a tile, Space to preview, Return to open and Control-Return for "
                  @"actions. When zoomed, arrows pan and Option-arrows select. Escape fits the map."];
    }
    return self;
}
- (void)viewWillMoveToWindow:(NSWindow *)window {
    [super viewWillMoveToWindow:window];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if (self.window) [center removeObserver:self name:NSWindowDidResignKeyNotification object:self.window];
    if (window)
        [center addObserver:self
                   selector:@selector(windowResigned:)
                       name:NSWindowDidResignKeyNotification
                     object:window];
    [self clearHover];
}
- (void)windowResigned:(NSNotification *)note {
    _acceptMomentum = _enteringPan = _waitingForClick = _dragging = NO;
    [self clearHover];
}
- (void)applyControls {
    constexpr double speed[] = {.55, 1, 1.65};
    constexpr double duration[] = {0, 1.1, 2.1, 4};
    _wheelSpeed = speed[std::clamp<NSInteger>([prefs() integerForKey:@"WheelSpeed"], 0, 2)];
    _tip.duration = duration[std::clamp<NSInteger>([prefs() integerForKey:@"MapTips"], 0, 3)];
    [self clearHover];
}
- (void)clearHover {
    [_tip dismiss];
    if (!_hover) return;
    _hover = nullptr;
    [self refreshDescription];
}
- (void)invalidateMap {
    [self clearHover];
    _valid = NO;
    _tiles.clear();
    [self setNeedsDisplay:YES];
}
- (spiral::Rect)mapBounds {
    NSRect box = NSInsetRect(self.bounds, 4, 4);
    return {NSMinX(box), NSMinY(box), NSWidth(box), NSHeight(box)};
}
- (CGFloat)zoom {
    return _viewport.zoom();
}
- (BOOL)canNavigate {
    SPAnalyzer *app = self.app;
    return app && app->folder && app->folder->bytes && !app.moving && !self.window.attachedSheet;
}
- (void)viewportChanged {
    [self invalidateMap];
    if (_viewport.fitted() != self.app.zoomControls.hidden) {
        self.app.zoomControls.hidden = _viewport.fitted();
        [self.window invalidateCursorRectsForView:self];
    }
    NSString *level = self.zoom < 10 ? [NSString stringWithFormat:@"%.0f%%", round(self.zoom * 100)]
                                     : [NSString stringWithFormat:@"%.1f×", self.zoom];
    if (![level isEqual:self.app.zoomLevel.title]) {
        self.app.zoomLevel.title = level;
        NSAccessibilityPostNotification(self, NSAccessibilityValueChangedNotification);
    }
}
- (void)fitMap {
    _acceptMomentum = _enteringPan = _waitingForClick = _dragging = NO;
    if (_viewport.fitted()) return;
    _viewport.fit();
    [self viewportChanged];
}
- (void)zoomBy:(CGFloat)factor at:(NSPoint)point {
    if (![self canNavigate]) return;
    if (_viewport.magnify(*self.app->folder, self.mapBounds, {point.x, point.y}, factor)) [self viewportChanged];
}
- (void)panBy:(NSPoint)delta {
    if ([self canNavigate] && _viewport.pan(self.mapBounds, {delta.x, delta.y})) [self viewportChanged];
}
- (BOOL)zoomToSelection {
    SPAnalyzer *app = self.app;
    if (![self canNavigate] || !app->owner || !app->selection ||
        !_viewport.reveal(*app->folder, self.mapBounds, *app->owner, *app->selection))
        return NO;
    [self viewportChanged];
    return YES;
}
- (void)focusTileAt:(NSPoint)point {
    if (![self canNavigate]) return;
    const Tile *tile = [self tileAt:point];
    if (!tile) return;
    auto rect = tile->rect;
    if (rect.w >= NSWidth(self.bounds) * .8 && rect.h >= NSHeight(self.bounds) * .8)
        [self zoomBy:2 at:point];
    else if (_viewport.focus(*self.app->folder, self.mapBounds, rect))
        [self viewportChanged];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (!_viewport.fitted()) [self addCursorRect:self.visibleRect cursor:NSCursor.openHandCursor];
}
- (void)magnifyWithEvent:(NSEvent *)event {
    if (![self canNavigate]) return;
    _acceptMomentum = _enteringPan = NO;
    if (event.phase == NSEventPhaseCancelled || !event.magnification) return;
    [self.window makeFirstResponder:self];
    [self zoomBy:std::max(.05, 1 + event.magnification)
              at:[self convertPoint:event.locationInWindow fromView:nil]];
}
- (void)smartMagnifyWithEvent:(NSEvent *)event {
    if (![self canNavigate]) return;
    [self.window makeFirstResponder:self];
    if (_viewport.fitted())
        [self focusTileAt:[self convertPoint:event.locationInWindow fromView:nil]];
    else
        [self fitMap];
}
- (void)scrollWheel:(NSEvent *)event {
    if (![self canNavigate]) return;
    if (event.phase == NSEventPhaseCancelled) {
        _acceptMomentum = _enteringPan = NO;
        return;
    }
    CGFloat dx = event.scrollingDeltaX, dy = event.scrollingDeltaY;
    if (!dx && !dy) return;
    if (event.momentumPhase && !_acceptMomentum) return;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    BOOL gesture = event.hasPreciseScrollingDeltas && (event.phase || event.momentumPhase || dx);
    [self.window makeFirstResponder:self];
    if (!gesture || (event.modifierFlags & NSEventModifierFlagCommand)) {
        _acceptMomentum = _enteringPan = NO;
        CGFloat delta = event.hasPreciseScrollingDeltas ? dy * .008 : dy * .18;
        if (!event.hasPreciseScrollingDeltas && event.isDirectionInvertedFromDevice) delta = -delta;
        [self zoomBy:std::exp(std::clamp(delta * _wheelSpeed, -.7, .7)) at:point];
        return;
    }
    if (event.phase == NSEventPhaseBegan || _viewport.fitted()) _enteringPan = _viewport.fitted();
    _acceptMomentum = YES;
    // Make room to pan on the first two-finger scroll. Subsequent scrolls
    // translate the map without changing its scale.
    if (_enteringPan && !event.momentumPhase) {
        CGFloat target = MIN(1.5, self.zoom + hypot(dx, dy) / 150);
        [self zoomBy:target / self.zoom at:point];
        if (target >= 1.5 || event.phase == NSEventPhaseEnded) _enteringPan = NO;
    }
    [self panBy:NSMakePoint(dx, dy)];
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
    [self clearHover];
    _valid = YES;
    _size = size;
    _tiles.clear();
    auto view = [self mapBounds];
    if (self.app && self.app->folder) _tiles = layout(*self.app->folder, view, _viewport);
    _index.build(_tiles, view);
}
- (void)drawRect:(NSRect)dirty {
    [self prepare];
    [_renderer draw:_tiles analyzer:self.app clip:NSInsetRect(self.bounds, 4, 4) dirty:dirty];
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
- (void)mouseEntered:(NSEvent *)event {
    [self mouseMoved:event];
}
- (void)mouseMoved:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    auto *tile = [self tileAt:point];
    BOOL changed = _hover != tile;
    _hover = tile;
    if (tile)
        [_tip track:point changedTarget:changed];
    else
        [_tip dismiss];
    if (changed) [self refreshDescription];
}
- (void)refreshDescription {
    if (!self.app) return;
    if (_hover && _hover->entry)
        [self.app describe:_hover->owner entry:_hover->entry];
    else
        [self.app describe:self.app->owner entry:self.app->selection];
}
- (void)mouseExited:(NSEvent *)event {
    [self clearHover];
}
- (const Tile *)tileAt:(NSPoint)p {
    [self prepare];
    return _index.at(_tiles, p.x, p.y);
}
- (NSString *)hoverText {
    auto *t = _hover;
    SPAnalyzer *app = self.app;
    if (!t || !app || !app->folder) return @"";
    NSString *measure = app->snapshot && app->snapshot->measure == Measure::Logical ? @"logical" : @"on disk";
    if (!t->entry)
        return
            [NSString stringWithFormat:@"%@ small items\n%@ %@", number(t->count), sizeText(t->bytes()), measure];
    const Entry &item = *t->entry;
    NSString *summary = [NSString stringWithFormat:@"%@ %@ · %@ of this folder", sizeText(item.bytes), measure,
                                                   share(item.bytes, app->folder->bytes)];
    NSString *detail = native(overlayHint(*t->owner, item, app->mode, app->colorTime, app->folder));
    if (item.folder)
        detail = [NSString stringWithFormat:@"%@ %@", number(item.folder->descendants),
                                            item.folder->descendants == 1 ? @"item" : @"items"];
    else if (t->owner->isOffline(item))
        detail = [detail stringByAppendingString:@" · Cloud only"];
    else if (item.linked)
        detail = [detail stringByAppendingString:@" · Shared hard link"];
    return [NSString
        stringWithFormat:@"%@\n%@\n%@", singleLine(native(t->owner->name(item))), summary, singleLine(detail)];
}
- (void)copy:(id)sender {
    [self.app copySelection:sender];
}
- (void)showContextMenuForSelection:(id)sender {
    [self presentSelectionMenu];
}
- (id)accessibilityValue {
    SPAnalyzer *app = self.app;
    if (!app || !app->folder) return nil;
    if (const auto *type = app->highlight) {
        NSString *suffix =
            type->suffix.empty() ? @"No extension" : [@"." stringByAppendingString:native(type->suffix)];
        return [NSString stringWithFormat:@"%@, %@ files, %@, %.0f percent zoom", suffix, number(type->count),
                                          sizeText(type->bytes), self.zoom * 100];
    }
    if (app->selection && app->owner) {
        const Entry &item = *app->selection;
        return [NSString stringWithFormat:@"%@, %@, %@ of this folder, %.0f percent zoom",
                                          native(app->owner->name(item)), sizeText(item.bytes),
                                          share(item.bytes, app->folder->bytes), self.zoom * 100];
    }
    return [NSString
        stringWithFormat:@"%@, %@, %.0f percent zoom", app.window.title, app.window.subtitle, self.zoom * 100];
}
- (BOOL)accessibilityPerformPress {
    SPAnalyzer *app = self.app;
    if (!app || !app->folder || app.moving || self.window.attachedSheet) return NO;
    if (!app->highlight && (!self.canNavigate || !app->selection)) return NO;
    [app activateRow:self];
    return YES;
}
- (BOOL)accessibilityPerformShowMenu {
    if (!self.window || self.app.moving) return NO;
    [self presentSelectionMenu];
    return YES;
}
- (NSRect)selectedArea {
    [self prepare];
    SPAnalyzer *app = self.app;
    if (app && app->selection)
        for (const auto &tile : _tiles)
            if (tile.entry == app->selection) return focusArea(tile, self.visibleRect);
    return NSZeroRect;
}
- (void)presentSelectionMenu {
    [self clearHover];
    showMenu(self.app.contextMenu, self, self.selectedArea);
}
- (void)selectInDirection:(unsigned short)key {
    if (!self.canNavigate) return;
    NSRect origin = self.selectedArea, bounds = self.visibleRect;
    SPAnalyzer *app = self.app;
    BOOL horizontal = key == 123 || key == 124;
    double sign = key == 123 || key == 126 ? -1 : 1;
    bool filtered = app->highlight || app->listing.filtered();
    const Tile *best = nullptr;
    double bestDistance = INFINITY;
    for (const auto &tile : _tiles) {
        if (tile.entry) {
            if (tile.entry == app->selection ||
                (tile.entry->folder && filtered && app->listing.panel != Panel::Folder))
                continue;
            if (app->highlight ? !app->listing.matches(*app->highlight, *tile.owner, *tile.entry)
                               : filtered && !app->listing.matches(*tile.owner, *tile.entry))
                continue;
        } else if (!filtered || !app->listing.matchesTile(tile, app->highlight))
            continue;
        NSRect area = focusArea(tile, bounds);
        if (NSIsEmptyRect(area)) continue;
        if (best && best->entry && !tile.entry) continue;
        bool preferEntry = best && !best->entry && tile.entry;
        if (NSIsEmptyRect(origin)) {
            if (!best || preferEntry || tile.bytes() > best->bytes()) best = &tile;
            continue;
        }
        double x = NSMidX(area) - NSMidX(origin), y = NSMidY(area) - NSMidY(origin);
        double along = sign * (horizontal ? x : y);
        if (along <= 0) continue;
        double across = std::abs(horizontal ? y : x);
        double gap = std::max(0., across - (horizontal ? NSHeight(area) : NSWidth(area)) / 2);
        double distance = along + across * .25 + gap * 3;
        if (preferEntry || distance < bestDistance) {
            bestDistance = distance;
            best = &tile;
        }
    }
    if (!best) return;
    if (best->entry)
        [app selectOwner:best->owner entry:best->entry];
    else {
        NSRect area = focusArea(*best, bounds);
        [self focusTileAt:NSMakePoint(NSMidX(area), NSMidY(area))];
    }
}
- (void)keyDown:(NSEvent *)ev {
    [self clearHover];
    if (contextKey(ev))
        [self presentSelectionMenu];
    else if (ev.keyCode == 53 && [self.app enabled:@selector(stop:)])
        [self.app stop:self];
    else if (ev.keyCode == 53 && !_viewport.fitted())
        [self fitMap];
    else if (ev.keyCode >= 123 && ev.keyCode <= 126 &&
             (_viewport.fitted() || (ev.modifierFlags & NSEventModifierFlagOption)))
        [self selectInDirection:ev.keyCode];
    else if (ev.keyCode >= 123 && ev.keyCode <= 126) {
        CGFloat step = ev.modifierFlags & NSEventModifierFlagShift ? 160 : 48;
        [self panBy:NSMakePoint(ev.keyCode == 123   ? step
                                : ev.keyCode == 124 ? -step
                                                    : 0,
                                ev.keyCode == 126   ? step
                                : ev.keyCode == 125 ? -step
                                                    : 0)];
    } else if (ev.keyCode == 49)
        [self.app preview:self];
    else if (ev.keyCode == 36 || ev.keyCode == 76)
        [self.app activateRow:self];
    else
        [super keyDown:ev];
}
- (void)otherMouseDown:(NSEvent *)event {
    if (event.buttonNumber == 3)
        [self.app back:self];
    else if (event.buttonNumber == 4)
        [self.app forward:self];
    else
        [super otherMouseDown:event];
}
- (void)mouseDown:(NSEvent *)ev {
    [self clearHover];
    [self.window makeFirstResponder:self];
    _acceptMomentum = _enteringPan = _waitingForClick = _dragging = NO;
    if (![self canNavigate]) return;
    _pressed = _lastDrag = [self convertPoint:ev.locationInWindow fromView:nil];
    if (!_viewport.fitted() && !(ev.modifierFlags & NSEventModifierFlagCommand)) {
        _waitingForClick = YES;
        return;
    }
    [self clickAt:_pressed open:ev.clickCount == 2];
}
- (void)mouseDragged:(NSEvent *)event {
    if (!_waitingForClick || ![self canNavigate]) return;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    if (!_dragging && hypot(point.x - _pressed.x, point.y - _pressed.y) < 3) return;
    _dragging = YES;
    [NSCursor.closedHandCursor set];
    [self panBy:NSMakePoint(point.x - _lastDrag.x, point.y - _lastDrag.y)];
    _lastDrag = point;
}
- (void)mouseUp:(NSEvent *)event {
    if (!_waitingForClick) return;
    _waitingForClick = NO;
    if (_dragging) {
        _dragging = NO;
        [self.window invalidateCursorRectsForView:self];
    } else if ([self canNavigate]) {
        const Tile *tile = [self tileAt:_pressed];
        if (event.clickCount == 2 && tile && !tile->entry)
            [self focusTileAt:_pressed];
        else
            [self clickAt:_pressed open:event.clickCount == 2];
    }
}
- (void)clickAt:(NSPoint)point open:(BOOL)open {
    auto *t = [self tileAt:point];
    if (!t || !t->entry) {
        [self.app selectOwner:nullptr entry:nullptr];
        if (t && open && !self.app.moving) {
            auto first = t->first;
            [self.app navigate:t->owner];
            self.app.split.splitViewItems.firstObject.collapsed = NO;
            if (self.app->listing.panel == Panel::Folder && !self.app->listing.filtered() &&
                first < self.app->listing.size())
                [self.app.table scrollRowToVisible:first];
        }
        return;
    }
    [self.app selectOwner:t->owner entry:t->entry];
    if (open) [self.app activateRow:self];
}
- (NSMenu *)menuForEvent:(NSEvent *)ev {
    [self clearHover];
    auto *t = [self tileAt:[self convertPoint:ev.locationInWindow fromView:nil]];
    [self.window makeFirstResponder:self];
    [self.app selectOwner:t && t->entry ? t->owner : nullptr entry:t ? t->entry : nullptr];
    NSMenu *menu = self.app.contextMenu;
    if (t && !t->entry) {
        NSMenuItem *focus = [menu insertItemWithTitle:@"Zoom to Small Items"
                                               action:@selector(focusMenuItem:)
                                        keyEquivalent:@""
                                              atIndex:0];
        focus.target = self;
        focus.image = symbol(@"plus.magnifyingglass");
        focus.representedObject = [NSValue valueWithPoint:[self convertPoint:ev.locationInWindow fromView:nil]];
    }
    return menu;
}
- (void)focusMenuItem:(NSMenuItem *)sender {
    [self focusTileAt:[sender.representedObject pointValue]];
}
- (NSURL *)droppedURL:(id<NSDraggingInfo>)sender {
    if (self.app.moving || self.window.attachedSheet) return nil;
    NSArray<NSURL *> *urls =
        [sender.draggingPasteboard readObjectsForClasses:@[ NSURL.class ]
                                                 options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}];
    return urls.count == 1 ? urls.firstObject : nil;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return [self droppedURL:sender] ? NSDragOperationCopy : NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSURL *url = [self droppedURL:sender];
    if (!url) return NO;
    [self.app application:NSApp openURLs:@[ url ]];
    return YES;
}
@end
