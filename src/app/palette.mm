#import "files/match.hpp"
#import "app/shortcuts.hpp"
#import "browser/workspace.hpp"

@interface SPPalette : NSObject <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@property NSArray<NSMenuItem *> *items, *filtered;
@property NSTableView *table;
@property NSSearchField *field;
@property NSPanel *panel;
@end

@implementation SPPalette
- (void)show:(NSWindow *)window {
    NSMutableArray *commands = [NSMutableArray new];
    for (NSMenuItem *item in browserCommands())
        if (![item.identifier isEqual:@"palette"] && enabledCommand(item.identifier, spiralApp().current))
            [commands addObject:item];
    self.items = self.filtered =
        [commands sortedArrayUsingComparator:^NSComparisonResult(NSMenuItem *a, NSMenuItem *b) {
            return [commandName(a.identifier) localizedStandardCompare:commandName(b.identifier)];
        }];
    self.panel =
        [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 460, 370)
                                   styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView
                                     backing:NSBackingStoreBuffered
                                       defer:NO];
    self.panel.titleVisibility = NSWindowTitleHidden;
    self.panel.titlebarAppearsTransparent = YES;
    self.field = [NSSearchField new];
    self.field.placeholderString = @"Type a command";
    self.field.controlSize = NSControlSizeLarge;
    self.field.delegate = self;
    self.table = [NSTableView new];
    self.table.headerView = nil;
    self.table.style = NSTableViewStyleInset;
    self.table.rowHeight = 29;
    [self.table addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"actions"]];
    self.table.target = self;
    self.table.doubleAction = @selector(choose:);
    self.table.dataSource = self;
    self.table.delegate = self;
    [self.table setAccessibilityLabel:@"Available commands"];
    NSStackView *box = stack(@[ self.field, scroller(self.table) ], YES, 10, 14);
    box.edgeInsets = NSEdgeInsetsMake(16, 14, 12, 14);
    pin(box, self.panel.contentView);
    [self.table reloadData];
    [self select:0];
    [window beginSheet:self.panel
        completionHandler:^(NSModalResponse r) {
            NSInteger row = self.table.selectedRow;
            if (r == NSModalResponseOK && row >= 0) [spiralApp() execute:self.filtered[row].identifier];
            self.panel = nil;
        }];
    [self.panel makeFirstResponder:self.field];
}
- (void)select:(NSInteger)row {
    if (!self.filtered.count) return;
    row = std::clamp<NSInteger>(row, 0, self.filtered.count - 1);
    [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    [self.table scrollRowToVisible:row];
}
- (void)choose:(id)sender {
    [self.panel.sheetParent endSheet:self.panel returnCode:NSModalResponseOK];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)action {
    if (action == @selector(moveDown:))
        [self select:self.table.selectedRow + 1];
    else if (action == @selector(moveUp:))
        [self select:self.table.selectedRow - 1];
    else if (action == @selector(insertNewline:))
        [self choose:nil];
    else if (action == @selector(cancelOperation:))
        [self.panel.sheetParent endSheet:self.panel returnCode:NSModalResponseCancel];
    else
        return NO;
    return YES;
}
- (void)controlTextDidChange:(NSNotification *)note {
    NSString *query = self.field.stringValue;
    SPNameSearch *search = [[SPNameSearch alloc] initWithText:query];
    NSMutableArray *rows = [NSMutableArray new];
    for (NSMenuItem *item in self.items) {
        NSString *title = commandName(item.identifier);
        if ([search accept:item name:title] ||
            [search accept:item name:[title stringByAppendingFormat:@" %@", item.identifier]])
            [rows addObject:item];
    }
    [search rank:rows];
    self.filtered = rows;
    [self.table reloadData];
    [self select:0];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return self.filtered.count;
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    NSMenuItem *item = self.filtered[row];
    NSImageView *icon = iconView(symbol(specFor(item.identifier).icon) ?: symbol(@"command"));
    icon.contentTintColor = NSColor.secondaryLabelColor;
    [icon.widthAnchor constraintEqualToConstant:20].active = YES;
    NSString *shortcut = shortcutTitle(shortcutCode(item.identifier));
    return stack(@[ icon, label(commandName(item.identifier), 13), [NSView new], label(shortcut, 12, YES) ], NO,
                 8);
}
@end

@implementation SPApplication (Palette)
- (void)palette {
    if (!self.current) [self execute:@"window"];
    [[SPPalette new] show:self.current.window];
}
@end
