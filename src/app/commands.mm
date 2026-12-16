#import "app/shortcuts.hpp"
#import "app/defaults.hpp"
#import "browser/utility.hpp"
#import "files/archives.hpp"

@implementation SPCommand
- (instancetype)initWithTitle:(NSString *)title
                         icon:(NSString *)icon
                     shortcut:(NSString *)shortcut
                         hint:(NSString *)hint {
    if (!(self = [super init])) return nil;
    _title = [title copy];
    _icon = [icon copy];
    _shortcut = [shortcut copy];
    _hint = [hint copy] ?: _title;
    return self;
}
@end

static SPCommand *define(NSString *title, NSString *icon, NSString *shortcut = @"", NSString *hint = nil) {
    return [[SPCommand alloc] initWithTitle:title icon:icon shortcut:shortcut hint:hint];
}

static NSDictionary<NSString *, SPCommand *> *commands() {
    static NSDictionary *specs = @{
        @"about" : define(@"About Spiral", @"info.circle"),
        @"settings" : define(@"Settings…", @"gearshape", @","),
        @"shortcuts" : define(@"Keyboard Shortcuts…", @"keyboard"),
        @"palette" : define(@"Command Palette…", @"command", @"$p"),
        @"window" : define(@"New Window", @"macwindow", @"n"),
        @"tab" : define(@"New Tab", @"plus", @"t"),
        @"duplicateTab" : define(@"Duplicate Tab", @"plus.square.on.square"),
        @"renameTab" : define(@"Rename Tab…", @"pencil"),
        @"pinTab" : define(@"Pin Tab", @"pin", @"", @"Ask before closing this tab"),
        @"remember" : define(@"Save View for This Folder", @"bookmark"),
        @"forget" : define(@"Forget Saved View", @"bookmark.slash"),
        @"copyTo" : define(@"Copy To…", @"doc.on.doc"),
        @"moveTo" : define(@"Move To…", @"folder"),
        @"reopen" : define(@"Reopen Closed Tab", @"arrow.uturn.left", @"$t"),
        @"saveWorkspace" : define(@"Save Workspace…", @"square.and.arrow.down"),
        @"loadWorkspace" : define(@"Open Workspace…", @"square.and.arrow.up"),
        @"folder" : define(@"New Folder…", @"folder.badge.plus", @"$n"),
        @"group" : define(@"New Folder with Selection…", @"folder.badge.plus", @"^n"),
        @"file" : define(@"New Text File…", @"doc.badge.plus", @"~n"),
        @"open" : define(@"Open", @"arrow.up.forward.app", @"o"),
        @"openTab" : define(@"Open in New Tab", @"plus.square", @"~t"),
        @"openWindow" : define(@"Open in New Window", @"macwindow.badge.plus"),
        @"finder" : define(@"Show in Finder", @"finder"),
        @"openOther" : define(@"Open in Other Pane", @"rectangle.split.2x1", @"~o"),
        @"openWith" : define(@"Open With…", @"app.dashed"),
        @"openSystem" : define(@"Open with macOS Default", @"macwindow"),
        @"editor" :
            define(@"Open in Editor", @"square.and.pencil", @"", @"Open the selection in your preferred editor"),
        @"manager" : define(@"Open Folder Externally", @"folder.badge.arrow.forward", @"",
                            @"Open this folder in your preferred file manager"),
        @"contents" : define(@"Show Package Contents", @"shippingbox"),
        @"original" : define(@"Show Original", @"arrowshape.turn.up.right", @"~r"),
        @"container" : define(@"Show Containing Folder", @"folder", @"$r"),
        @"quick" : define(@"Quick Look", @"eye"),
        @"info" : define(@"Get Info", @"info.circle", @"i"),
        @"rename" : define(@"Rename…", @"pencil"),
        @"duplicate" : define(@"Duplicate", @"plus.square.on.square", @"d"),
        @"alias" : define(@"Make Alias", @"arrowshape.turn.up.right", @"~a"),
        @"link" : define(@"Make Symbolic Link", @"link"),
        @"zip" : define(@"Compress…", @"archivebox"),
        @"convert" : define(@"Convert Image…", @"photo.on.rectangle", @"",
                            @"Save copies as PNG, JPEG, HEIC or TIFF with optional resizing"),
        @"createPDF" :
            define(@"Create PDF…", @"doc.richtext", @"", @"Arrange images and PDF pages in a new document"),
        @"download" :
            define(@"Download Now", @"icloud.and.arrow.down", @"", @"Request a local copy from iCloud Drive"),
        @"evict" : define(@"Remove Download…", @"icloud", @"",
                          @"Keep this file in iCloud Drive and free its local storage"),
        @"extract" : define(@"Extract Here", @"archivebox"),
        @"extractTo" : define(@"Extract To…", @"folder.badge.plus"),
        @"archiveView" : define(@"Browse Archive…", @"archivebox"),
        @"share" : define(@"Share…", @"square.and.arrow.up"),
        @"tags" : define(@"Tags…", @"tag", @"^t"),
        @"trash" : define(@"Move to Trash…", @"trash", @"\b"),
        @"putBack" : define(@"Put Back…", @"arrow.uturn.backward", @"",
                            @"Restore items from Trash to their original locations without replacing anything"),
        @"undo" : define(@"Undo", @"arrow.uturn.backward", @"z"),
        @"redo" : define(@"Redo", @"arrow.uturn.forward", @"$z"),
        @"copy" : define(@"Copy", @"doc.on.doc", @"c"),
        @"cut" : define(@"Cut", @"scissors", @"x"),
        @"paste" : define(@"Paste", @"doc.on.clipboard", @"v"),
        @"pasteMove" : define(@"Move Items Here", @"arrow.right.doc.on.clipboard", @"~v"),
        @"path" : define(@"Copy Path", @"doc.on.doc", @"~c"),
        @"names" : define(@"Copy Names", @"textformat", @"$c"),
        @"all" : define(@"Select All", @"checkmark.circle", @"a"),
        @"invert" : define(@"Invert Selection", @"circle.lefthalf.filled", @"$a"),
        @"spotlight" : define(@"Search This Mac…", @"magnifyingglass", @"$f"),
        @"find" : define(@"Find…", @"magnifyingglass", @"f"),
        @"saveSearch" : define(@"Save Search…", @"folder.badge.gearshape", @"s"),
        @"recursive" : define(@"Include Subfolders", @"folder", @"~f"),
        @"favorite" : define(@"Add to Sidebar", @"star", @"^s"),
        @"byExtension" : define(@"Organize by Extension…", @"folder.badge.gearshape"),
        @"byDate" : define(@"Organize by Month…", @"calendar"),
        @"pattern" : define(@"Select by Pattern…", @"checkmark.rectangle", @"~p"),
        @"shell" : define(@"Copy Shell Paths", @"terminal", @"~$c"),
        @"collect" : define(@"Add to Shelf", @"tray.and.arrow.down", @"$k"),
        @"shelf" : define(@"Show Shelf…", @"tray.full", @"~k"),
        @"removeShelf" : define(@"Remove from Shelf", @"minus.circle"),
        @"clearShelf" : define(@"Clear Shelf", @"tray"),
        @"copyShelf" : define(@"Copy Shelf Here", @"tray.and.arrow.down"),
        @"moveShelf" : define(@"Move Shelf Here…", @"tray.and.arrow.down"),
        @"view0" : define(@"as Icons", @"square.grid.2x2", @"1"),
        @"view1" : define(@"as List", @"list.bullet", @"2"),
        @"view2" : define(@"as Columns", @"rectangle.split.3x1", @"3"),
        @"view3" : define(@"as Gallery", @"rectangle.on.rectangle", @"4"),
        @"sidebar" : define(@"Toggle Sidebar", @"sidebar.left", @"~s"),
        @"inspector" : define(@"Toggle Preview", @"sidebar.right", @"$i"),
        @"views" : define(@"View As", @"square.grid.2x2"),
        @"more" : define(@"Actions", @"ellipsis.circle"),
        @"hidden" : define(@"Show Hidden Files", @"eye", @"$.", @"Show hidden files"),
        @"split" : define(@"Dual Pane", @"rectangle.split.2x1", @"\\", @"Show or hide the second pane"),
        @"swap" : define(@"Switch Pane", @"arrow.left.arrow.right", @"~\\"),
        @"linked" : define(@"Link Pane Navigation", @"link", @"",
                           @"Follow matching subfolders from the current pair of locations"),
        @"mirror" : define(@"Match Other Pane to This Folder", @"rectangle.split.2x1"),
        @"copyAcross" : define(@"Copy to Other Pane", @"doc.on.doc", @"^c"),
        @"moveAcross" : define(@"Move to Other Pane…", @"arrow.right", @"^v"),
        @"compare" : define(@"Compare Folders", @"rectangle.split.2x1", @"~="),
        @"compareTree" : define(@"Compare & Update Folders…", @"arrow.left.arrow.right", @"",
                                @"Review subfolders, compare contents and copy changes in one direction"),
        @"sort" : define(@"Sort By", @"arrow.up.arrow.down"),
        @"first" : define(@"Keep Folders on Top", @"folder"),
        @"reverse" : define(@"Descending", @"arrow.down"),
        @"back" : define(@"Back", @"chevron.left", @"[", @"Back · Option-click for history"),
        @"forward" : define(@"Forward", @"chevron.right", @"]", @"Forward · Option-click for history"),
        @"history" :
            define(@"History…", @"clock.arrow.circlepath", @"", @"Jump to a folder or search from this pane"),
        @"up" : define(@"Enclosing Folder", @"arrow.up", @"↑", @"Go up one folder"),
        @"down" : define(@"Open Selection", @"arrow.down", @"↓"),
        @"location" : define(@"Edit Location…", @"location", @"l"),
        @"go" : define(@"Go to Folder…", @"folder", @"$g"),
        @"home" : define(@"Home", @"house", @"$h"),
        @"desktop" : define(@"Desktop", @"menubar.dock.rectangle", @"$d"),
        @"docs" : define(@"Documents", @"doc", @"$o"),
        @"downloads" : define(@"Downloads", @"arrow.down.circle", @"~l"),
        @"applications" : define(@"Applications", @"square.grid.2x2", @"$y"),
        @"library" : define(@"Library", @"books.vertical"),
        @"root" : define(@"Computer", @"desktopcomputer", @"$m"),
        @"bin" : define(@"Trash", @"trash"),
        @"serverPath" : define(@"Copy Server Address", @"link"),
        @"eject" : define(@"Eject", @"eject", @"e"),
        @"connect" : define(@"Connect to Server…", @"network", @"k"),
        @"terminal" :
            define(@"Open in Terminal", @"terminal", @"~`", @"Open the folder in your preferred terminal"),
        @"refresh" : define(@"Refresh", @"arrow.clockwise", @"r"),
        @"duplicates" : define(@"Find Duplicates…", @"doc.on.doc", @"",
                               @"Review matching files in the selected or current folder."),
        @"checksum" : define(@"Copy SHA-256", @"number", @"", @"Copy a checksum for each selected file."),
        @"scan" : define(@"Analyze Disk Usage", @"chart.pie", @"$u"),
        @"transfers" : define(@"Transfers", @"arrow.down.circle", @"^l"),
        @"pause" : define(@"Pause Transfer", @"pause.circle"),
        @"stop" : define(@"Cancel Transfer", @"stop.circle", @"."),
        @"preferencesDisk" : define(@"Disk Analyzer Settings…", @"gearshape"),
        @"actualSize" : define(@"Default Size", @"1.magnifyingglass", @"0"),
        @"larger" : define(@"Zoom In", @"plus.magnifyingglass", @"="),
        @"smaller" : define(@"Zoom Out", @"minus.magnifyingglass", @"-")
    };
    return specs;
}
SPCommand *specFor(NSString *key) {
    if ([key hasPrefix:@"sort-"] || [key hasPrefix:@"column-"]) {
        NSString *field = [key componentsSeparatedByString:@"-"].lastObject;
        NSUInteger index = [sortKeys() indexOfObject:field];
        return define(index != NSNotFound       ? sortNames()[index]
                      : [field isEqual:@"tags"] ? @"Tags"
                                                : @"Where",
                      @"");
    }
    SPCommand *base = commands()[key];
    if (commandIn(key, {@"terminal", @"editor", @"manager"})) {
        NSDictionary *choice = apps::current()[key];
        NSString *name = choice[@"name"];
        if (name) {
            NSString *prefix = [key isEqual:@"editor"]    ? @"Edit in "
                               : [key isEqual:@"manager"] ? @"Open Folder in "
                                                          : @"Open in ";
            return define([prefix stringByAppendingString:name], base.icon, base.shortcut);
        }
        if ([choice[@"mode"] isEqual:@"ask"])
            return define([base.title stringByAppendingString:@"…"], base.icon, base.shortcut, base.hint);
    }
    return base;
}
BOOL editingText(void) {
    return [NSApp.keyWindow.firstResponder isKindOfClass:NSTextView.class];
}
BOOL enabledCommand(NSString *key, SPWorkspace *host) {
    SPApplication *app = spiralApp();
    SPPane *p = host.active;
    if (commandIn(key, {@"settings", @"about", @"shortcuts", @"window", @"tab", @"preferencesDisk"})) return YES;
    if ([key isEqual:@"palette"]) return !host.window.attachedSheet && !app.preferences.isKeyWindow;
    if ([key isEqual:@"reopen"]) return app.closed.count > 0;
    if ([key isEqual:@"loadWorkspace"]) return [prefs() dictionaryForKey:@"Workspaces"].count;
    if ([key isEqual:@"transfers"]) return YES;
    if (commandIn(key, {@"pause", @"stop"}))
        return app.transfers.current && !app.transfers.current.progress.cancelled;
    if (editingText() && commandIn(key, {@"copy", @"cut", @"paste", @"all", @"undo", @"redo"})) return YES;
    if (commandWindow() == host.window && host.sidebar && host.window.firstResponder == host.sidebar) {
        if ([host sidebarCommand:key]) return YES;
        if (commandIn(key, {@"trash", @"rename", @"eject"})) return NO;
    }
    if ([NSApp.keyWindow.firstResponder isKindOfClass:SPUtilityList.class] && [key isEqual:@"copy"]) {
        SPUtilityList *list = (SPUtilityList *)NSApp.keyWindow.firstResponder;
        return list.copyRows && list.numberOfSelectedRows;
    }
    if (!editingText()) {
        SPFileContext *focused = focusedContext(key);
        if (focused) {
            if (focused.inspectionWindow && !commandIn(key, {@"open", @"openWindow", @"down", @"quick", @"finder",
                                                             @"copy", @"path", @"names", @"shell"}))
                return NO;
            if (focused.previewWindow && [key isEqual:@"collect"]) return NO;
            return focused.items.count && enabledForFiles(key, focused.pane, focused.items, focused.directory);
        }
        if ([NSApp.keyWindow isKindOfClass:SPInspectionPanel.class] &&
            !commandIn(key, {@"undo", @"redo", @"shelf", @"all"}))
            return NO;
        if (commandWindow().firstResponder && commandWindow().firstResponder == host.sidebar && isItemCommand(key))
            return NO;
    } else if ([NSApp.keyWindow isKindOfClass:SPInspectionPanel.class])
        return NO;
    if (!host) return NO;
    if (host.window.attachedSheet || app.preferences.isKeyWindow) return NO;
    if (editingText() && commandIn(key, {@"trash", @"putBack", @"rename", @"group", @"duplicate", @"moveAcross",
                                         @"moveTo", @"moveShelf", @"byExtension", @"byDate"}))
        return NO;
    return enabledForFiles(key, p, p.chosen, p.url);
}

