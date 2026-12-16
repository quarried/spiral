#import "browser/utility.hpp"

@implementation SPUtilityController
- (instancetype)initWithTitle:(NSString *)title size:(NSSize)size minimum:(NSSize)minimum {
    SPInspectionPanel *panel =
        [[SPInspectionPanel alloc] initWithContentRect:(NSRect){NSZeroPoint, size}
                                             styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                       NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable
                                               backing:NSBackingStoreBuffered
                                                 defer:NO];
    if (!(self = [super initWithWindow:panel])) return nil;
    panel.title = title;
    panel.delegate = self;
    panel.releasedWhenClosed = NO;
    panel.hidesOnDeactivate = NO;
    panel.allowsFileChanges = YES;
    panel.contentMinSize = minimum;
    panel.tabbingMode = NSWindowTabbingModeDisallowed;
    return self;
}
- (void)present {
    NSWindow *window = self.window;
    if (![spiralApp().utilities containsObject:self]) {
        [spiralApp().utilities addObject:self];
        [window center];
        NSString *key = NSStringFromClass(self.class);
        if (![window setFrameAutosaveName:key]) {
            [window setFrameUsingName:key];
            NSWindow *other = NSApp.keyWindow;
            if ([other.windowController isKindOfClass:self.class])
                [window cascadeTopLeftFromPoint:NSMakePoint(NSMinX(other.frame) + 22, NSMaxY(other.frame) - 22)];
        }
    }
    [window makeKeyAndOrderFront:nil];
}
- (void)showError:(NSError *)error {
    if (self.window.visible && error && !self.window.attachedSheet)
        [[NSAlert alertWithError:error] beginSheetModalForWindow:self.window completionHandler:nil];
}
- (void)windowWillClose:(NSNotification *)notification {
    [self.progress cancel];
    [spiralApp().utilities removeObject:self];
}
@end

@implementation SPUtilityList
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.style = NSTableViewStyleInset;
    self.rowHeight = 24;
    self.allowsMultipleSelection = YES;
    self.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    [self setDraggingSourceOperationMask:NSDragOperationCopy forLocal:YES];
    [self setDraggingSourceOperationMask:NSDragOperationCopy forLocal:NO];
    self.target = self;
    self.doubleAction = @selector(activateRow:);
    return self;
}
- (NSTableColumn *)column:(NSString *)key title:(NSString *)title width:(CGFloat)width {
    NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:key];
    column.title = title;
    column.width = width;
    column.minWidth = MIN(68, width);
    [self addTableColumn:column];
    return column;
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSInteger row = [self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    if (row >= 0 && ![self.selectedRowIndexes containsIndex:row])
        [self selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    if (row < 0) [self deselectAll:nil];
    return self.selectionMenu ? self.selectionMenu() : nil;
}
- (void)showContextMenuForSelection:(id)sender {
    [self presentSelectionMenu];
}
- (void)presentSelectionMenu {
    NSRect rect = self.selectedRow >= 0 ? [self rectOfRow:self.selectedRow] : self.visibleRect;
    if (self.selectionMenu) showMenu(self.selectionMenu(), self, rect);
}
- (BOOL)accessibilityPerformShowMenu {
    if (!self.selectionMenu) return NO;
    [self presentSelectionMenu];
    return YES;
}
- (void)activateRow:(id)sender {
    if (self.openRows && self.selectedRow >= 0) self.openRows();
}
- (void)copy:(id)sender {
    if (self.copyRows && self.selectedRow >= 0) self.copyRows();
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (self.window.firstResponder == self) {
        if (self.keyHandler && self.keyHandler(event)) return YES;
        if (self.copyRows &&
            (event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask) == NSEventModifierFlagCommand &&
            [event.charactersIgnoringModifiers.lowercaseString isEqual:@"c"]) {
            [self copy:nil];
            return YES;
        }
    }
    return [super performKeyEquivalent:event];
}
- (void)keyDown:(NSEvent *)event {
    if (contextKey(event))
        [self presentSelectionMenu];
    else if ((event.keyCode == 36 || event.keyCode == 76) && self.openRows)
        [self activateRow:nil];
    else if (event.keyCode == 49 && self.previewRows)
        self.previewRows();
    else
        [super keyDown:event];
}
@end

void chooseDestination(NSWindow *parent, NSURL *initial, NSString *action, void (^completion)(NSURL *)) {
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.canChooseDirectories = panel.canCreateDirectories = YES;
    panel.canChooseFiles = NO;
    panel.prompt = action;
    panel.directoryURL = initial;
    [panel beginSheetModalForWindow:parent
                  completionHandler:^(NSModalResponse response) {
                      if (response == NSModalResponseOK && panel.URL) completion(panel.URL);
                  }];
}

void copyText(NSString *text) {
    if (!text.length) return;
    NSPasteboard *board = spiralApp().fileBoard;
    [board clearContents];
    [board setString:text forType:NSPasteboardTypeString];
}

NSView *centeredCell(NSView *content) {
    NSTableCellView *cell = [NSTableCellView new];
    [cell addSubview:content];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor],
        [content.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor],
        [content.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor]
    ]];
    return cell;
}
