#import "browser/inspection.hpp"
#import "app/defaults.hpp"
#import "storage/analyzer.hpp"
#import "browser/info.hpp"

NSMenuItem *addAction(NSMenu *menu, NSString *key, NSString *title, NSString *icon, SEL action, id target) {
    NSMenuItem *item = command(menu, title, action, @"", target);
    item.identifier = key;
    if (icon.length) item.image = symbol(icon);
    return item;
}

NSMenuItem *addSubmenu(NSMenu *parent, NSString *title, NSString *icon, NSMenu *submenu) {
    if (!submenu.numberOfItems) return nil;
    NSMenuItem *last = parent.itemArray.lastObject;
    NSMenuItem *item = addAction(parent, nil, title, icon, nil, nil);
    if ([last.identifier isEqual:@"trash"]) {
        [parent removeItem:item];
        NSInteger index = [parent indexOfItem:last];
        if (index && [parent itemAtIndex:index - 1].isSeparatorItem) --index;
        [parent insertItem:item atIndex:index];
    }
    submenu.title = title;
    item.submenu = submenu;
    return item;
}

BOOL contextKey(NSEvent *event) {
    NSEventModifierFlags flags = event.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagCommand |
                                                        NSEventModifierFlagControl | NSEventModifierFlagOption);
    return (flags == NSEventModifierFlagShift && event.keyCode == 109) ||
           (flags == NSEventModifierFlagControl && (event.keyCode == 36 || event.keyCode == 76));
}

void showMenu(NSMenu *menu, NSView *view, NSRect selection) {
    if (!menu.numberOfItems) return;
    NSRect anchor = NSIntersectionRect(view.visibleRect, selection);
    if (NSIsEmptyRect(anchor)) anchor = view.visibleRect;
    NSPoint point = NSMakePoint(NSMinX(anchor) + MIN(32, NSWidth(anchor) / 2), NSMidY(anchor));
    [menu popUpMenuPositioningItem:nil atLocation:point inView:view];
}

static NSMenu *newMenu() {
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    return menu;
}

@implementation SPFileContext {
    SPSelectionTraits _traits;
    NSDictionary *_mount;
    BOOL _reference;
    BOOL _hasPane;
    BOOL _inspection;
    __weak NSMenu *_applications;
    __weak NSMenu *_tags;
}
+ (instancetype)items:(NSArray<SPNode *> *)items directory:(NSURL *)directory pane:(SPPane *)pane {
    SPFileContext *context = [self new];
    context->_items = items.copy ?: @[];
    context->_directory = directory;
    context->_pane = pane;
    context->_hasPane = pane != nil;
    return context;
}
+ (instancetype)selection:(SPPane *)pane {
    SPFileContext *context = [self items:pane.chosen directory:pane.url pane:pane];
    context->_selection = YES;
    return context;
}
+ (instancetype)folder:(NSURL *)folder pane:(SPPane *)pane {
    // Sidebar and path components are locations, not children of the open listing.
    // Resolve full metadata off the main thread only when an action needs it.
    SPNode *node = [SPNode new];
    node.url = folder;
    node.name = titleFor(folder);
    node.folder = YES;
    NSDictionary *volume = volumeContaining(spiralApp().volumes, folder.path);
    node.readOnly = [volume[@"readOnly"] boolValue];
    node.mount = [folder.path isEqual:@"/"] || [volume[@"path"] isEqual:folder.path];
    node.remote = [volume[@"remote"] boolValue] || (!volume && [folder.path hasPrefix:@"/Volumes/"]);
    if (node.mount && volume[@"identity"])
        node.identity = volume[@"identity"];
    else if (!node.remote)
        node.identity = fileIdentity(folder);
    SPFileContext *context = [self items:@[ node ] directory:folder.URLByDeletingLastPathComponent pane:pane];
    context->_reference = YES;
    context->_mount = volume;
    return context;
}
- (NSURL *)target {
    SPNode *one = self.items.firstObject;
    if (self.items.count != 1) return self.directory;
    return one.folder ? one.url : one.url.URLByDeletingLastPathComponent;
}