BOOL enabledForFiles(NSString *key, SPPane *p, NSArray<SPNode *> *items, NSURL *directory,
                     const SPSelectionTraits *traits) {
    auto selection = [&] {
        return traits ? *traits : p && p.chosen == items ? p.selectionTraits : SPSelectionTraits(items);
    };
    SPApplication *app = spiralApp();
    SPWorkspace *host = p.host;
    SPNode *one = items.firstObject;
    if ([key isEqual:@"forget"]) return [prefs() dictionaryForKey:@"FolderViews"][p.url.path] != nil;
    if (app.transfers.current && commandIn(key, {@"undo", @"redo"})) return NO;
    if ([key isEqual:@"undo"]) return app.transfers.undo != nil;
    if ([key isEqual:@"redo"]) return app.transfers.redo != nil;
    if ([key isEqual:@"putBack"]) return [app.transfers restoresFor:items requireAll:YES].count > 0;
    if ([key isEqual:@"trash"] && (host.trashCheck || isTrashLocation(one.url))) return NO;
    if ([key isEqual:@"history"]) return p.past.count || p.future.count;
    if ([key isEqual:@"back"]) return p.past.count;
    if ([key isEqual:@"forward"]) return p.future.count;
    if ([key isEqual:@"eject"]) {
        NSDictionary *volume = volumeContaining(app.volumes, directory.path);
        return [volume[@"ejectable"] boolValue] && ![app.ejecting containsObject:volume[@"path"]];
    }
    if ([key isEqual:@"serverPath"]) {
        if (!app.volumes.count || (items.count && !selection().remote)) return NO;
        for (SPNode *node in items)
            if (!volumeContaining(app.volumes, node.url.path)[@"address"]) return NO;
        return items.count || volumeContaining(app.volumes, directory.path)[@"address"] != nil;
    }
    if ([key isEqual:@"up"]) return ![p.url.path isEqual:@"/"];
    if ([key isEqual:@"recursive"]) return !p.indexed;
    if ([key isEqual:@"saveSearch"]) return p.query.length;
    if (commandIn(key, {@"copyShelf", @"moveShelf", @"clearShelf"})) return app.shelf.count;
    if (commandIn(key, {@"swap", @"compare", @"linked", @"mirror", @"copyAcross", @"moveAcross"}) && !host.right)
        return NO;
    if (commandIn(key, {@"copyAcross", @"moveAcross", @"compare"}) && [directory.path isEqual:host.other.url.path])
        return NO;
    if ([key isEqual:@"contents"]) return items.count == 1 && one.package;
    if ([key isEqual:@"editor"])
        return items.count && items.count <= 24 && (selection().files || (items.count == 1 && one.folder));
    if ([key isEqual:@"openSystem"]) return items.count && items.count <= 24 && selection().files;
    if ([key isEqual:@"manager"]) return items.count <= 1 && directory;
    if ([key isEqual:@"compareTree"]) return !items.count || (items.count <= 2 && selection().folders);
    if ([key isEqual:@"original"]) return items.count == 1 && one.alias;
    if ([key isEqual:@"container"]) return items.count == 1 && ![one.url.path isEqual:@"/"];
    if ([key isEqual:@"checksum"]) return items.count && selection().checksum;
    if ([key isEqual:@"tags"] || [key isEqual:@"toggleTag"]) return items.count && selection().taggable;
    if ([key isEqual:@"convert"]) return items.count && selection().images;
    if ([key isEqual:@"createPDF"]) return items.count && selection().printable;
    if ([key isEqual:@"download"] || [key isEqual:@"evict"]) {
        if (items.count != 1 || !one.ubiquitous || one.alias || one.mount || one.remote) return NO;
        return [key isEqual:@"download"] ? one.unavailable
                                         : !one.unavailable && !one.readOnly && !one.folder && !one.package;
    }
    if ([key isEqual:@"archiveView"]) return items.count == 1 && supportedArchive(one);
    if (commandIn(key, {@"extract", @"extractTo"})) {
        if (!items.count) return NO;
        for (SPNode *item in items)
            if (!supportedArchive(item) || ([key isEqual:@"extract"] && item.readOnly)) return NO;
        return YES;
    }
    if (commandIn(key,
                  {@"rename", @"cut", @"trash", @"moveTo", @"moveAcross", @"group", @"byExtension", @"byDate"})) {
        if (!items.count || !selection().movable) return NO;
    }
    if (commandIn(key, {@"byExtension", @"byDate"})) return !p.query.length && selection().files;
    if (commandIn(key, {@"openTab", @"openWindow", @"openOther", @"favorite"})) {
        if (!items.count) return [key isEqual:@"favorite"];
        if ([key isEqual:@"openOther"] && items.count > 1) return NO;
        return selection().folders;
    }
    if (commandIn(key, {@"open",      @"down",  @"copyTo", @"moveTo",  @"openWith",   @"quick",      @"rename",
                        @"duplicate", @"alias", @"link",   @"zip",     @"tags",       @"trash",      @"share",
                        @"cut",       @"copy",  @"group",  @"collect", @"copyAcross", @"moveAcross", @"names"}))
        return items.count > 0;
    if (commandIn(key, {@"paste", @"pasteMove"}))
        return [app.fileBoard canReadObjectForClasses:@[ NSURL.class ]
                                              options:@{
                                                  NSPasteboardURLReadingFileURLsOnlyKey : @YES
                                              }];
    return YES;
}

