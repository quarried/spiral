#import "files/match.hpp"
#import "app/shortcuts.hpp"
#import "browser/utility.hpp"

namespace {
NSMutableDictionary<NSString *, NSString *> *overrides() {
    static NSMutableDictionary *saved =
        [[prefs() dictionaryForKey:@"KeyboardShortcuts"] mutableCopy] ?: [NSMutableDictionary new];
    return saved;
}
void collect(NSMenu *menu, NSMutableDictionary *result) {
    if (menu == NSApp.servicesMenu) return;
    for (NSMenuItem *item in menu.itemArray) {
        if (item.hidden) continue;
        if (item.submenu)
            collect(item.submenu, result);
        else if (item.identifier && item.action == @selector(invoke:) && specFor(item.identifier))
            result[item.identifier] = item;
    }
}
BOOL validKey(NSString *key) {
    if (key.length != 1) return NO;
    return [NSCharacterSet.alphanumericCharacterSet characterIsMember:[key characterAtIndex:0]] ||
           [@"-=[]\\;',./`↑↓\b" containsString:key];
}
BOOL validCode(NSString *code) {
    if (![code isKindOfClass:NSString.class] || code.length > 4) return NO;
    if (!code.length) return YES;
    if (!validKey([code substringFromIndex:code.length - 1])) return NO;
    NSString *flags = [code substringToIndex:code.length - 1];
    return [@[ @"", @"^", @"~", @"$", @"^~", @"^$", @"~$", @"^~$" ] containsObject:flags];
}
BOOL editable(NSString *key) {
    return specFor(key) && !commandIn(key, {@"settings", @"cut", @"copy", @"paste", @"all", @"undo", @"redo"});
}
void updateMenus(NSMenu *menu) {
    if (menu == NSApp.servicesMenu) return;
    for (NSMenuItem *item in menu.itemArray) {
        if (item.submenu)
            updateMenus(item.submenu);
        else if (item.action == @selector(invoke:) && item.identifier) {
            NSString *code = shortcutCode(item.identifier);
            if (item.hidden) {
                BOOL alternate = [item.identifier isEqual:@"larger"] && [code isEqual:@"="];
                BOOL shifted = [item.identifier isEqual:@"hidden"] && [code isEqual:@"$."];
                item.keyEquivalent = alternate ? @"+" : shifted ? @">" : @"";
            } else
                applyShortcut(item, code);
        }
    }
}
void save(NSDictionary *settings) {
    [prefs() setObject:settings forKey:@"KeyboardShortcuts"];
    [overrides() setDictionary:settings];
    SPApplication *app = spiralApp();
    updateMenus(app.browserMenu);
    for (SPWorkspace *window in app.windows) {
        for (NSToolbarItem *item in window.window.toolbar.items) {
            if (specFor(item.itemIdentifier)) item.toolTip = commandHint(item.itemIdentifier);
            if ([item isKindOfClass:NSMenuToolbarItem.class]) updateMenus(((NSMenuToolbarItem *)item).menu);
        }
        for (NSInteger i = 0; i < 4; ++i)
            [window.views setToolTip:commandHint([NSString stringWithFormat:@"view%ld", (long)i], viewNames()[i])
                          forSegment:i];
        [window reloadPlaces];
        [window sync];
    }
}
}

