#import "browser/context.hpp"

#import "browser/file_views.hpp"

static BOOL handleKey(SPPane *pane, NSEvent *event) {
    if (event.modifierFlags &
        (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl))
        return NO;
    if ([event.characters isEqual:@"/"] || [event.characters isEqual:@"~"]) {
        [pane.host goToFolder:event.characters];
        return YES;
    }
    if ([prefs() boolForKey:@"CommanderKeys"] && event.charactersIgnoringModifiers.length) {
        NSString *action = nil;
        switch ([event.charactersIgnoringModifiers characterAtIndex:0]) {
        case NSF3FunctionKey:
            action = @"quick";
            break;
        case NSF5FunctionKey:
            action = pane.host.right ? @"copyAcross" : @"copyTo";
            break;
        case NSF6FunctionKey:
            action = pane.host.right ? @"moveAcross" : @"moveTo";
            break;
        case NSF7FunctionKey:
            action = @"folder";
            break;
        case NSF8FunctionKey:
            action = @"trash";
            break;
        }
        if (action) {
            if (!event.isARepeat) [spiralApp() execute:action];
            return YES;
        }
    }
    switch (event.keyCode) {
    case 49:
        [pane.host previewSelection];
        return YES;
    case 36:
    case 76:
        [pane.host run:@"rename"];
        return YES;
    case 48:
        if (pane.host.right && !(event.modifierFlags & NSEventModifierFlagShift) &&
            !NSApp.fullKeyboardAccessEnabled) {
            [[pane.host other] focus];
            return YES;
        }
        break;
    case 53:
        if (pane.query.length) {
            [pane filter:@""];
            return YES;
        }
        break;
    case 123:
        if (pane.mode == 2) {
            [pane.host run:@"up"];
            return YES;
        }
        break;
    case 124:
        if (pane.mode == 2) {
            [pane.host run:@"open"];
            return YES;
        }
        break;
    }
    return NO;
}
@implementation SPTable
- (SPPane *)owner {
    return self.pane;
}
- (NSURL *)folder {
    return self.pane.url;
}
- (NSInteger)rowAtEvent:(NSEvent *)event {
    return [self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
}
- (void)otherMouseDown:(NSEvent *)event {
    if (!pointerAction(self.pane, event, [self rowAtEvent:event])) [super otherMouseDown:event];
}
- (void)pressureChangeWithEvent:(NSEvent *)event {
    if (!pressurePreview(self.pane, event, [self rowAtEvent:event])) [super pressureChangeWithEvent:event];
}
- (BOOL)becomeFirstResponder {
    [self.pane activate];
    return [super becomeFirstResponder];
}
- (void)mouseDown:(NSEvent *)event {
    [self.pane activate];
    [super mouseDown:event];
}
- (void)keyDown:(NSEvent *)event {
    if (contextKey(event)) {
        [self presentSelectionMenu];
        return;
    }
    if (!self.pane && self.selectedRow >= 0 && event.keyCode == 49) {
        [self.owner.host previewItems:@[ [self itemAtRow:self.selectedRow] ]];
        return;
    }
    if (!self.pane || !handleKey(self.pane, event)) [super keyDown:event];
}
- (SPFileContext *)commandContext {
    if (self.pane) return nil;
    SPNode *item =
        self.selectedRow >= 0 && self.selectedRow < self.numberOfRows ? [self itemAtRow:self.selectedRow] : nil;
    return [SPFileContext items:item ? @[ item ] : @[] directory:self.folder pane:self.owner];
}
- (NSMenu *)menuForRow:(NSInteger)row {
    if (!self.folder) return nil;
    if (!self.pane) {
        SPNode *item = row >= 0 && row < self.numberOfRows ? [self itemAtRow:row] : nil;
        return [SPFileContext items:item ? @[ item ] : @[] directory:self.folder pane:self.owner].menu;
    }
    [self.pane focus];
    if (row < 0)
        [self deselectAll:nil];
    else if (![self.selectedRowIndexes containsIndex:row])
        [self selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    return [self.pane.host context];
}
- (void)presentSelectionMenu {
    NSInteger row = self.selectedRow;
    showMenu([self menuForRow:row], self, row >= 0 ? [self rectOfRow:row] : self.visibleRect);
}
- (void)showContextMenuForSelection:(id)sender {
    [self presentSelectionMenu];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    return [self menuForRow:[self rowAtEvent:event]];
}
@end
@implementation SPGrid {
    NSMutableDictionary<NSIndexPath *, SPArtwork *> *_prefetched;
}
- (void)collectionView:(NSCollectionView *)view prefetchItemsAtIndexPaths:(NSArray<NSIndexPath *> *)paths {
    if (!_prefetched) _prefetched = [NSMutableDictionary new];
    NSArray *items = self.pane.listing.items;
    CGFloat size = tileIconSize(self.pane);
    for (NSIndexPath *path in paths) {
        if (_prefetched.count >= 16) break;
        if ((NSUInteger)path.item >= items.count || _prefetched[path]) continue;
        _prefetched[path] = [SPArtwork prefetch:items[path.item] size:size scale:self.window.backingScaleFactor];
    }
}
- (void)collectionView:(NSCollectionView *)view
    cancelPrefetchingForItemsAtIndexPaths:(NSArray<NSIndexPath *> *)paths {
    for (NSIndexPath *path in paths) [self finishPrefetch:path];
}
- (void)finishPrefetch:(NSIndexPath *)path {
    [_prefetched[path] endPrefetch];
    [_prefetched removeObjectForKey:path];
}
- (void)clearPrefetch {
    for (SPArtwork *art in _prefetched.allValues) [art endPrefetch];
    [_prefetched removeAllObjects];
}
- (void)updatePreviews {
    [self clearPrefetch];
    CGFloat size = tileIconSize(self.pane);
    for (SPTile *tile in self.visibleItems)
        if (tile.node) [tile refreshArtworkAtSize:size];
}
- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    if (self.window) [self updatePreviews];
}
- (void)dealloc {
    [self clearPrefetch];
}
- (NSInteger)rowAtEvent:(NSEvent *)event {
    NSIndexPath *index = [self indexPathForItemAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    return index ? index.item : -1;
}
- (void)otherMouseDown:(NSEvent *)event {
    if (!pointerAction(self.pane, event, [self rowAtEvent:event])) [super otherMouseDown:event];
}
- (void)pressureChangeWithEvent:(NSEvent *)event {
    if (!pressurePreview(self.pane, event, [self rowAtEvent:event])) [super pressureChangeWithEvent:event];
}
- (BOOL)becomeFirstResponder {
    [self.pane activate];
    return [super becomeFirstResponder];
}
- (void)presentSelectionMenu {
    NSIndexPath *path = self.selectionIndexPaths.anyObject;
    NSRect rect = path ? [self layoutAttributesForItemAtIndexPath:path].frame : self.visibleRect;
    showMenu([self.pane.host context], self, rect);
}
- (void)showContextMenuForSelection:(id)sender {
    [self presentSelectionMenu];
}
- (void)keyDown:(NSEvent *)event {
    if (contextKey(event)) {
        [self presentSelectionMenu];
        return;
    }
    if (!self.pane || !handleKey(self.pane, event)) [super keyDown:event];
}
- (void)mouseDown:(NSEvent *)event {
    [self.pane activate];
    NSIndexPath *path = [self indexPathForItemAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    [super mouseDown:event];
    if (event.clickCount == 2 && path && [self.selectionIndexPaths containsObject:path])
        [self.pane.host run:@"open"];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    [self.pane focus];
    NSIndexPath *path = [self indexPathForItemAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    if (!path)
        [self deselectAll:nil];
    else if (![self.selectionIndexPaths containsObject:path])
        self.selectionIndexPaths = [NSSet setWithObject:path];
    [self.pane sync];
    return [self.pane.host context];
}
@end