- (NSMenuItem *)add:(NSString *)key to:(NSMenu *)menu {
    if ([key isEqual:@"collect"] && self.previewWindow &&
        self.previewWindow == ((NSWindowController *)spiralApp().shelfController).window)
        key = @"removeShelf";
    if ([key isEqual:@"pasteMove"] && spiralApp().cut && spiralApp().cutCount == spiralApp().fileBoard.changeCount)
        return nil;
    if ([key isEqual:@"favorite"]) {
        NSArray *favorites = [prefs() arrayForKey:@"Favorites"];
        if (self.items.count == 1 && [favorites containsObject:self.items.firstObject.url.path]) return nil;
    }
    BOOL enabled = enabledForFiles(key, self.pane, self.items, self.directory, &_traits);
    if (!enabled && ![key isEqual:@"paste"]) return nil;
    NSMenuItem *item = addCommand(menu, key, @selector(perform:), self);
    item.representedObject = self;
    item.enabled = enabled;
    SPCommand *spec = specFor(key);
    if (spec.icon.length) item.image = symbol(spec.icon);
    if (![spec.hint isEqual:spec.title]) item.toolTip = spec.hint;
    updateCommandState(item, self.pane);
    if (self.items.count == 1 && [key isEqual:@"names"]) item.title = @"Copy Name";
    if (self.items.count > 1 && [key isEqual:@"path"]) item.title = @"Copy Paths";
    if (self.items.count > 1 && [key isEqual:@"convert"]) item.title = @"Convert Images…";
    if (self.analyzer && [key isEqual:@"container"]) item.title = @"Show in Spiral";
    if (self.items.count && [key isEqual:@"pasteMove"]) item.title = @"Move Items into Folder";
    if ([key isEqual:@"paste"]) {
        SPApplication *app = spiralApp();
        BOOL move = app.cut && app.clipboard.count && app.fileBoard.changeCount == app.cutCount;
        item.title = self.items.count ? (move ? @"Move into Folder" : @"Paste into Folder")
                                      : (move ? @"Move Items Here" : @"Paste");
    }
    return item;
}

- (void)group:(NSString *)keys in:(NSMenu *)menu {
    BOOL separate = menu.numberOfItems > 0;
    for (NSString *key in [keys componentsSeparatedByString:@" "]) {
        if ([key isEqual:@"-"]) {
            separate = menu.numberOfItems > 0;
            continue;
        }
        if (![self add:key to:menu]) continue;
        if (separate) [menu insertItem:NSMenuItem.separatorItem atIndex:menu.numberOfItems - 1];
        separate = NO;
    }
}

