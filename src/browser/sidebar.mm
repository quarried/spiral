#import "app/shortcuts.hpp"
#import "browser/drag.hpp"
#import "browser/places.hpp"

NSColor *tagColor(NSString *tag) {
    NSDictionary *colors = @{
        @"Red" : NSColor.systemRedColor,
        @"Orange" : NSColor.systemOrangeColor,
        @"Yellow" : NSColor.systemYellowColor,
        @"Green" : NSColor.systemGreenColor,
        @"Blue" : NSColor.systemBlueColor,
        @"Purple" : NSColor.systemPurpleColor,
        @"Gray" : NSColor.systemGrayColor
    };
    return colors[tag] ?: NSColor.secondaryLabelColor;
}
NSImage *tagSymbol(NSString *tag) {
    NSImageSymbolConfiguration *colors =
        [NSImageSymbolConfiguration configurationWithPaletteColors:@[ tagColor(tag) ]];
    return [symbol(@"circle.fill") imageWithSymbolConfiguration:colors];
}

@interface SPPlaceCell : NSTableCellView
@property NSColor *tint;
@end
@implementation SPPlaceCell
- (void)setBackgroundStyle:(NSBackgroundStyle)style {
    [super setBackgroundStyle:style];
    self.imageView.contentTintColor =
        style == NSBackgroundStyleEmphasized ? NSColor.alternateSelectedControlTextColor : self.tint;
}
@end

@interface SPPlaceHeading : NSButton
@property(weak) NSTableView *table;
@end
@implementation SPPlaceHeading
- (NSMenu *)menuForEvent:(NSEvent *)event {
    return [self.table menuForEvent:event];
}
@end

