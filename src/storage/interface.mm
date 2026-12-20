#import "storage/analyzer_private.hpp"
#include "viewport.hpp"

@implementation SPAnalyzer (Interface)
- (NSMenu *)measureMenu {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Measure By"];
    NSMenuItem *disk = command(menu, @"Size on Disk", @selector(measure:), @"", self);
    disk.toolTip =
        @"Count allocated blocks, including file-system overhead. Shared blocks can limit the space recovered.";
    NSMenuItem *logical = command(menu, @"Logical Size", @selector(measure:), @"", self);
    logical.tag = 1;
    logical.toolTip = @"Use file lengths before compression, including sparse regions. Both measures count each "
                      @"hard-linked file once.";
    return menu;
}
- (void)menus {
    NSMenu *bar = [NSMenu new];
    NSMenu * (^section)(NSString *) = ^NSMenu *(NSString *name) {
        NSMenuItem *item = command(bar, name, nil, @"", nil);
        return item.submenu = [[NSMenu alloc] initWithTitle:name];
    };
    NSMenu *app = section(@"Spiral");
    command(app, @"About Spiral", @selector(orderFrontStandardAboutPanel:), @"", NSApp);
    [app addItem:NSMenuItem.separatorItem];
    command(app, @"Settings…", @selector(settings:), @",", self);
    [app addItem:NSMenuItem.separatorItem];
    NSMenu *services = [[NSMenu alloc] initWithTitle:@"Services"];
    command(app, @"Services", nil, @"", nil).submenu = services;
    NSApp.servicesMenu = services;
    [app addItem:NSMenuItem.separatorItem];
    command(app, @"Hide Spiral", @selector(hide:), @"h", NSApp);
    command(app, @"Hide Others", @selector(hideOtherApplications:), @"h", NSApp).keyEquivalentModifierMask =
        NSEventModifierFlagCommand | NSEventModifierFlagOption;
    command(app, @"Show All", @selector(unhideAllApplications:), @"", NSApp);
    [app addItem:NSMenuItem.separatorItem];
    command(app, @"Quit Spiral", @selector(terminate:), @"q", NSApp);
    NSMenu *file = section(@"File");
    command(file, @"Scan Folder…", @selector(pick:), @"o", self);
    command(file, @"Scan Home Folder", @selector(home:), @"", self);
    command(file, @"Scan Startup Disk", @selector(disk:), @"", self);
    command(file, @"Rescan", @selector(refresh:), @"r", self);
    command(file, @"Full Rescan", @selector(fullRefresh:), @"r", self).keyEquivalentModifierMask =
        NSEventModifierFlagCommand | NSEventModifierFlagShift;
    command(file, @"Find Duplicates…", @selector(duplicates:), @"", self);
    command(file, @"Stop Scan", @selector(stop:), @".", self);
    [file addItem:NSMenuItem.separatorItem];
    command(file, @"Export Disk Usage…", @selector(exportUsage:), @"e", self).keyEquivalentModifierMask =
        NSEventModifierFlagCommand | NSEventModifierFlagShift;
    command(file, @"Compare with Report…", @selector(compareUsage:), @"", self);
    [file addItem:NSMenuItem.separatorItem];
    command(file, @"Quick Look", @selector(preview:), @"", self);
    command(file, @"Storage Details", @selector(getInfo:), @"i", self);
    command(file, @"Reveal in Finder", @selector(reveal:), @"f", self).keyEquivalentModifierMask =
        NSEventModifierFlagCommand | NSEventModifierFlagShift;
    command(file, @"Move to Trash…", @selector(trash:), @"\b", self);
    [file addItem:NSMenuItem.separatorItem];
    command(file, @"Close Window", @selector(performClose:), @"w", nil);
    NSMenu *edit = section(@"Edit");
    command(edit, @"Undo Move to Trash", @selector(undoAction:), @"z", self);
    command(edit, @"Cut", @selector(cut:), @"x", nil);
    command(edit, @"Copy", @selector(copy:), @"c", nil);
    command(edit, @"Paste", @selector(paste:), @"v", nil);
    command(edit, @"Select All", @selector(selectAll:), @"a", nil);
    [edit addItem:NSMenuItem.separatorItem];
    command(edit, @"Copy Path", @selector(copyPath:), @"c", self).keyEquivalentModifierMask =
        NSEventModifierFlagCommand | NSEventModifierFlagOption;
    command(edit, @"Find…", @selector(find:), @"f", self);
    NSMenu *view = section(@"View");
    self.overlays = [NSMenu new];
    for (NSUInteger i = 0; i < std::size(palettes); ++i) {
        auto *item = command(self.overlays, @(palettes[i].title), @selector(overlay:), @(i + 1).stringValue, self);
        item.tag = i;
        item.toolTip = @(palettes[i].help);
    }
    NSMenuItem *colors = [view addItemWithTitle:@"Color By" action:nil keyEquivalent:@""];
    colors.image = symbol(@"paintpalette");
    colors.submenu = self.overlays;
    NSMenuItem *measure = command(view, @"Measure By", nil, @"", nil);
    measure.image = symbol(@"ruler");
    measure.submenu = self.measureMenu;
    command(view, @"Filters", nil, @"", nil).submenu = self.filterMenu;
    command(view, @"Toggle Sidebar", @selector(sidebar:), @"s", self).keyEquivalentModifierMask =
        NSEventModifierFlagCommand | NSEventModifierFlagControl;
    [view addItem:NSMenuItem.separatorItem];
    alternateShortcut(command(view, @"Zoom In", @selector(zoomMapIn:), @"=", self), @"+");
    command(view, @"Zoom Out", @selector(zoomMapOut:), @"-", self);
    command(view, @"Fit Map", @selector(fitMap:), @"0", self);
    NSMenuItem *zoomItem = command(view, @"Zoom to Selection", @selector(zoomSelection:), @"0", self);
    zoomItem.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
    alternateShortcut(zoomItem, @")");
    NSMenu *go = section(@"Go");
    command(go, @"Back", @selector(back:), @"[", self);
    command(go, @"Forward", @selector(forward:), @"]", self);
    command(go, @"Scan Root", @selector(root:), @"", self);
    command(go, @"Show Containing Folder", @selector(showContainer:), @"", self);
    command(go, @"Enclosing Folder", @selector(up:),
            [NSString stringWithFormat:@"%C", (unichar)NSUpArrowFunctionKey], self);
    NSMenu *win = section(@"Window");
    command(win, @"Minimize", @selector(performMiniaturize:), @"m", nil);
    command(win, @"Zoom", @selector(performZoom:), @"", nil);
    [win addItem:NSMenuItem.separatorItem];
    command(win, @"Bring All to Front", @selector(arrangeInFront:), @"", NSApp);
    self.diskMenu = NSApp.mainMenu = bar;
    NSApp.windowsMenu = win;
}
- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)bar {
    return @[
        NSToolbarToggleSidebarItemIdentifier, @"open", NSToolbarSidebarTrackingSeparatorItemIdentifier, @"back",
        @"forward", @"up", NSToolbarFlexibleSpaceItemIdentifier, @"measure", @"color", @"refresh", @"duplicates",
        @"trash"
    ];
}
- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)bar {
    return [[self toolbarDefaultItemIdentifiers:bar]
        arrayByAddingObjectsFromArray:@[ @"export", @"compare", @"info" ]];
}
- (NSToolbarItem *)toolbar:(NSToolbar *)bar
        itemForItemIdentifier:(NSString *)ident
    willBeInsertedIntoToolbar:(BOOL)flag {
    NSArray *spec = @{
        @"open" : @[
            @"Scan Folder", @"folder.badge.plus", @"Choose a folder to scan (⌘O).",
            NSStringFromSelector(@selector(pick:))
        ],
        @"back" : @[ @"Back", @"chevron.left", @"Go back (⌘[).", NSStringFromSelector(@selector(back:)) ],
        @"forward" :
            @[ @"Forward", @"chevron.right", @"Go forward (⌘]).", NSStringFromSelector(@selector(forward:)) ],
        @"up" : @[
            @"Enclosing Folder", @"arrow.up", @"Move up one level within this scan (⌘↑).",
            NSStringFromSelector(@selector(up:))
        ],
        @"refresh" : @[
            @"Rescan", @"arrow.clockwise", @"Update the scan (⌘R). Use ⇧⌘R to read every folder again.",
            NSStringFromSelector(@selector(refresh:))
        ],
        @"info" : @[
            @"Storage Details", @"info.circle",
            @"Compare allocated and logical sizes for the selection or current folder (⌘I).",
            NSStringFromSelector(@selector(getInfo:))
        ],
        @"export" : @[
            @"Export Disk Usage", @"square.and.arrow.up", @"Save a CSV containing both measurements.",
            NSStringFromSelector(@selector(exportUsage:))
        ],
        @"compare" : @[
            @"Compare with Report", @"chart.bar", @"Compare this folder with an earlier scan.",
            NSStringFromSelector(@selector(compareUsage:))
        ],
        @"duplicates" : @[
            @"Find Duplicates", @"doc.on.doc", @"Review identical files in this folder.",
            NSStringFromSelector(@selector(duplicates:))
        ],
        @"trash" : @[
            @"Move to Trash", @"trash", @"Move the selected item to Trash (⌘⌫).",
            NSStringFromSelector(@selector(trash:))
        ]
    }[ident];
    if ([ident isEqual:@"color"] || [ident isEqual:@"measure"]) {
        BOOL color = [ident isEqual:@"color"];
        NSMenuToolbarItem *item = [[NSMenuToolbarItem alloc] initWithItemIdentifier:ident];
        item.label = color ? @"Color By" : @"Measure By";
        item.image = symbol(color ? @"paintpalette" : @"ruler");
        item.toolTip = color ? @"Choose a color palette (⌘1–6)."
                             : @"Switch between size on disk and logical size without rescanning.";
        item.menu = color ? self.overlays.copy : self.measureMenu;
        item.showsIndicator = YES;
        return item;
    }
    if (!spec) return nil;
    NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:ident];
    item.label = spec[0];
    item.image = symbol(spec[1]);
    item.toolTip = spec[2];
    item.action = NSSelectorFromString(spec[3]);
    item.target = self;
    return item;
}
- (void)zoomMapIn:(id)sender {
    [self.window makeFirstResponder:self.map];
    [self.map zoomBy:1.5 at:NSMakePoint(NSMidX(self.map.bounds), NSMidY(self.map.bounds))];
}
- (void)zoomMapOut:(id)sender {
    [self.window makeFirstResponder:self.map];
    [self.map zoomBy:1 / 1.5 at:NSMakePoint(NSMidX(self.map.bounds), NSMidY(self.map.bounds))];
}
- (void)zoomSelection:(id)sender {
    if (![self enabled:@selector(zoomSelection:)]) return;
    [self.window makeFirstResponder:self.map];
    if (![self.map zoomToSelection])
        [self error:@"This item is too small to display here. Open its containing folder first."];
}
- (void)fitMap:(id)sender {
    [self.window makeFirstResponder:self.map];
    [self.map fitMap];
}
- (void)sidebar:(id)sender {
    [self.split toggleSidebar:sender];
}
- (void)overlay:(NSMenuItem *)sender {
    [self applyPalette:static_cast<Overlay>(sender.tag)];
    [self record:@"overlay" detail:@(palette(mode).title)];
}
- (void)applyPalette:(Overlay)next {
    mode = next;
    colorTime = time(nullptr);
    [self.map clearHover];
    [self.map refreshDescription];
    auto visible = [self.table rowsInRect:self.table.visibleRect];
    if (visible.length)
        [self.table reloadDataForRowIndexes:[NSIndexSet indexSetWithIndexesInRange:visible]
                              columnIndexes:[NSIndexSet indexSetWithIndex:0]];
    [self.map setNeedsDisplay:YES];
}
- (BOOL)enabled:(SEL)a {
    if (_duplicateReview &&
        (a == @selector(pick:) || a == @selector(home:) || a == @selector(disk:) || a == @selector(duplicates:) ||
         a == @selector(measure:) || a == @selector(refresh:) || a == @selector(fullRefresh:) ||
         a == @selector(exportUsage:) || a == @selector(compareUsage:)))
        return NO;
    if (self.detached && (a == @selector(preview:) || a == @selector(reveal:) || a == @selector(duplicates:) ||
                          a == @selector(measure:) || a == @selector(refresh:) || a == @selector(fullRefresh:) ||
                          a == @selector(compareUsage:)))
        return NO;
    if (a == @selector(measure:)) return !self.moving && !_progress && !_report && !self.window.attachedSheet;
    if (a == @selector(saveFilter:)) return folder && self.search.stringValue.length && !self.moving;
    if (a == @selector(applyFilter:)) return folder && !self.moving;
    if (self.moving && (a == @selector(up:) || a == @selector(back:) || a == @selector(forward:) ||
                        a == @selector(showContainer:) || a == @selector(root:) || a == @selector(enter:)))
        return NO;
    if (a == @selector(zoomSelection:)) return selection && owner && selection->bytes && !self.moving;
    if (a == @selector(zoomMapIn:))
        return folder && folder->bytes && !self.moving && self.map.zoom < MapViewport::maximum;
    if (a == @selector(zoomMapOut:) || a == @selector(fitMap:)) return folder && self.map.zoom > 1 && !self.moving;
    if (a == @selector(preview:)) return selection && owner && !owner->isOffline(*selection) && !self.moving;
    if (a == @selector(back:)) return folder && !_back.empty();
    if (a == @selector(forward:)) return folder && !_forward.empty();
    if (a == @selector(root:)) return folder && folder->parent;
    if (a == @selector(showContainer:)) return selection && owner != folder;
    if (a == @selector(duplicates:))
        return folder && !_progress && !_report && !self.moving && !self.window.attachedSheet;
    if (a == @selector(find:) || a == @selector(sidebar:)) return folder != nullptr;
    if (a == @selector(undoAction:) && self.search.currentEditor)
        return self.search.currentEditor.undoManager.canUndo;
    if (a == @selector(restore:) || a == @selector(undoAction:))
        return !_undo.empty() && !self.moving && !_progress && !_report;
    if (a == @selector(getInfo:)) return folder && !highlight && !self.moving && !_progress;
    if (a == @selector(trash:)) return self.canTrashSelection && !self.search.currentEditor;
    if (a == @selector(refresh:) || a == @selector(fullRefresh:))
        return self.rootURL && !_progress && !_report && !self.moving;
    if (a == @selector(stop:))
        return (_verification && !_verification->cancel) ||
               (_progress && !_progress->cancel && !_progress->committed()) ||
               (_report && !_report->cancel && !_report->committed()) ||
               (_duplicateReview && !_duplicateReview.cancelled);
    if (a == @selector(exportUsage:) || a == @selector(compareUsage:))
        return folder && !self.moving && !_progress && !_report && !self.window.attachedSheet;
    if (a == @selector(up:)) return folder && folder->parent;
    if (a == @selector(enter:)) return selection && selection->folder;
    if (a == @selector(copyPath:) || a == @selector(reveal:)) return folder && !highlight;
    if (a == @selector(pick:) || a == @selector(home:) || a == @selector(disk:))
        return !self.moving && !self.window.attachedSheet;
    return YES;
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(settings:)) return YES;
    NSWindow *key = NSApp.keyWindow;
    BOOL mainPreview =
        [key isKindOfClass:QLPreviewPanel.class] && ((QLPreviewPanel *)key).dataSource == self.window;
    if (key && key != self.window && !mainPreview && item.menu.supermenu && item.action != @selector(pick:) &&
        item.action != @selector(home:) && item.action != @selector(disk:))
        return NO;
    if (item.action == @selector(stop:))
        item.title = _verification ? @"Stop Checking" : _report && !_progress ? @"Stop Report" : @"Stop Scan";
    if (item.action == @selector(undoAction:))
        item.title = self.search.currentEditor ? @"Undo" : @"Undo Move to Trash";
    if (item.action == @selector(overlay:))
        item.state = item.tag == NSInteger(mode) ? NSControlStateValueOn : NSControlStateValueOff;
    if (item.action == @selector(measure:))
        item.state = item.tag == NSInteger(_measure) ? NSControlStateValueOn : NSControlStateValueOff;
    if (item.action == @selector(applyFilter:))
        item.state =
            item.tag == self.panels.selectedSegment && [item.representedObject isEqual:self.search.stringValue];
    return [self enabled:item.action];
}
- (BOOL)validateToolbarItem:(NSToolbarItem *)item {
    return [self enabled:item.action];
}
@end