- (NSMenu *)submenu:(NSString *)title icon:(NSString *)icon keys:(NSString *)keys in:(NSMenu *)menu {
    NSMenu *sub = newMenu();
    [self group:keys in:sub];
    addSubmenu(menu, title, icon, sub);
    return sub;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    return item.enabled;
}
- (void)menuNeedsUpdate:(NSMenu *)menu {
    if (menu == _applications) [self listApplications:menu];
    if (menu == _tags) {
        if (self.items.count <= 32)
            for (SPNode *node in self.items)
                if (!node.remote) (void)node.resolvedTags;
        [self listTags:menu];
    }
}
- (void)listApplications:(NSMenu *)menu {
    if ([menu.itemArray.firstObject.identifier isEqual:@"openUsing"] || self.items.count > 24) return;
    if (![menu.itemArray.firstObject.identifier isEqual:@"openSystem"]) {
        for (SPNode *item in self.items)
            if (apps::fileChoice(item, apps::current())) {
                NSMenuItem *system = [self add:@"openSystem" to:menu];
                if (system) {
                    [menu removeItem:system];
                    [menu insertItem:system atIndex:0];
                }
                break;
            }
    }
    NSMutableOrderedSet<NSURL *> *apps = nil;
    NSURL *preferred = nil;
    for (SPNode *item in self.items) {
        if (item.remote || item.unavailable) return;
        NSArray *candidates = [desktop() URLsForApplicationsToOpenURL:item.url];
        if (!apps) {
            apps = [NSMutableOrderedSet orderedSetWithArray:candidates];
            preferred = [desktop() URLForApplicationToOpenURL:item.url];
        } else {
            [apps intersectSet:[NSSet setWithArray:candidates]];
            if (![preferred isEqual:[desktop() URLForApplicationToOpenURL:item.url]]) preferred = nil;
        }
        if (!apps.count) return;
    }
    [apps sortUsingComparator:^NSComparisonResult(NSURL *left, NSURL *right) {
        if ([left isEqual:preferred]) return NSOrderedAscending;
        if ([right isEqual:preferred]) return NSOrderedDescending;
        return [leaf(left) localizedStandardCompare:leaf(right)];
    }];
    NSInteger position = 0;
    for (NSURL *url in apps) {
        NSString *name = leaf(url).stringByDeletingPathExtension;
        if ([url isEqual:preferred]) name = [name stringByAppendingString:@" (macOS default)"];
        NSMenuItem *item = [menu insertItemWithTitle:name
                                              action:@selector(perform:)
                                       keyEquivalent:@""
                                             atIndex:position++];
        item.identifier = @"openUsing";
        item.target = self;
        item.representedObject = url;
        item.toolTip = url.path;
        item.image = [[desktop() iconForFile:url.path] copy];
        item.image.size = NSMakeSize(16, 16);
    }
    if (position) [menu insertItem:NSMenuItem.separatorItem atIndex:position];
}
- (void)listTags:(NSMenu *)menu {
    [menu removeAllItems];
    NSMutableOrderedSet *tags = [NSMutableOrderedSet orderedSetWithArray:[prefs() arrayForKey:@"Tags"] ?: @[]];
    NSCountedSet *counts = [NSCountedSet new];
    for (SPNode *node in self.items) {
        for (NSString *tag in node.tags) {
            [counts addObject:tag];
            [tags addObject:tag];
        }
    }
    for (NSString *tag in tags) {
        NSMenuItem *item = addAction(menu, @"toggleTag", tag, @"circle.fill", @selector(perform:), self);
        item.representedObject = self;
        item.image = tagSymbol(tag);
        NSUInteger n = [counts countForObject:tag];
        item.state = !n                      ? NSControlStateValueOff
                     : n == self.items.count ? NSControlStateValueOn
                                             : NSControlStateValueMixed;
    }
    if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
    [self add:@"tags" to:menu].title = @"Edit Tags…";
}

- (NSMenu *)backgroundMenu {
    NSMenu *menu = newMenu();
    NSDictionary *volume = volumeContaining(spiralApp().volumes, self.directory.path);
    BOOL writable = ![volume[@"readOnly"] boolValue] &&
                    ![self.directory.path isEqual:[@"~/.Trash" stringByExpandingTildeInPath]];
    if (writable) {
        [self group:@"folder file" in:menu];
        [self group:@"paste pasteMove" in:menu];
        [self submenu:@"Shelf" icon:@"tray" keys:@"copyShelf moveShelf" in:menu];
    }
    if (self.pane && [self.directory.path isEqual:self.pane.url.path]) {
        [self group:@"undo redo" in:menu];
        if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
        [self submenu:@"View As"
                 icon:@"square.grid.2x2"
                 keys:@"view0 view1 view2 view3 - larger smaller actualSize - remember forget"
                   in:menu];
        [self submenu:@"Sort By"
                 icon:@"arrow.up.arrow.down"
                 keys:@"sort-name sort-modified sort-size sort-kind sort-created sort-added - reverse first"
                   in:menu];
        [self add:@"hidden" to:menu];
        [self add:@"refresh" to:menu];
        [self submenu:@"Select" icon:@"checkmark.circle" keys:@"all invert pattern" in:menu];
        [self add:@"saveSearch" to:menu];
    }
    [self group:@"info path" in:menu];
    [self submenu:@"Folder Actions"
             icon:@"folder"
             keys:@"favorite finder manager terminal - shell serverPath - scan duplicates compareTree"
               in:menu];
    return menu;
}