NSArray<NSMenuItem *> *browserCommands() {
    NSMutableDictionary *result = [NSMutableDictionary new];
    collect(spiralApp().browserMenu, result);
    return result.allValues;
}
NSString *commandName(NSString *key) {
    NSString *title = specFor(key).title;
    if ([title hasPrefix:@"as "]) return [@"View " stringByAppendingString:title];
    if ([key hasPrefix:@"sort-"]) return [@"Sort by " stringByAppendingString:title];
    if ([key hasPrefix:@"column-"]) return [@"Show Column · " stringByAppendingString:title];
    return title;
}
NSString *shortcutCode(NSString *key) {
    if (!key) return @"";
    NSString *value = overrides()[key];
    if (value && editable(key) && validCode(value)) return value;
    return specFor(key).shortcut ?: @"";
}
NSString *shortcutTitle(NSString *code) {
    if (!code.length) return @"";
    NSString *key = [code substringFromIndex:code.length - 1];
    return [NSString stringWithFormat:@"%@%@%@⌘%@", [code containsString:@"^"] ? @"⌃" : @"",
                                      [code containsString:@"~"] ? @"⌥" : @"",
                                      [code containsString:@"$"] ? @"⇧" : @"",
                                      [key isEqual:@"\b"] ? @"⌫" : key.uppercaseString];
}
NSString *commandHint(NSString *key, NSString *title) {
    NSString *value = title ?: specFor(key).hint;
    NSString *shortcut = shortcutTitle(shortcutCode(key));
    return shortcut.length ? [NSString stringWithFormat:@"%@ (%@)", value, shortcut] : value;
}
void applyShortcut(NSMenuItem *item, NSString *code) {
    NSString *key = code.length ? [code substringFromIndex:code.length - 1] : @"";
    if ([key isEqual:@"↑"] || [key isEqual:@"↓"])
        key = [NSString
            stringWithFormat:@"%C", (unichar)([key isEqual:@"↑"] ? NSUpArrowFunctionKey : NSDownArrowFunctionKey)];
    item.keyEquivalent = key;
    NSEventModifierFlags flags = NSEventModifierFlagCommand;
    if ([code containsString:@"$"]) flags |= NSEventModifierFlagShift;
    if ([code containsString:@"~"]) flags |= NSEventModifierFlagOption;
    if ([code containsString:@"^"]) flags |= NSEventModifierFlagControl;
    item.keyEquivalentModifierMask = flags;
}
NSString *shortcutForEvent(NSEvent *event) {
    NSEventModifierFlags flags = event.modifierFlags;
    if (!(flags & NSEventModifierFlagCommand)) return nil;
    NSString *key;
    switch (event.keyCode) {
    case 126:
        key = @"↑";
        break;
    case 125:
        key = @"↓";
        break;
    case 51:
        key = @"\b";
        break;
    default:
        key = [event charactersByApplyingModifiers:0].lowercaseString;
    }
    if (!validKey(key)) return nil;
    return [NSString stringWithFormat:@"%@%@%@%@", flags & NSEventModifierFlagControl ? @"^" : @"",
                                      flags & NSEventModifierFlagOption ? @"~" : @"",
                                      flags & NSEventModifierFlagShift ? @"$" : @"", key];
}
NSString *changeShortcut(NSString *key, NSString *code) {
    if (!editable(key) || !validCode(code)) return @"Choose a command and a shortcut that includes ⌘.";
    if (code.length) {
        if (commandIn(code, {@"q", @"h", @"~h", @"m", @"w", @"^f", @"$[", @"$]", @"$w", @"~w", @"$q", @"~q",
                             @"~$q", @"`", @"$`"}))
            return [shortcutTitle(code) stringByAppendingString:@" is reserved for a window or system command."];
        for (NSMenuItem *item in browserCommands()) {
            if ([item.identifier isEqual:key]) continue;
            NSString *other = shortcutCode(item.identifier);
            if ([other isEqual:code] || ([other isEqual:@"="] && [code isEqual:@"$="]) ||
                ([other isEqual:@"$="] && [code isEqual:@"="]))
                return [NSString stringWithFormat:@"%@ is already assigned to “%@”.", shortcutTitle(code),
                                                  specFor(item.identifier).title];
        }
    }
    NSMutableDictionary *settings = [overrides() mutableCopy];
    if ([code isEqual:specFor(key).shortcut])
        [settings removeObjectForKey:key];
    else
        settings[key] = code;
    save(settings);
    return nil;
}
@interface SPKeyboardEditor
    : SPUtilityController <NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate>