NSMenuItem *addCommand(NSMenu *menu, NSString *key, SEL action, id target) {
    SPCommand *spec = specFor(key);
    if (!spec) return nil;
    NSMenuItem *item = command(menu, spec.title, action, @"", target);
    item.identifier = key;
    applyShortcut(item, shortcutCode(key));
    return item;
}

void updateCommandState(NSMenuItem *item, SPPane *p) {
    NSString *key = item.identifier;
    if (commandIn(key, {@"terminal", @"editor", @"manager"})) item.title = specFor(key).title;
    if ([key hasPrefix:@"view"]) item.state = [[key substringFromIndex:4] integerValue] == p.mode;
    if ([key hasPrefix:@"sort-"]) item.state = [[key substringFromIndex:5] isEqual:p.sortKey];
    if ([key hasPrefix:@"column-"])
        item.state = ![p.list tableColumnWithIdentifier:[key substringFromIndex:7]].hidden;
    if ([key isEqual:@"pause"])
        item.title = spiralApp().transfers.current.progress.paused ? @"Resume Transfer" : @"Pause Transfer";
    if ([key isEqual:@"hidden"]) item.state = p.hidden;
    if ([key isEqual:@"recursive"]) item.state = p.recursive;
    if ([key isEqual:@"first"]) item.state = [prefs() boolForKey:@"FoldersFirst"];
    if ([key isEqual:@"reverse"]) item.state = !p.ascending;
    if ([key isEqual:@"pinTab"]) item.title = p.host.pinned ? @"Unpin Tab" : @"Pin Tab";
    if ([key isEqual:@"linked"]) item.state = !!p.host.linked;
    if ([key isEqual:@"split"]) item.state = !!p.host.right;
    if ([key isEqual:@"sidebar"]) item.state = !p.host.side.collapsed;
    if ([key isEqual:@"inspector"]) item.state = !p.host.info.collapsed;
}