- (NSMenu *)menu {
    _contextual = YES;
    _inspection = self.inspectionWindow != nil;
    if (!self.items.count) return [self backgroundMenu];
    NSMenu *menu = newMenu();
    SPNode *one = self.items.firstObject;
    BOOL folder = self.items.count == 1 && one.folder;
    _traits = self.items == self.pane.chosen ? self.pane.selectionTraits : SPSelectionTraits(self.items);
    BOOL folders = _traits.folders;
    BOOL writable = !_inspection && _traits.writable;
    BOOL movable = _traits.movable;
    BOOL trash = folder && [one.url.path isEqual:[@"~/.Trash" stringByExpandingTildeInPath]];
    if (trash) writable = NO;
    if (_inspection) {
        [self group:folders ? @"openWindow" : @"open" in:menu];
        [self
            group:[self.inspectionWindow isKindOfClass:SPInfoPanel.class] ? @"quick finder" : @"quick info finder"
               in:menu];
        [self group:@"copy path names shell" in:menu];
        return menu;
    }
    if (!trash && isTrashLocation(one.url)) {
        [self group:@"putBack moveTo copyTo" in:menu];
        [self group:folder ? @"open openTab quick info" : @"quick info" in:menu];
        [self group:@"copy" in:menu];
        [self submenu:@"Copy As" icon:@"doc.on.doc" keys:@"path names shell checksum" in:menu];
        [self group:@"finder" in:menu];
        return menu;
    }
    [self group:@"open openTab" in:menu];
    if (folders) {
        [self submenu:@"Open In"
                 icon:@"arrow.up.forward.app"
                 keys:folder ? @"openWindow openOther - terminal editor manager openWith" : @"openWindow"
                   in:menu];
    } else {
        NSMenu *handlers = [self submenu:@"Open With" icon:@"app.dashed" keys:@"editor openWith" in:menu];
        handlers.itemArray.lastObject.title = @"Other…";
        _applications = handlers;
        handlers.delegate = self;
    }
    [self add:@"original" to:menu];
    if (one.ubiquitous) [self add:@"download" to:menu];
    [self add:@"contents" to:menu];
    [self add:@"archiveView" to:menu];
    [self add:@"extract" to:menu];
    if (self.pane.query.length || self.analyzer) [self add:@"container" to:menu];
    [self group:@"quick info" in:menu];
    if (writable && movable) {
        [self add:@"rename" to:menu];
        [self add:@"duplicate" to:menu];
    }
    [self group:writable && movable ? @"cut copy" : @"copy" in:menu];
    if (folder && writable) [self add:@"paste" to:menu];
    [self submenu:@"Copy As" icon:@"doc.on.doc" keys:@"path names shell serverPath checksum" in:menu];
    NSMenu *transfer = newMenu();
    [self group:writable && movable ? @"copyTo moveTo - copyAcross moveAcross" : @"copyTo copyAcross" in:transfer];
    if (folder && writable) {
        [self group:@"pasteMove - copyShelf moveShelf" in:transfer];
    }
    addSubmenu(menu, @"Move & Copy", @"arrow.left.arrow.right", transfer);
    [self group:@"share" in:menu];
    if (_traits.printable || one.ubiquitous)
        [self submenu:@"Quick Actions" icon:@"bolt" keys:@"convert createPDF evict" in:menu];
    if (writable && _traits.taggable) {
        NSMenu *tags = newMenu();
        [self add:@"tags" to:tags].title = @"Edit Tags…";
        _tags = tags;
        tags.delegate = self;
        addSubmenu(menu, @"Tags", @"tag", tags);
    }
    NSMenu *organize = newMenu();
    if (folder && writable) {
        [self add:@"folder" to:organize].title = @"New Folder Inside…";
        [self add:@"file" to:organize].title = @"New Text File Inside…";
    }
    if (writable && movable)
        [self group:@"group byExtension byDate - zip alias link" in:organize];
    else if (!one.mount && !trash)
        [self add:@"zip" to:organize];
    if (!trash) [self group:@"favorite collect" in:organize];
    addSubmenu(menu, @"Organize", @"folder.badge.gearshape", organize);
    NSMenu *tools = newMenu();
    if (!self.pane.query.length && !self.analyzer) [self add:@"container" to:tools];
    [self add:@"finder" to:tools];
    [self add:@"extractTo" to:tools];
    if (!folders) {
        [self add:@"terminal" to:tools];
        [self add:@"manager" to:tools];
    }
    [self group:@"scan duplicates compareTree" in:tools];
    addSubmenu(menu, @"Tools", @"wrench.and.screwdriver", tools);
    if (writable && movable && (!self.analyzer || self.analyzer.canTrashSelection)) [self group:@"trash" in:menu];
    return menu;
}