@property SPUtilityList *table;
@property NSArray<NSMenuItem *> *all, *rows;
@property NSSearchField *search;
@property NSButton *record, *clear, *restore, *defaults;
@property NSTextField *message;
@property NSString *recording;
@end

@implementation SPKeyboardEditor
- (instancetype)init {
    if (!(self = [super initWithTitle:@"Keyboard Shortcuts"
                                 size:NSMakeSize(536, 442)
                              minimum:NSMakeSize(496, 306)]))
        return nil;
    self.all = [browserCommands() sortedArrayUsingComparator:^NSComparisonResult(NSMenuItem *a, NSMenuItem *b) {
        return [commandName(a.identifier) localizedStandardCompare:commandName(b.identifier)];
    }];
    self.search = [NSSearchField new];
    self.search.placeholderString = @"Filter commands";
    self.search.delegate = self;
    self.table = [SPUtilityList new];
    self.table.allowsMultipleSelection = NO;
    [self.table setAccessibilityLabel:@"Browser commands"];
    [self.table column:@"name" title:@"Command" width:316];
    [self.table column:@"keys" title:@"Shortcut" width:130];
    self.table.delegate = self;
    self.table.dataSource = self;
    __weak SPKeyboardEditor *weak = self;
    self.table.openRows = ^{
        [weak record:nil];
    };
    self.table.selectionMenu = ^{
        return [weak menu];
    };
    self.message = label(@"", 12, YES);
    self.defaults = [NSButton buttonWithTitle:@"Restore All…" target:self action:@selector(resetAll:)];
    self.record = [NSButton buttonWithTitle:@"Record Shortcut" target:self action:@selector(record:)];
    self.clear = [NSButton buttonWithTitle:@"Clear" target:self action:@selector(remove:)];
    self.restore = [NSButton buttonWithTitle:@"Restore" target:self action:@selector(reset:)];
    self.restore.toolTip = @"Use the original shortcut for this command";
    NSStackView *footer = stack(@[ self.defaults, [NSView new], self.restore, self.clear, self.record ], NO, 8);
    NSStackView *body = stack(@[ self.search, scroller(self.table), self.message, footer ], YES, 10, 14);
    body.edgeInsets = NSEdgeInsetsMake(12, 14, 14, 14);
    pin(body, self.window.contentView);
    self.window.initialFirstResponder = self.search;
    [self filterCommands];
    return self;
}
- (void)controlTextDidChange:(NSNotification *)note {
    [self filterCommands];
}
- (void)filterCommands {
    NSString *text = self.search.stringValue;
    SPNameSearch *search = [[SPNameSearch alloc] initWithText:text];
    NSMutableArray *rows = [NSMutableArray new];
    for (NSMenuItem *item in self.all)
        if ([search accept:item name:commandName(item.identifier)] ||
            [search accept:item name:shortcutTitle(shortcutCode(item.identifier))])
            [rows addObject:item];
    [search rank:rows];
    self.rows = rows;
    [self.table deselectAll:nil];
    [self.table reloadData];
    if (self.rows.count) {
        [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        [self.table scrollRowToVisible:0];
    }
    [self update];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return self.rows.count;
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    NSString *key = self.rows[row].identifier;
    if ([column.identifier isEqual:@"keys"]) {
        NSString *code = shortcutTitle(shortcutCode(key));
        return centeredCell(label(code.length ? code : @"—", 13, !overrides()[key]));
    }
    SPCommand *spec = specFor(key);
    NSImageView *image = iconView(symbol(spec.icon) ?: symbol(@"command"));
    image.contentTintColor = NSColor.secondaryLabelColor;
    [image.widthAnchor constraintEqualToConstant:20].active = YES;
    return centeredCell(stack(@[ image, label(commandName(key), 13) ], NO, 8));
}
- (NSString *)selection {
    NSInteger row = self.table.selectedRow;
    return row >= 0 && (NSUInteger)row < self.rows.count ? self.rows[row].identifier : nil;
}
- (void)update {
    NSString *key = self.selection;
    BOOL editing = !!self.recording;
    self.defaults.enabled = !editing && overrides().count;
    self.record.enabled = key && editable(key);
    self.record.title = editing ? @"Cancel" : @"Record Shortcut";
    self.restore.enabled = key && overrides()[key] && !editing;
    self.clear.enabled = self.record.enabled && !editing && shortcutCode(key).length;
    self.message.stringValue = editing          ? @"Recording…"
                               : !key           ? @"No matching commands"
                               : !editable(key) ? @"System shortcut"
                                                : @"";
    self.message.hidden = !self.message.stringValue.length;
    self.message.toolTip = self.message.stringValue;
}
- (void)tableViewSelectionDidChange:(NSNotification *)note {
    [self stopRecording];
}
- (void)stopRecording {
    ((SPInspectionPanel *)self.window).recordShortcut = nil;
    self.recording = nil;
    [self update];
}
- (void)windowDidResignKey:(NSNotification *)note {
    [self stopRecording];
}
- (void)windowWillClose:(NSNotification *)note {
    [self stopRecording];
    [super windowWillClose:note];
}
- (void)apply:(NSString *)code {
    NSString *key = self.selection;
    if (!key) return;
    NSString *issue =
        code ? changeShortcut(key, code) : @"Use ⌘ with a letter, number, punctuation, or up or down arrow.";
    if (issue) {
        self.message.hidden = NO;
        self.message.stringValue = self.message.toolTip = issue;
        return;
    }
    [self stopRecording];
    [self.table reloadDataForRowIndexes:self.table.selectedRowIndexes
                          columnIndexes:[NSIndexSet indexSetWithIndex:1]];
}
- (void)record:(id)sender {
    if (!self.record.enabled) return;
    if (self.recording) return [self stopRecording];
    self.recording = self.selection;
    [self.window makeFirstResponder:self.table];
    [self update];
    __weak SPKeyboardEditor *weak = self;
    ((SPInspectionPanel *)self.window).recordShortcut = ^(NSEvent *event) {
        SPKeyboardEditor *editor = weak;
        if (event.keyCode == 53)
            [editor stopRecording];
        else if (!event.isARepeat)
            [editor apply:shortcutForEvent(event)];
    };
}
- (void)remove:(id)sender {
    if (self.clear.enabled) [self apply:@""];
}
- (void)reset:(id)sender {
    if (self.restore.enabled) [self apply:specFor(self.selection).shortcut];
}
- (void)resetAll:(id)sender {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Restore all keyboard shortcuts?";
    alert.informativeText = @"This removes your custom shortcuts for Spiral’s browser windows.";
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:@"Restore All"].hasDestructiveAction = YES;
    [alert beginSheetModalForWindow:self.window
                  completionHandler:^(NSModalResponse response) {
                      if (response != NSAlertSecondButtonReturn) return;
                      save(@{});
                      [self filterCommands];
                  }];
}
- (NSMenu *)menu {
    if (!self.record.enabled || self.recording) return nil;
    NSMenu *menu = [NSMenu new];
    addAction(menu, @"record", @"Record Shortcut", @"keyboard", @selector(record:), self);
    if (self.clear.enabled) addAction(menu, @"clear", @"Clear Shortcut", @"delete.left", @selector(remove:), self);
    if (self.restore.enabled)
        addAction(menu, @"reset", @"Restore Default", @"arrow.uturn.backward", @selector(reset:), self);
    return menu;
}
@end

@implementation SPApplication (Shortcuts)
- (void)showShortcuts:(id)sender {
    for (NSWindowController *controller in self.utilities) {
        if ([controller isKindOfClass:SPKeyboardEditor.class]) {
            [controller.window makeKeyAndOrderFront:nil];
            return;
        }
    }
    [[SPKeyboardEditor new] present];
}
@end