@interface SPPlaces : NSTableView <SPFileCommandSource>
@property(weak) SPWorkspace *host;
- (NSMenuItem *)localCommand:(NSString *)key;
@end
@implementation SPPlaces
- (NSDictionary *)selectedPlace {
    NSInteger row = self.selectedRow;
    return row >= 0 && (NSUInteger)row < self.host.places.count ? self.host.places[row] : nil;
}
- (SPFileContext *)commandContext {
    NSDictionary *place = self.selectedPlace;
    if (!place[@"path"] || place[@"query"]) return nil;
    return [SPFileContext folder:directoryURL(place[@"path"]) pane:self.host.active];
}
- (NSMenuItem *)localCommand:(NSString *)key {
    if (!commandIn(key, {@"trash", @"rename", @"eject", @"open", @"down", @"openTab", @"openOther", @"openWindow",
                         @"copy"}))
        return nil;
    NSDictionary *place = self.selectedPlace;
    if (!place) return nil;
    NSString *action = nil, *title = nil;
    if ([key isEqual:@"trash"]) {
        title = @"Remove from Sidebar";
        if (place[@"custom"] || place[@"preference"])
            action = @"removePlace";
        else if (place[@"server"][@"address"])
            action = @"removeServer";
    } else if ([key isEqual:@"rename"] && commandIn(place[@"custom"], {@"Favorites", @"Searches"})) {
        action = @"renamePlace";
        title = @"Rename in Sidebar…";
    } else if ([key isEqual:@"eject"] && [place[@"ejectable"] boolValue] &&
               ![spiralApp().ejecting containsObject:place[@"path"]]) {
        action = key;
    } else if ([key isEqual:@"copy"]) {
        if (place[@"server"][@"address"]) {
            action = @"copyAddress";
            title = @"Copy Server Address";
        } else if (place[@"query"]) {
            action = @"copySearch";
            title = @"Copy Search";
        }
    } else if (commandIn(key, {@"open", @"down"})) {
        action = place[@"server"] ? @"connect" : place[@"shelf"] ? @"shelf" : @"open";
    } else if (place[@"path"] && commandIn(key, {@"openTab", @"openWindow", @"openOther"})) {
        action = key;
    }
    if (!action) return nil;
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title ?: specFor(key).title
                                                  action:@selector(placeAction:)
                                           keyEquivalent:@""];
    item.identifier = action;
    item.target = self;
    item.representedObject = place;
    return item;
}
- (void)keyDown:(NSEvent *)event {
    if (contextKey(event)) {
        [self presentSelectionMenu];
        return;
    }
    if (event.keyCode == 36 || event.keyCode == 76) {
        [self sendAction:self.action to:self.target];
        return;
    }
    if (event.keyCode == 49 && self.commandContext) {
        [self.commandContext invokeKey:@"quick"];
        return;
    }
    [super keyDown:event];
}
- (void)showContextMenuForSelection:(id)sender {
    [self presentSelectionMenu];
}
- (BOOL)accessibilityPerformShowMenu {
    [self presentSelectionMenu];
    return YES;
}
- (void)presentSelectionMenu {
    NSInteger row = self.selectedRow;
    showMenu([self menuForRow:row], self, row >= 0 ? [self rectOfRow:row] : self.visibleRect);
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    return [self menuForRow:[self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]]];
}
- (NSMenu *)menuForRow:(NSInteger)row {
    NSDictionary *place = row >= 0 && (NSUInteger)row < self.host.places.count ? self.host.places[row] : nil;
    NSMenu *menu = [NSMenu new];
    auto add = ^NSMenuItem *(NSMenu *target, NSString *key, NSString *title, NSString *icon) {
        NSMenuItem *item = addAction(target, key, title, icon, @selector(placeAction:), self);
        item.representedObject = place;
        return item;
    };
    if (!place[@"icon"]) {
        if (place) {
            BOOL folded = [[prefs() arrayForKey:@"CollapsedSections"] containsObject:place[@"title"]];
            add(menu, @"toggle", [NSString stringWithFormat:@"%@ %@", folded ? @"Show" : @"Hide", place[@"title"]],
                folded ? @"chevron.down" : @"chevron.up");
        }
        add(menu, @"sidebarSettings", @"Sidebar Settings…", @"sidebar.left");
        return menu;
    }
    if (place[@"server"]) {
        add(menu, @"connect", @"Connect to Server…", @"network");
        if (place[@"server"][@"address"]) {
            add(menu, @"copyAddress", @"Copy Server Address", @"link");
            [menu addItem:NSMenuItem.separatorItem];
            add(menu, @"removeServer", @"Remove from Sidebar", @"sidebar.left");
        }
        return menu;
    }
    if (place[@"shelf"]) {
        for (NSString *key in @[ @"shelf", @"copyShelf", @"moveShelf", @"clearShelf" ])
            add(menu, key, specFor(key).title, specFor(key).icon);
        return menu;
    }
    if (!place[@"path"]) return nil;
    BOOL search = place[@"query"] != nil;
    if (search) {
        for (NSString *key in @[ @"open", @"openTab", @"openWindow", @"openOther" ])
            add(menu, key, specFor(key).title, specFor(key).icon);
        add(menu, @"copySearch", @"Copy Search", @"doc.on.doc");
    } else {
        menu = [SPFileContext folder:directoryURL(place[@"path"]) pane:self.host.active].menu;
    }
    NSMenu *sidebar = [NSMenu new];
    if (commandIn(place[@"custom"], {@"Favorites", @"Searches"}))
        add(sidebar, @"renamePlace", @"Rename in Sidebar…", @"pencil");
    if (place[@"custom"] || place[@"preference"]) {
        NSMenuItem *remove = add(sidebar, @"removePlace", @"Remove from Sidebar", @"sidebar.left");
        remove.toolTip = @"Hide this shortcut. The original item stays in place.";
        [menu itemWithTitle:specFor(@"trash").title].keyEquivalent = @"";
        remove.keyEquivalent = @"\b";
    }
    if (place[@"address"]) add(sidebar, @"saveServer", @"Save Server", @"star");
    add(sidebar, @"sidebarSettings", @"Sidebar Settings…", @"gearshape");
    addSubmenu(menu, @"Sidebar", @"sidebar.left", sidebar);
    if ([place[@"ejectable"] boolValue]) {
        [menu addItem:NSMenuItem.separatorItem];
        add(menu, @"eject", @"Eject", @"eject").enabled = ![spiralApp().ejecting containsObject:place[@"path"]];
    }
    return menu;
}
- (void)renamePlace:(NSMenuItem *)sender {
    NSDictionary *place = sender.representedObject;
    NSString *key = place[@"custom"];
    [self.host prompt:@"Sidebar Name"
              initial:place[@"title"]
               accept:@"Save"
           completion:^(NSString *name) {
               name = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
               NSMutableArray *values = [[prefs() arrayForKey:key] mutableCopy];
               NSUInteger index = [values indexOfObject:place[@"value"]];
               if (!values || index == NSNotFound) return;
               if ([key isEqual:@"Favorites"]) {
                   NSMutableDictionary *titles =
                       [[prefs() dictionaryForKey:@"FavoriteNames"] mutableCopy] ?: [NSMutableDictionary new];
                   titles[place[@"path"]] = name.length ? name : nil;
                   [prefs() setObject:titles forKey:@"FavoriteNames"];
               } else if (name.length) {
                   NSMutableDictionary *search = [values[index] mutableCopy];
                   search[@"title"] = name;
                   values[index] = search;
                   [prefs() setObject:values forKey:key];
               }
               [spiralApp() reloadSidebars];
           }];
}
- (void)placeAction:(NSMenuItem *)sender {
    NSDictionary *place = sender.representedObject;
    NSString *key = sender.identifier;
    if ([key isEqual:@"toggle"]) {
        [self.host toggleSectionNamed:place[@"title"]];
    } else if ([key isEqual:@"sidebarSettings"]) {
        [spiralApp() settingsSection:@"Sidebar"];
    } else if ([key isEqual:@"connect"]) {
        [self.host connectServer:place[@"server"]];
    } else if ([key isEqual:@"copyAddress"] || [key isEqual:@"copySearch"]) {
        NSPasteboard *pb = spiralApp().fileBoard;
        [pb clearContents];
        [pb setString:place[@"query"] ?: place[@"server"][@"address"] forType:NSPasteboardTypeString];
    } else if (commandIn(key, {@"saveServer", @"removeServer"})) {
        NSDictionary *server = place[@"server"] ?: place;
        saveServer(@"Servers", serverAddress(server[@"address"]), [server[@"readOnly"] boolValue],
                   [server[@"guest"] boolValue], [key isEqual:@"removeServer"]);
        [spiralApp() reloadSidebars];
    } else if ([key isEqual:@"renamePlace"]) {
        [self renamePlace:sender];
    } else if ([key isEqual:@"removePlace"]) {
        if (place[@"preference"]) {
            setPreference(place[@"preference"], @NO);
            return;
        }
        NSString *collection = place[@"custom"];
        NSMutableArray *values = [[prefs() arrayForKey:collection] mutableCopy];
        [values removeObject:place[@"value"]];
        if ([collection isEqual:@"Favorites"]) {
            NSMutableDictionary *names = [[prefs() dictionaryForKey:@"FavoriteNames"] mutableCopy];
            [names removeObjectForKey:place[@"path"]];
            [prefs() setObject:names forKey:@"FavoriteNames"];
        }
        [prefs() setObject:values forKey:collection];
        [spiralApp() reloadSidebars];
    } else if ([key isEqual:@"eject"]) {
        [spiralApp() ejectVolume:place host:self.host];
    } else if (place[@"shelf"]) {
        [self.host run:key];
    } else {
        [self.host openPlace:place action:key];
    }
}
@end