- (void)invokeKey:(NSString *)key {
    _inspection = self.inspectionWindow != nil;
    _contextual = YES;
    NSMenuItem *item = [NSMenuItem new];
    item.identifier = [key isEqual:@"down"] ? @"open" : key;
    [self perform:item];
}
- (void)perform:(NSMenuItem *)sender {
    if (self.checkTarget && !self.checkTarget()) return;
    if (self.analyzer) {
        NSString *key = sender.identifier;
        if ([key isEqual:@"trash"]) return [self.analyzer trash:sender];
        if ([key isEqual:@"quick"]) return [self.analyzer preview:sender];
        if ([key isEqual:@"container"]) return [self.analyzer reveal:sender];
        if ([key isEqual:@"duplicates"]) return [self.analyzer duplicates:sender];
        [self.analyzer resolveSelection:^(SPNode *node) {
            SPFileContext *resolved = [SPFileContext items:@[ node ]
                                                 directory:node.url.URLByDeletingLastPathComponent
                                                      pane:nil];
            resolved->_contextual = YES;
            resolved.analyzer = self.analyzer;
            [resolved performVerified:sender];
        }];
        return;
    }
    [self performVerified:sender];
}
- (void)performVerified:(NSMenuItem *)sender {
    SPWorkspace *host = self.pane.host;
    if (_hasPane && (!host || (self.pane != host.left && self.pane != host.right))) return;
    if (_inspection && !self.inspectionWindow) return;
    NSString *key = sender.identifier;
    if (!enabledForFiles(key, self.pane, self.items, self.directory)) return;
    if ((_inspection || self.previewWindow) && writeClipboard(key, self.items, self.directory)) return;
    if (_inspection && [key isEqual:@"finder"]) {
        [desktop() activateFileViewerSelectingURLs:[self.items valueForKey:@"url"]];
        return;
    }
    if ((_inspection || self.previewWindow) && [key isEqual:@"quick"]) {
        [(SPInspectionPanel *)(self.inspectionWindow ?: self.previewWindow) previewFiles:self.items];
        return;
    }
    if ((!_reference || self.items.firstObject.identity) && [key isEqual:@"info"]) {
        [spiralApp() showInfo:self.items directory:self.directory inWindow:self.inspectionWindow ?: self.previewWindow ?: self.analyzer.window ?: host.window];
        return;
    }
    if (self.analyzer) {
        if (writeClipboard(key, self.items, self.directory)) return;
        if ([key isEqual:@"collect"]) return [spiralApp() collectItems:self.items];
        if ([key isEqual:@"scan"]) return [spiralApp() scan:self.target];
        if ([key isEqual:@"finder"])
            return [desktop() activateFileViewerSelectingURLs:[self.items valueForKey:@"url"]];
    }
    if (!host) host = spiralApp().current ?: [spiralApp() open:self.directory tab:NO state:nil];
    if (!_inspection && host.window.attachedSheet) return;
    if ((self.analyzer || self.previewWindow) &&
        !commandIn(key, {@"info", @"openUsing", @"toggleTag", @"openWindow", @"openTab", @"terminal", @"editor",
                         @"manager", @"openSystem", @"extract", @"removeShelf", @"copy", @"cut", @"path", @"names",
                         @"shell", @"finder"}))
        [host.window makeKeyAndOrderFront:nil];
    [self.pane activate];
    if (_reference && !commandIn(key, {@"path", @"names", @"shell", @"serverPath", @"favorite", @"finder"})) {
        SPNode *original = self.items.firstObject;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *mount = self->_mount;
            BOOL mounted = mount ? [mount[@"identity"] isEqual:directoryIdentity(directoryURL(mount[@"path"]))]
                                 : !original.remote;
            SPNode *node = mounted ? [SPNode read:original.url] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (host.window.attachedSheet || ![spiralApp().windows containsObject:host] ||
                    (self.pane != host.left && self.pane != host.right))
                    return;
                if (!node || (!original.identity && !original.remote) ||
                    (original.identity && ![node.identity isEqual:original.identity])) {
                    [host alert:@"Folder unavailable" detail:original.url.path];
                    return;
                }
                SPFileContext *resolved = [SPFileContext items:@[ node ] directory:self.directory pane:self.pane];
                resolved->_contextual = YES;
                [resolved perform:sender];
            });
        });
        return;
    }
    if ([key isEqual:@"openUsing"]) {
        [host openFiles:[self.items valueForKey:@"url"] using:sender.representedObject];
    } else if ([key isEqual:@"toggleTag"]) {
        [host tagItems:self.items tag:sender.title remove:sender.state == NSControlStateValueOn];
    } else
        [host run:key context:self];
}
@end