// AppKit can drop the numbered equivalents when the disk and browser menus
// trade places. Let the system (including user shortcuts) handle the event first.
@interface SPBrowserMenu : NSMenu
@property NSArray<NSMenuItem *> *viewModes;
@end
@implementation SPBrowserMenu
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if ([super performKeyEquivalent:event]) return YES;
    if (event.type != NSEventTypeKeyDown || NSApp.mainMenu != self ||
        (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagShift |
                                NSEventModifierFlagControl)) != NSEventModifierFlagCommand)
        return NO;
    NSString *digit = event.charactersIgnoringModifiers;
    if (digit.length != 1 ||
        ![NSCharacterSet.decimalDigitCharacterSet characterIsMember:[digit characterAtIndex:0]])
        return NO;
    SPApplication *app = spiralApp();
    if (!app.current || (NSApp.keyWindow && NSApp.keyWindow != app.current.window)) return NO;
    for (NSMenuItem *item in self.viewModes) {
        if (![shortcutCode(item.identifier) isEqual:digit] || item.hidden ||
            (item.userKeyEquivalent.length && ![item.userKeyEquivalent isEqual:digit]))
            continue;
        if (![app validateMenuItem:item]) return NO;
        return [NSApp sendAction:item.action to:item.target from:item];
    }
    return NO;
}
@end

