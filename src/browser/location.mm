#import "browser/file_views.hpp"
#import "browser/inspection.hpp"
#import "files/locations.hpp"

// Leave the document proxy, the toolbar and double-clicking unused titlebar space to AppKit.
static NSRect titleRect(NSWindow *window) {
    id<NSAccessibility> title = window.accessibilityTitleUIElement;
    if ([title respondsToSelector:@selector(accessibilityFrame)]) {
        NSRect frame = [window convertRectFromScreen:title.accessibilityFrame];
        if (!NSIsEmptyRect(frame)) return frame;
    }
    NSButton *icon = [window standardWindowButton:NSWindowDocumentIconButton];
    NSRect origin = [icon convertRect:icon.bounds toView:nil];
    if (icon && !icon.hidden && !NSIsEmptyRect(origin))
        return NSMakeRect(NSMaxX(origin) + 3, NSMinY(origin), 0, NSHeight(origin));
    return NSMakeRect(100, NSMaxY(window.contentLayoutRect), 0,
                      NSHeight(window.frame) - NSMaxY(window.contentLayoutRect));
}

@implementation SPBrowserWindow
- (void)sendEvent:(NSEvent *)event {
    BOOL click = event.type == NSEventTypeLeftMouseDown;
    BOOL context =
        event.type == NSEventTypeRightMouseDown || (click && (event.modifierFlags & NSEventModifierFlagControl));
    if (!self.attachedSheet && (context || (click && event.clickCount == 2))) {
        SPWorkspace *host = (SPWorkspace *)self.windowController;
        NSPoint point = event.locationInWindow;
        NSView *hit = [self.contentView.superview hitTest:point];
        SPPane *pane = hit && hit == host.left.heading    ? host.left
                       : hit && hit == host.right.heading ? host.right
                                                          : nil;
        BOOL inTitle = !pane && point.y >= NSMaxY(self.contentLayoutRect) &&
                       [hit isKindOfClass:NSTextField.class] && ![(NSTextField *)hit isEditable] &&
                       [[(NSTextField *)hit stringValue] isEqual:self.title];
        if (pane || inTitle) {
            pane = pane ?: host.active;
            if (context) {
                NSMenu *menu = [SPFileContext folder:pane.url pane:pane].menu;
                [menu addItem:NSMenuItem.separatorItem];
                NSMenuItem *edit = addCommand(menu, @"location", @selector(editPath:), self);
                edit.representedObject = pane;
                [NSMenu popUpContextMenu:menu withEvent:event forView:self.contentView];
            } else {
                [host editLocation:pane fromView:inTitle ? nil : pane.heading];
            }
            return;
        }
    }
    [super sendEvent:event];
}
- (void)editPath:(NSMenuItem *)sender {
    SPPane *pane = sender.representedObject;
    [pane.host editLocation:pane fromView:nil];
}
@end

@interface SPLocationEditor
    : NSObject <NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSWindowDelegate>
@property NSPanel *panel;
@property NSTextField *input, *hint;
@property NSTableView *table;
@property NSButton *go;
@property NSProgress *task;
@property SPPane *pane;
@property NSArray<SPNode *> *suggestions;
@property SPNode *result;
@property NSURL *server;
@property BOOL compact, above, reveal, completing, searching;
@property NSRect anchor;
@property NSScrollView *scroll;
@property NSLayoutConstraint *listHeight;
- (void)open:(id)sender;
@end

@interface SPAddressPanel : SPInspectionPanel
@end
@implementation SPAddressPanel
- (BOOL)canBecomeKeyWindow {
    return YES;
}
- (BOOL)canBecomeMainWindow {
    return NO;
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if ((event.keyCode == 36 || event.keyCode == 76) && (event.modifierFlags & NSEventModifierFlagCommand)) {
        SPLocationEditor *editor = (SPLocationEditor *)self.delegate;
        editor.reveal = YES;
        [editor open:nil];
        return YES;
    }
    return [super performKeyEquivalent:event];
}
@end