BOOL isItemCommand(NSString *key) {
    return commandIn(key,
                     {@"open",        @"openTab",   @"openWindow",  @"openOther",  @"openWith",  @"down",
                      @"container",   @"original",  @"contents",    @"quick",      @"finder",    @"info",
                      @"rename",      @"duplicate", @"trash",       @"putBack",    @"tags",      @"zip",
                      @"extract",     @"extractTo", @"archiveView", @"convert",    @"createPDF", @"download",
                      @"evict",       @"group",     @"link",        @"alias",      @"share",     @"copy",
                      @"cut",         @"names",     @"path",        @"serverPath", @"shell",     @"copyAcross",
                      @"moveAcross",  @"moveTo",    @"copyTo",      @"favorite",   @"collect",   @"checksum",
                      @"terminal",    @"editor",    @"manager",     @"openSystem", @"scan",      @"duplicates",
                      @"compareTree", @"byDate",    @"byExtension"});
}

SPFileContext *focusedContext(NSString *key) {
    id responder = commandWindow().firstResponder;
    if (!isItemCommand(key) &&
        !(responder && responder == spiralApp().current.sidebar &&
          commandIn(key, {@"paste", @"pasteMove", @"folder", @"file", @"copyShelf", @"moveShelf"})))
        return nil;
    if ([responder respondsToSelector:@selector(commandContext)])
        return [(id<SPFileCommandSource>)responder commandContext];
    if ([NSApp.keyWindow respondsToSelector:@selector(commandContext)])
        return [(id<SPFileCommandSource>)NSApp.keyWindow commandContext];
    return nil;
}