@implementation SPWorkspace (Sidebar)
- (NSMenuItem *)sidebarCommand:(NSString *)key {
    if (self.window != commandWindow() || self.window.firstResponder != self.sidebar || self.window.attachedSheet)
        return nil;
    return [(SPPlaces *)self.sidebar localCommand:key];
}
- (void)makeSidebar {
    NSViewController *controller = [NSViewController new];
    controller.view = [NSView new];
    SPPlaces *table = [SPPlaces new];
    self.sidebar = table;
    table.host = self;
    table.style = NSTableViewStyleInset;
    table.draggingDestinationFeedbackStyle = NSTableViewDraggingDestinationFeedbackStyleSourceList;
    table.floatsGroupRows = NO;
    table.rowHeight = 26;
    table.headerView = nil;
    table.backgroundColor = NSColor.clearColor;
    table.target = self;
    table.action = @selector(choosePlace:);
    [table setAccessibilityLabel:@"Sidebar"];
    [table addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"place"]];
    table.delegate = self;
    table.dataSource = self;
    configureFileDrag(table);
    [table registerForDraggedTypes:[fileDropTypes() arrayByAddingObject:SPPlaceType]];
    NSScrollView *scroll = scroller(table);
    self.operation = label(@"", 11);
    self.meter = [NSProgressIndicator new];
    self.meter.controlSize = NSControlSizeSmall;
    self.meter.indeterminate = NO;
    NSButton *cancel = iconButton(@"xmark.circle", commandHint(@"stop"), self, @selector(invoke:));
    self.stopTransfer = cancel;
    cancel.identifier = @"stop";
    self.pauseTransfer = iconButton(@"pause.circle", @"Pause transfer", self, @selector(invoke:));
    self.pauseTransfer.identifier = @"pause";
    NSButton *details = iconButton(@"arrow.down.circle", commandHint(@"transfers"), self, @selector(invoke:));
    self.detailsTransfer = details;
    details.identifier = @"transfers";
    [self.operation setContentHuggingPriority:170 forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.transfer =
        stack(@[ stack(@[ details, self.operation, self.pauseTransfer, cancel ], NO, 4), self.meter ], YES, 5, 12);
    self.transfer.edgeInsets = NSEdgeInsetsMake(6, 12, 12, 12);
    self.transfer.hidden = YES;
    pin(stack(@[ scroll, self.transfer ], YES, 0), controller.view, YES);
    self.side = [NSSplitViewItem sidebarWithViewController:controller];
    self.side.minimumThickness = 154;
    self.side.maximumThickness = 334;
    self.side.preferredThicknessFraction = .19;
}
- (void)volumesChanged:(NSNotification *)note {
    if (self == spiralApp().windows.firstObject) [spiralApp() refreshVolumes];
    NSURL *volume = note.userInfo[NSWorkspaceVolumeURLKey];
    NSURL *old = note.userInfo[NSWorkspaceVolumeOldURLKey];
    if (!volume) return;
    for (SPPane *pane in self.right ? @[ self.left, self.right ] : @[ self.left ]) {
        NSString *path = pane.url.path;
        if (!volumeContaining(@[ @{@"path" : (old ?: volume).path} ], path)) continue;
        if ([note.name isEqual:NSWorkspaceDidUnmountNotification]) {
            self.linked = nil;
            [pane go:homeURL()];
        } else if (old) {
            self.linked = nil;
            [pane
                go:directoryURL([volume.path stringByAppendingString:[path substringFromIndex:old.path.length]])];
        } else
            [pane reload];
    }
}
- (void)toggleSection:(NSButton *)sender {
    [self toggleSectionNamed:sender.identifier];
}
- (void)toggleSectionNamed:(NSString *)title {
    NSMutableSet *hidden = [NSMutableSet setWithArray:[prefs() arrayForKey:@"CollapsedSections"] ?: @[]];
    if ([hidden containsObject:title])
        [hidden removeObject:title];
    else
        [hidden addObject:title];
    [prefs() setObject:hidden.allObjects forKey:@"CollapsedSections"];
    [spiralApp() reloadSidebars];
}
- (void)addFavorites:(NSArray<NSString *> *)paths at:(NSUInteger)index {
    NSMutableOrderedSet *values =
        [NSMutableOrderedSet orderedSetWithArray:[prefs() arrayForKey:@"Favorites"] ?: @[]];
    index = MIN(index, values.count);
    for (NSString *path in paths)
        if (![values containsObject:path]) [values insertObject:path atIndex:index++];
    [prefs() setObject:values.array forKey:@"Favorites"];
    [spiralApp() reloadSidebars];
}
- (void)reloadPlaces {
    NSMutableArray *places = [NSMutableArray new];
    void (^group)(NSString *) = ^(NSString *title) {
        [places addObject:@{@"title" : title}];
    };
    void (^place)(NSString *, NSString *, NSString *) = ^(NSString *title, NSString *icon, NSString *path) {
        [places addObject:@{@"title" : title, @"icon" : icon, @"path" : path.stringByExpandingTildeInPath}];
    };
    group(@"Favorites");
    for (auto &location : sidebarLocations())
        if (showsLocation(location)) [places addObject:location.entry()];
    NSDictionary *names = [prefs() dictionaryForKey:@"FavoriteNames"];
    for (NSString *path in [prefs() arrayForKey:@"Favorites"])
        [places addObject:@{
            @"title" : names[path] ?: titleFor(directoryURL(path)),
            @"path" : path,
            @"icon" : @"folder",
            @"custom" : @"Favorites",
            @"value" : path
        }];
    group(@"Smart Folders");
    [places addObject:@{
        @"title" : @"Last 7 Days",
        @"icon" : @"calendar",
        @"path" : NSHomeDirectory(),
        @"query" : @"modified:7 kind:file"
    }];
    for (NSDictionary *saved in [prefs() arrayForKey:@"Searches"])
        [places addObject:@{
            @"title" : saved[@"title"],
            @"path" : saved[@"path"],
            @"query" : saved[@"query"],
            @"recursive" : saved[@"recursive"] ?: @YES,
            @"icon" : @"folder.badge.gearshape",
            @"custom" : @"Searches",
            @"value" : saved
        }];
    if (spiralApp().shelf.count)
        [places addObject:@{
            @"title" : [NSString stringWithFormat:@"Shelf (%@)", number(spiralApp().shelf.count)],
            @"icon" : @"tray.full",
            @"shelf" : @YES
        }];
    group(@"Locations");
    place(@"Macintosh HD", @"internaldrive", @"/");
    SPApplication *app = spiralApp();
    if (!app.volumeGeneration) [app refreshVolumes];
    [places addObjectsFromArray:app.volumes ?: @[]];
    [places addObject:@{@"title" : @"Network", @"icon" : @"network", @"server" : @{}}];
    for (NSDictionary *server in savedServers(@"Servers")) {
        NSURL *url = serverAddress(server[@"address"]);
        NSString *name = url.lastPathComponent.length && ![url.lastPathComponent isEqual:@"/"]
                             ? url.lastPathComponent
                             : url.host;
        [places addObject:@{@"title" : name, @"icon" : @"server.rack", @"server" : server}];
    }
    place(@"Trash", @"trash", @"~/.Trash");
    if ([prefs() boolForKey:@"ShowTags"]) {
        group(@"Tags");
        for (NSString *tag in [prefs() arrayForKey:@"Tags"])
            [places addObject:@{
                @"title" : tag,
                @"icon" : @"circle.fill",
                @"path" : NSHomeDirectory(),
                @"query" : [NSString stringWithFormat:@"tag:\"%@\"", tag],
                @"custom" : @"Tags",
                @"value" : tag
            }];
    }
    NSArray *collapsed = [prefs() arrayForKey:@"CollapsedSections"];
    self.places = [NSMutableArray arrayWithCapacity:places.count];
    BOOL hidden = NO;
    for (NSDictionary *entry in places) {
        if (!entry[@"icon"]) hidden = [collapsed containsObject:entry[@"title"]];
        if (!hidden || !entry[@"icon"]) [self.places addObject:entry];
    }
    [self.sidebar reloadData];
    [self highlightPlace];
}
- (void)highlightPlace {
    NSInteger match = -1;
    NSInteger i = 0;
    NSString *path = self.active.url.path;
    for (NSDictionary *place in self.places) {
        if ([place[@"path"] isEqual:path] && [(place[@"query"] ?: @"") isEqual:self.active.query]) {
            match = i;
            break;
        }
        i++;
    }
    if (match == self.sidebar.selectedRow) return;
    if (match < 0)
        [self.sidebar deselectAll:nil];
    else if (match != self.sidebar.selectedRow)
        [self.sidebar selectRowIndexes:[NSIndexSet indexSetWithIndex:match] byExtendingSelection:NO];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return self.places.count;
}
- (BOOL)tableView:(NSTableView *)table isGroupRow:(NSInteger)row {
    return !self.places[row][@"icon"];
}
- (BOOL)tableView:(NSTableView *)table shouldSelectRow:(NSInteger)row {
    return !!self.places[row][@"icon"];
}
- (CGFloat)tableView:(NSTableView *)table heightOfRow:(NSInteger)row {
    return self.places[row][@"icon"] ? table.rowHeight : 20;
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)col row:(NSInteger)row {
    NSDictionary *place = self.places[row];
    if (!place[@"icon"]) {
        NSString *title = place[@"title"];
        BOOL collapsed = [[prefs() arrayForKey:@"CollapsedSections"] containsObject:title];
        SPPlaceHeading *heading = [SPPlaceHeading buttonWithTitle:title
                                                           target:self
                                                           action:@selector(toggleSection:)];
        heading.table = table;
        heading.identifier = title;
        heading.image = [symbol(collapsed ? @"chevron.right" : @"chevron.down")
            imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:9
                                                                                         weight:NSFontWeightBold]];
        heading.imagePosition = NSImageLeading;
        heading.alignment = NSTextAlignmentLeft;
        heading.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
        heading.contentTintColor = NSColor.secondaryLabelColor;
        heading.bordered = NO;
        heading.toolTip = [NSString stringWithFormat:@"%@ %@", collapsed ? @"Show" : @"Hide", title];
        [heading setAccessibilityLabel:heading.toolTip];
        return heading;
    }
    SPPlaceCell *cell = [SPPlaceCell new];
    NSImageView *image = iconView(symbol(place[@"icon"]) ?: symbol(@"folder"));
    image.contentTintColor = NSColor.controlAccentColor;
    if ([place[@"custom"] isEqual:@"Tags"]) {
        image.contentTintColor = tagColor(place[@"title"]);
    }
    [image.widthAnchor constraintEqualToConstant:18].active = YES;
    NSTextField *text = label(place[@"title"], 13);
    [text setContentHuggingPriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSMutableArray *parts = [NSMutableArray arrayWithObjects:image, text, nil];
    if ([place[@"readOnly"] boolValue]) {
        NSImageView *lock = iconView(symbol(@"lock.fill"));
        lock.contentTintColor = NSColor.secondaryLabelColor;
        lock.toolTip = @"Read only";
        [parts addObject:lock];
    }
    if ([place[@"ejectable"] boolValue]) {
        NSButton *button = iconButton(@"eject", [@"Eject " stringByAppendingString:place[@"title"]], self,
                                      @selector(ejectPlace:));
        button.identifier = place[@"path"];
        button.enabled = ![spiralApp().ejecting containsObject:place[@"path"]];
        [parts addObject:button];
    }
    pin(stack(parts, NO, 7), cell);
    cell.tint = image.contentTintColor;
    cell.imageView = image;
    cell.textField = text;
    cell.toolTip = place[@"server"] ? place[@"server"][@"address"] ?: commandHint(@"connect") :
        place[@"address"] ?: place[@"query"] ?: place[@"path"] ?: @"Review collected files";
    return cell;
}
- (void)ejectPlace:(NSButton *)sender {
    [spiralApp() ejectVolume:volumeContaining(spiralApp().volumes, sender.identifier) host:self];
}
- (void)choosePlace:(id)sender {
    NSInteger row = self.sidebar.selectedRow;
    if (row < 0 || (NSUInteger)row >= self.places.count) return;
    NSDictionary *place = self.places[row];
    if (place[@"server"]) {
        [self highlightPlace];
        [self connectServer:place[@"server"]];
        return;
    }
    if (place[@"shelf"]) {
        [self highlightPlace];
        [self run:@"shelf"];
        return;
    }
    if (!place[@"path"]) return;
    BOOL newTab = NSApp.currentEvent.modifierFlags & NSEventModifierFlagCommand;
    if (newTab) [self highlightPlace];
    [self openPlace:place action:newTab ? @"openTab" : @"open"];
}
- (void)openPlace:(NSDictionary *)place action:(NSString *)action {
    NSURL *url = directoryURL(place[@"path"]);
    SPPane *target = self.active;
    if ([action isEqual:@"openTab"] || [action isEqual:@"openWindow"])
        target = [spiralApp() open:url tab:[action isEqual:@"openTab"] state:nil].active;
    else if ([action isEqual:@"openOther"]) {
        if (!self.right) [self toggleSplit];
        target = self.other;
    }
    if (place[@"query"] || ![target.url.path isEqual:url.path] || target.query.length)
        [target visit:url
                query:place[@"query"] ?: @""
            recursive:place[@"query"] ? [place[@"recursive"] ?: @YES boolValue] : target.recursive
               select:nil];
    [target focus];
}
@end