@implementation SPLocationEditor
- (id<NSPasteboardWriting>)tableView:(NSTableView *)table pasteboardWriterForRow:(NSInteger)row {
    if (row < 0 || row >= [self numberOfRowsInTableView:table]) return nil;
    return fileWriter(self.suggestions[row]);
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return self.suggestions.count;
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    SPNode *node = self.suggestions[row];
    CGFloat size = self.compact ? 17 : 22;
    NSImageView *icon = iconView(typeIcon(node, size));
    [icon.widthAnchor constraintEqualToConstant:size].active = YES;
    [icon.heightAnchor constraintEqualToConstant:size].active = YES;
    NSTextField *name = label(node.name, 13);
    NSString *detail = self.compact && self.input.stringValue.length
                           ? (node.folder ? @"Folder" : node.kind)
                           : node.url.URLByDeletingLastPathComponent.path.stringByAbbreviatingWithTildeInPath;
    NSTextField *path = label(detail ?: @"", 11, YES);
    if (self.compact) {
        [path setContentCompressionResistancePriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
        return stack(@[ icon, name, [NSView new], path ], NO, 8);
    }
    return stack(@[ icon, stack(@[ name, path ], YES, 1) ], NO, 9);
}
- (void)controlTextDidBeginEditing:(NSNotification *)note {
    NSTextView *editor = (NSTextView *)self.input.currentEditor;
    editor.automaticQuoteSubstitutionEnabled = NO;
    editor.automaticDashSubstitutionEnabled = NO;
    editor.automaticSpellingCorrectionEnabled = NO;
    editor.automaticTextReplacementEnabled = NO;
}
- (void)controlTextDidChange:(NSNotification *)note {
    [self suggest];
}
- (void)complete {
    if (!self.suggestions.count) return;
    NSString *value = completedPath(self.suggestions[MAX(0, self.table.selectedRow)]);
    self.input.stringValue = value;
    self.input.currentEditor.selectedRange = NSMakeRange(value.length, 0);
    [self suggest];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
    if (command == @selector(cancelOperation:)) {
        [self cancel:nil];
        return YES;
    }
    if (command == @selector(insertNewline:)) {
        [self open:nil];
        return YES;
    }
    if (command == @selector(insertTab:)) {
        if (self.suggestions.count)
            [self complete];
        else {
            if (!self.searching && self.compact) [self suggest];
            self.completing = self.searching;
        }
        return YES;
    }
    NSInteger last = (NSInteger)self.suggestions.count - 1;
    if (last < 0) return NO;
    NSInteger row = self.table.selectedRow;
    if (command == @selector(moveDown:) || command == @selector(moveUp:)) {
        row = command == @selector(moveDown:) ? MIN(last, row + 1) : row < 0 ? last : MAX(0, row - 1);
        [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
        [self.table scrollRowToVisible:row];
        return YES;
    }
    return NO;
}

- (NSArray<SPNode *> *)recentFolders {
    NSMutableOrderedSet<NSString *> *paths = [NSMutableOrderedSet orderedSetWithObject:self.pane.url.path];
    for (NSDictionary *entry in self.pane.past.reverseObjectEnumerator) [paths addObject:entry[@"path"]];
    [paths addObjectsFromArray:[prefs() arrayForKey:@"Favorites"] ?: @[]];
    [paths addObjectsFromArray:@[ NSHomeDirectory(), NSHomeDirectory().stringByDeletingLastPathComponent, @"/" ]];
    NSMutableArray *recent = [NSMutableArray new];
    for (NSString *path in paths) {
        SPNode *folder = [SPNode new];
        folder.folder = YES;
        folder.url = directoryURL(path);
        folder.name = titleFor(folder.url);
        [recent addObject:folder];
    }
    return recent;
}
- (void)position {
    NSWindow *parent = self.pane.host.window;
    NSRect rect = self.anchor;
    CGFloat width = MIN(640, NSWidth(parent.frame) - 36);
    CGFloat x = MAX(10, MIN(NSMinX(rect) - 12, NSWidth(parent.frame) - width - 10));
    CGFloat listHeight =
        MIN((NSUInteger)6, self.suggestions.count) * (self.table.rowHeight + self.table.intercellSpacing.height);
    self.listHeight.constant = listHeight;
    self.scroll.hidden = !self.suggestions.count;
    CGFloat height = 46 + (self.hint.hidden ? 0 : ceil(self.hint.fittingSize.height) + 6) +
                     (self.suggestions.count ? listHeight + 6 : 0);
    CGFloat y = self.above ? NSMidY(rect) - 22 : NSMidY(rect) + 22 - height;
    NSRect frame = [parent convertRectToScreen:NSMakeRect(x, y, width, height)];
    if (parent.screen) {
        NSRect area = parent.screen.visibleFrame;
        frame.origin.y = MAX(NSMinY(area), MIN(NSMaxY(area) - height, NSMinY(frame)));
        frame.origin.x = MAX(NSMinX(area), MIN(NSMaxX(area) - width, NSMinX(frame)));
    }
    [self.panel setFrame:NSIntegralRect(frame) display:YES];
}
- (void)status:(NSString *)text error:(BOOL)error {
    self.hint.stringValue = text ?: @"";
    self.hint.hidden = !text.length;
    self.hint.textColor = error ? NSColor.systemRedColor : NSColor.secondaryLabelColor;
    if (self.compact) [self position];
}
- (void)show:(NSArray<SPNode *> *)rows {
    self.suggestions = rows;
    [self.table deselectAll:nil];
    [self status:nil error:NO];
    [self.table reloadData];
    if (rows.count) [self.table scrollRowToVisible:0];
    self.go.enabled = self.input.stringValue.length || rows.count;
}
- (void)suggest {
    [self.task cancel];
    self.completing = self.searching = NO;
    self.reveal = NO;
    NSString *text = self.input.stringValue;
    if (!self.compact) self.go.title = isServerLocation(text) ? @"Connect…" : @"Go";
    if (!text.length) {
        [self show:self.recentFolders];
        return;
    }
    if (isServerLocation(text)) {
        [self show:@[]];
        return;
    }
    [self show:@[]];
    self.searching = YES;
    NSURL *base = self.pane.url;
    BOOL hidden = self.pane.hidden;
    SPListing *snapshot = self.pane.loading || self.pane.query.length ? nil : self.pane.listing;
    NSProgress *task = self.task = [NSProgress discreteProgressWithTotalUnitCount:1];
    __weak SPLocationEditor *weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (snapshot ? 15 : 65) * NSEC_PER_MSEC),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                       if (task.cancelled) return;
                       NSArray *rows = pathSuggestions(
                           text, base, hidden,
                           ^BOOL {
                               return task.cancelled;
                           },
                           snapshot);
                       dispatch_async(dispatch_get_main_queue(), ^{
                           SPLocationEditor *editor = weak;
                           if (!editor || task.cancelled) return;
                           editor.searching = NO;
                           [editor show:rows];
                           if (editor.completing) [editor complete];
                       });
                   });
}
- (void)navigate {
    SPPane *pane = self.pane;
    if (self.server) {
        [pane.host connectServer:@{@"address" : self.server.absoluteString}];
        return;
    }
    SPNode *node = self.result;
    if (!node) return;
    if (self.reveal && ![node.url.path isEqual:@"/"])
        [pane revealItem:node];
    else if (node.folder) {
        if (![pane.url.path isEqual:node.url.path] || pane.query.length) [pane go:node.url];
    } else {
        [pane revealItem:node];
        if (self.compact)
            [pane.host run:@"open"
                   context:[SPFileContext items:@[ node ]
                                      directory:node.url.URLByDeletingLastPathComponent
                                           pane:pane]];
    }
    [pane focus];
}
- (void)finish:(NSModalResponse)response {
    [self.task cancel];
    if (!self.compact) {
        [self.panel.sheetParent endSheet:self.panel returnCode:response];
        return;
    }
    NSPanel *panel = self.panel;
    if (!panel) return;
    self.panel = nil;
    panel.delegate = nil;
    [panel.parentWindow removeChildWindow:panel];
    [panel orderOut:nil];
    SPWorkspace *host = self.pane.host;
    if (response == NSModalResponseOK) [self navigate];
    if (host.locationEditor == self) host.locationEditor = nil;
}
- (void)windowDidResignKey:(NSNotification *)notification {
    [self finish:NSModalResponseCancel];
}
- (void)cancel:(id)sender {
    SPPane *pane = self.pane;
    BOOL compact = self.compact;
    [self finish:NSModalResponseCancel];
    if (compact) {
        [pane.host.window makeKeyWindow];
        [pane focus];
    }
}
- (void)open:(id)sender {
    if (!self.go.enabled) return;
    [self.task cancel];
    self.searching = NO;
    NSInteger row = self.table.selectedRow;
    NSString *text = self.input.stringValue;
    if (!text.length && row < 0) row = 0;
    if (row >= 0 && (NSUInteger)row < self.suggestions.count) text = self.suggestions[row].url.path;
    if (isServerLocation(text)) {
        self.server = serverAddress(text);
        if (self.server)
            [self finish:NSModalResponseOK];
        else {
            [self status:@"Invalid server address" error:YES];
        }
        return;
    }
    self.go.enabled = NO;
    [self status:nil error:NO];
    NSURL *base = self.pane.url;
    BOOL browsePackages = !self.compact || [text hasSuffix:@"/"];
    NSProgress *task = self.task = [NSProgress discreteProgressWithTotalUnitCount:1];
    __weak SPLocationEditor *weak = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *path = localPath(text, base);
        BOOL folder = NO;
        BOOL exists = path && [files() fileExistsAtPath:path isDirectory:&folder];
        SPNode *node = exists ? [SPNode read:[NSURL fileURLWithPath:path isDirectory:folder]] : nil;
        if (folder && (!node.package || browsePackages)) node.folder = YES;
        dispatch_async(dispatch_get_main_queue(), ^{
            SPLocationEditor *editor = weak;
            if (!editor || task.cancelled) return;
            if (!node) {
                editor.go.enabled = YES;
                editor.reveal = NO;
                [editor status:@"Location unavailable" error:YES];
                return;
            }
            editor.result = node;
            [editor finish:NSModalResponseOK];
        });
    });
}
- (void)prepare:(SPPane *)pane initial:(NSString *)initial {
    self.pane = pane;
    self.input = [NSTextField textFieldWithString:initial ?: @""];
    self.input.font = [NSFont systemFontOfSize:self.compact ? 14 : 16];
    self.input.placeholderString = pane.url.path.stringByAbbreviatingWithTildeInPath;
    self.input.delegate = self;
    self.input.usesSingleLineMode = YES;
    [self.input setContentCompressionResistancePriority:200
                                         forOrientation:NSLayoutConstraintOrientationHorizontal];
    [self.input setAccessibilityLabel:@"Folder path, file path or server address"];
    SPInspectionTable *table = [SPInspectionTable new];
    __weak SPLocationEditor *weak = self;
    table.fileAt = ^SPNode *(NSInteger row, NSString *) {
        return weak.suggestions[row];
    };
    self.table = table;
    self.table.headerView = nil;
    self.table.style = self.compact ? NSTableViewStyleFullWidth : NSTableViewStyleInset;
    self.table.rowHeight = self.compact ? 25 : 40;
    self.table.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    [self.table addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"location"]];
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.target = self;
    self.table.doubleAction = @selector(open:);
    [self.table setAccessibilityLabel:@"Matching locations"];
    self.hint = label(@"", 11, YES);
    self.scroll = scroller(self.table);
}
- (void)edit:(SPPane *)pane fromView:(NSView *)anchor {
    self.compact = YES;
    [self prepare:pane initial:pane.url.path];
    NSWindow *parent = pane.host.window;
    self.anchor = anchor ? [anchor convertRect:anchor.bounds toView:nil] : titleRect(parent);
    self.above = anchor == pane.path;
    self.panel = [[SPAddressPanel alloc] initWithContentRect:NSMakeRect(0, 0, 480, 46)
                                                   styleMask:NSWindowStyleMaskBorderless
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
    self.panel.title = @"Edit Location";
    self.panel.releasedWhenClosed = NO;
    self.panel.hidesOnDeactivate = NO;
    self.panel.delegate = self;
    self.panel.opaque = NO;
    self.panel.hasShadow = YES;
    self.panel.backgroundColor = NSColor.clearColor;
    NSVisualEffectView *background = [NSVisualEffectView new];
    background.material = NSVisualEffectMaterialPopover;
    background.state = NSVisualEffectStateActive;
    background.wantsLayer = YES;
    background.layer.cornerRadius = 13;
    background.layer.masksToBounds = YES;
    self.panel.contentView = background;
    self.go = iconButton(@"arrow.right.circle.fill", @"Open Location", self, @selector(open:));
    self.go.contentTintColor = NSColor.controlAccentColor;
    [self.go.widthAnchor constraintEqualToConstant:22].active = YES;
    self.input.bezelStyle = NSTextFieldRoundedBezel;
    self.input.controlSize = NSControlSizeLarge;
    self.input.lineBreakMode = NSLineBreakByTruncatingHead;
    NSStackView *row = stack(@[ self.input, self.go ], NO, 7);
    [row.heightAnchor constraintEqualToConstant:28].active = YES;
    self.listHeight = [self.scroll.heightAnchor constraintEqualToConstant:0];
    self.listHeight.active = YES;
    self.table.backgroundColor = NSColor.clearColor;
    NSStackView *body =
        stack(self.above ? @[ self.hint, self.scroll, row ] : @[ row, self.scroll, self.hint ], YES, 6, 12);
    body.edgeInsets = NSEdgeInsetsMake(9, 12, 9, 12);
    pin(body, background);
    self.panel.initialFirstResponder = self.input;
    [self show:@[]];
    [parent addChildWindow:self.panel ordered:NSWindowAbove];
    [self.panel makeKeyAndOrderFront:nil];
    [self.input selectText:nil];
}
- (void)present:(SPPane *)pane initial:(NSString *)initial {
    [self prepare:pane initial:initial];
    self.panel = [[SPInspectionPanel alloc]
        initWithContentRect:NSMakeRect(0, 0, 552, 358)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView
                    backing:NSBackingStoreBuffered
                      defer:NO];
    self.panel.title = @"Go to Folder";
    self.panel.titlebarAppearsTransparent = YES;
    self.panel.titleVisibility = NSWindowTitleHidden;
    self.go = [NSButton buttonWithTitle:@"Go" target:self action:@selector(open:)];
    self.go.keyEquivalent = @"\r";
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancel:)];
    cancel.keyEquivalent = @"\e";
    NSStackView *body =
        stack(@[ self.input, self.scroll, self.hint, stack(@[ [NSView new], cancel, self.go ]) ], YES, 10, 16);
    body.edgeInsets = NSEdgeInsetsMake(18, 16, 14, 16);
    pin(body, self.panel.contentView);
    self.panel.initialFirstResponder = self.input;
    [self suggest];
    [pane.host.window beginSheet:self.panel
               completionHandler:^(NSModalResponse result) {
                   [self.task cancel];
                   self.panel = nil;
                   if (result == NSModalResponseOK) [self navigate];
               }];
    if (initial.length) self.input.currentEditor.selectedRange = NSMakeRange(initial.length, 0);
}
@end

@implementation SPWorkspace (Location)
- (void)goToFolder:(NSString *)initial {
    if (!self.window.attachedSheet) [[SPLocationEditor new] present:self.active initial:initial];
}
- (void)editLocation:(SPPane *)pane fromView:(NSView *)anchor {
    if (self.window.attachedSheet || !pane.url) return;
    [self endLocationEditing];
    [self activate:pane];
    self.locationEditor = [SPLocationEditor new];
    [self.locationEditor edit:pane fromView:anchor];
}
- (void)endLocationEditing {
    [self.locationEditor finish:NSModalResponseCancel];
}
@end