@implementation SPApplication (Menus)
- (NSMenu *)menuWithKeys:(NSArray *)keys {
    NSMenu *menu = [NSMenu new];
    static NSDictionary *groups = @{
        @"tabActions" : @[ @"Tabs", @"duplicateTab renameTab pinTab reopen" ],
        @"openIn" : @[
            @"Open In",
            @"openTab openWindow openOther - editor manager openSystem openWith - contents original container finder"
        ],
        @"organize" : @[ @"Organize", @"alias link - byExtension byDate" ],
        @"archives" : @[ @"Archives", @"zip - archiveView extract extractTo" ],
        @"quickActions" : @[ @"Quick Actions", @"convert createPDF - download evict" ],
        @"copyAs" : @[ @"Copy As", @"path names shell serverPath checksum" ],
        @"moveCopy" : @[ @"Move & Copy", @"copyTo moveTo - copyAcross moveAcross" ],
        @"selection" : @[ @"Select", @"all invert pattern" ],
        @"sort" : @[
            @"Sort By", @"sort-name sort-modified sort-size sort-kind sort-created sort-added - reverse first"
        ],
        @"viewOptions" : @[ @"View Options", @"larger smaller actualSize - remember forget" ],
        @"panes" : @[ @"Dual Pane", @"split swap mirror linked - compare - copyAcross moveAcross" ],
        @"shelfActions" : @[ @"Shelf", @"shelf collect - copyShelf moveShelf clearShelf" ],
        @"workspaces" : @[ @"Workspaces", @"saveWorkspace loadWorkspace" ],
    };
    for (NSString *key in keys) {
        if ([key isEqual:@"-"]) {
            [menu addItem:NSMenuItem.separatorItem];
            continue;
        }
        NSArray *group = groups[key];
        if (group) {
            NSMenu *sub = [self menuWithKeys:[group[1] componentsSeparatedByString:@" "]];
            addSubmenu(menu, group[0], nil, sub).identifier = key;
            continue;
        }
        NSMenuItem *item = addCommand(menu, key, @selector(invoke:), self);
        if ([key isEqual:@"larger"]) alternateShortcut(item, [shortcutCode(key) isEqual:@"="] ? @"+" : @"");
        if ([key isEqual:@"hidden"]) alternateShortcut(item, [shortcutCode(key) isEqual:@"$."] ? @">" : @"");
    }
    return menu;
}
- (void)useMenu:(NSMenu *)bar {
    if (!bar || NSApp.mainMenu == bar) return;
    NSApp.mainMenu = bar;
    NSApp.servicesMenu = [[bar itemAtIndex:0].submenu itemWithTitle:@"Services"].submenu;
    NSApp.windowsMenu = [bar itemWithTitle:@"Window"].submenu;
}
- (NSMenu *)applicationMenu {
    NSMenu *app = [self menuWithKeys:@[ @"about", @"-", @"settings", @"shortcuts", @"-" ]];
    app.title = @"Spiral";
    NSMenu *services = [NSMenu new];
    command(app, @"Services", nil, @"", nil).submenu = services;
    [app addItem:NSMenuItem.separatorItem];
    command(app, @"Hide Spiral", @selector(hide:), @"h", NSApp);
    command(app, @"Hide Others", @selector(hideOtherApplications:), @"h", NSApp).keyEquivalentModifierMask =
        NSEventModifierFlagCommand | NSEventModifierFlagOption;
    command(app, @"Show All", @selector(unhideAllApplications:), @"", NSApp);
    [app addItem:NSMenuItem.separatorItem];
    command(app, @"Quit Spiral", @selector(terminate:), @"q", NSApp);
    return app;
}
- (NSMenu *)mainMenu {
    SPBrowserMenu *bar = [SPBrowserMenu new];
    NSMenu * (^section)(NSString *, NSString *) = ^NSMenu *(NSString *name, NSString *keys) {
        NSMenu *menu = [self menuWithKeys:[keys componentsSeparatedByString:@" "]];
        menu.title = name;
        command(bar, name, nil, @"", nil).submenu = menu;
        return menu;
    };
    NSMenu *app = self.applicationMenu;
    command(bar, @"Spiral", nil, @"", nil).submenu = app;
    NSApp.servicesMenu = [app itemWithTitle:@"Services"].submenu;
    NSMenu *file = section(@"File", @"window tab tabActions - folder group file - open openIn - quick info rename "
                                    @"duplicate - organize archives quickActions tags share - putBack trash -");
    command(file, @"Close", @selector(performClose:), @"w", nil);
    section(
        @"Edit",
        @"undo redo - cut copy paste pasteMove copyAs moveCopy - selection - find spotlight recursive saveSearch");
    NSMenu *view =
        section(@"View", @"view0 view1 view2 view3 - sort hidden viewOptions - sidebar inspector split - refresh");
    bar.viewModes = [view.itemArray
        filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"identifier IN %@",
                                                                     @[ @"view0", @"view1", @"view2", @"view3" ]]];
    command(view, @"Show Tab Bar", @selector(toggleTabBar:), @"", nil);
    command(view, @"Customize Toolbar…", @selector(runToolbarCustomizationPalette:), @"", nil);
    command(view, @"Enter Full Screen", @selector(toggleFullScreen:), @"f", nil).keyEquivalentModifierMask =
        NSEventModifierFlagCommand | NSEventModifierFlagControl;
    section(
        @"Go",
        @"back forward history up down go location - home desktop docs downloads applications library root bin - "
        @"favorite connect eject terminal");
    section(@"Tools", @"palette - scan duplicates checksum compareTree preferencesDisk - panes shelfActions - "
                      @"transfers pause stop");
    NSMenu *windows = section(@"Window", @"workspaces -");
    command(windows, @"Minimize", @selector(performMiniaturize:), @"m", nil);
    command(windows, @"Zoom", @selector(performZoom:), @"", nil);
    command(windows, @"Show Previous Tab", @selector(selectPreviousTab:), @"{", nil);
    command(windows, @"Show Next Tab", @selector(selectNextTab:), @"}", nil);
    command(windows, @"Move Tab to New Window", @selector(moveTabToNewWindow:), @"", nil);
    command(windows, @"Merge All Windows", @selector(mergeAllWindows:), @"", nil);
    command(windows, @"Show All Tabs", @selector(toggleTabOverview:), @"", nil);
    [windows addItem:NSMenuItem.separatorItem];
    command(windows, @"Bring All to Front", @selector(arrangeInFront:), @"", NSApp);
    NSApp.windowsMenu = windows;
    return bar;
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    NSString *key = item.identifier;
    SPPane *p = self.current.active;
    updateCommandState(item, p);
    if (commandIn(key, {@"trash", @"rename", @"copy"}))
        item.title = [self.current sidebarCommand:key].title ?: specFor(key).title;
    if (commandIn(key, {@"undo", @"redo"})) {
        NSString *name = specFor(key).title;
        NSString *title = ([key isEqual:@"undo"] ? self.transfers.undo : self.transfers.redo).title;
        item.title = !editingText() && title ? [name stringByAppendingFormat:@" %@", title] : name;
    }
    return enabledCommand(key, self.current);
}
@end
