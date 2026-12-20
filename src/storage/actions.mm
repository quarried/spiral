#import "storage/analyzer_private.hpp"
#include "local_io.hpp"

@implementation SPAnalyzer (Actions)
- (void)describe:(const Directory *)d entry:(const Entry *)e {
    if (!folder || (e && !d)) return;
    if (!e && highlight) {
        self.location.stringValue =
            highlight->suffix.empty() ? @"No extension" : [@"." stringByAppendingString:native(highlight->suffix)];
        self.detail.stringValue =
            [NSString stringWithFormat:@"%@ files · %@ · %@", number(highlight->count), sizeText(highlight->bytes),
                                       share(highlight->bytes, folder->bytes)];
    } else {
        self.location.stringValue = native(pathOf(*snapshot, d ? *d : *folder, e));
        self.detail.stringValue =
            e ? [NSString stringWithFormat:@"%@ · %@ · %@", native(overlayHint(*d, *e, mode, colorTime, folder)),
                                           sizeText(e->bytes), share(e->bytes, folder->bytes)]
              : @(palette(mode).title);
        if (e && e->folder && e->folder->unread && !e->bytes)
            self.detail.stringValue = e->folder->offline ? @"Cloud-only folder" : @"Unreadable folder";
        else if (e && d->isOffline(*e))
            self.detail.stringValue = [self.detail.stringValue stringByAppendingString:@" · Cloud only"];
    }
    self.location.toolTip = self.location.stringValue;
    self.detail.toolTip = @(palette(mode).help);
}
- (void)selectOwner:(const Directory *)d entry:(const Entry *)e {
    const bool clearedType = highlight != nullptr;
    if (clearedType)
        [self.map setNeedsDisplay:YES];
    else if (selection != e) {
        [self.map redrawEntry:selection];
        [self.map redrawEntry:e];
    }
    BOOL changed = selection != e || owner != d;
    selection = e;
    owner = d;
    if (changed) [self updatePreview];
    highlight = nullptr;
    self.syncing = YES;
    size_t row = listing.indexOf(e, d);
    if (row < listing.size()) {
        [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
        [self.table scrollRowToVisible:row];
    } else
        [self.table deselectAll:nil];
    self.syncing = NO;
    [self describe:d entry:e];
    if (clearedType || self.window.firstResponder == self.map)
        NSAccessibilityPostNotification(self.map, NSAccessibilityValueChangedNotification);
    [self.window.toolbar validateVisibleItems];
}
- (NSString *)tip:(const Directory *)d entry:(const Entry *)e {
    if (e->folder && e->folder->unread)
        return [NSString stringWithFormat:@"%@\n%@", native(pathOf(*snapshot, *d, e)),
                                          e->folder->offline ? @"Cloud-only folder · Contents not downloaded"
                                                             : @"Couldn’t read this folder"];
    NSString *date = @"Unknown";
    bool modified = mode == Overlay::Modified || mode == Overlay::Cleanup;
    uint32_t stamp = modified ? e->modified : e->accessed;
    if (stamp)
        date = [NSDateFormatter localizedStringFromDate:[NSDate dateWithTimeIntervalSince1970:stamp]
                                              dateStyle:NSDateFormatterMediumStyle
                                              timeStyle:NSDateFormatterShortStyle];
    return
        [NSString stringWithFormat:@"%@\n%@ on disk · %@ logical%@ · %@\n%@ %@", native(pathOf(*snapshot, *d, e)),
                                   sizeText(snapshot->sizeOf(*e, Measure::Allocated)),
                                   sizeText(snapshot->sizeOf(*e, Measure::Logical)),
                                   d->isOffline(*e) ? @" (cloud only)"
                                   : e->linked      ? @" (shared hard link)"
                                                    : @"",
                                   native(overlayHint(*d, *e, mode, colorTime, folder)),
                                   modified ? (e->folder ? @"Latest file change:" : @"Modified:")
                                            : (e->folder ? @"Latest file access:" : @"Last access:"),
                                   date];
}
- (void)activateRow:(id)sender {
    if (self.moving) return;
    if (highlight) {
        [self remember];
        self.panels.selectedSegment = int(Panel::Largest);
        self.search.stringValue = native(listing.drill(*highlight));
        [self panelChanged:nil];
    } else if (selection && selection->folder)
        [self enter:sender];
    else if (selection && owner != folder)
        [self showContainer:sender];
    else if (selection)
        [self reveal:sender];
}
- (History)locationState {
    return {ViewState(*snapshot, *folder, {owner, selection}), self.search.stringValue,
            self.panels.selectedSegment};
}
- (void)remember {
    if (_back.size() == 128) _back.erase(_back.begin());
    _back.push_back([self locationState]);
    _forward.clear();
}
- (void)navigate:(const Directory *)d {
    if (!d || !folder || self.moving) return;
    if (folder != d || self.search.stringValue.length || self.panels.selectedSegment) [self remember];
    [self.map fitMap];
    folder = d;
    self.search.stringValue = @"";
    self.panels.selectedSegment = 0;
    [self showFolder];
}
- (void)visit:(const History &)target {
    [self.map fitMap];
    folder = target.view.folder(*snapshot);
    self.search.stringValue = target.query;
    self.panels.selectedSegment = target.panel;
    [self showFolder];
    auto item = target.view.selection(*snapshot);
    if (item.entry) [self selectOwner:item.owner entry:item.entry];
}
- (void)back:(id)sender {
    if (![self enabled:@selector(back:)]) return;
    _forward.push_back([self locationState]);
    auto target = std::move(_back.back());
    _back.pop_back();
    [self visit:target];
}
- (void)forward:(id)sender {
    if (![self enabled:@selector(forward:)]) return;
    _back.push_back([self locationState]);
    auto target = std::move(_forward.back());
    _forward.pop_back();
    [self visit:target];
}
- (void)root:(id)sender {
    if (snapshot) [self navigate:&snapshot->root];
}
- (void)showContainer:(id)sender {
    auto *e = selection;
    if (!e || self.moving) return;
    [self navigate:owner];
    [self selectOwner:folder entry:e];
}
- (void)enter:(id)sender {
    if (selection && selection->folder) [self navigate:selection->folder.get()];
}
- (void)up:(id)sender {
    if (self.moving || !folder || !folder->parent) return;
    auto *child = folder;
    [self navigate:folder->parent];
    for (const auto &e : folder->items)
        if (e.folder.get() == child) {
            [self selectOwner:folder entry:&e];
            break;
        }
}
- (void)resolveLocation:(BOOL)selected openingPreview:(BOOL)opening action:(void (^)(NSURL *))action {
    if (!folder || !snapshot || self.moving || self.detached || (selected && (!owner || !selection))) return;
    ViewState state(*snapshot, *folder, {owner, selected ? selection : nullptr});
    NSUInteger generation = _selectionGeneration;
    NSURL *url = [NSURL
        fileURLWithPath:native(pathOf(*snapshot, selected ? *owner : *folder, selected ? selection : nullptr))
            isDirectory:!selected || selection->folder != nullptr];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LocalIO local;
        bool matches = selected ? state.matchesSelection() : state.matchesFolder();
        NSURL *verified = matches ? finderLocation(url, fileIdentity(url)) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_selectionGeneration) return;
            if (opening) self->_openingPreview = NO;
            if (self.moving || self.detached || !self.window.isVisible || self.window.attachedSheet) return;
            if (verified) {
                action(verified);
                return;
            }
            [self closePreview];
            [self error:selected ? @"The item changed since the scan. Rescan to update the list."
                                 : @"This folder changed since the scan. Rescan to update the map."];
        });
    });
}
- (void)resolveSelection:(void (^)(NSURL *))action {
    [self resolveLocation:YES openingPreview:NO action:action];
}
- (void)closePreview {
    ++_selectionGeneration;
    _openingPreview = NO;
    self.window.previewURL = nil;
    if (QLPreviewPanel.sharedPreviewPanelExists && QLPreviewPanel.sharedPreviewPanel.dataSource == self.window)
        [QLPreviewPanel.sharedPreviewPanel orderOut:nil];
}
- (void)updatePreview {
    ++_selectionGeneration;
    _openingPreview = NO;
    if (!self.window.previewURL) return;
    QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanel;
    if (![self enabled:@selector(preview:)] || !panel.isVisible || panel.dataSource != self.window) {
        [self closePreview];
        return;
    }
    [self resolveSelection:^(NSURL *url) {
        if (!panel.isVisible || !self.window.previewURL) return;
        self.window.previewURL = url;
        [panel reloadData];
    }];
}
- (void)preview:(id)sender {
    if (![self enabled:@selector(preview:)]) return;
    QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanelExists ? QLPreviewPanel.sharedPreviewPanel : nil;
    if (_openingPreview || (panel.isVisible && panel.dataSource == self.window)) {
        [self closePreview];
        return;
    }
    _openingPreview = YES;
    [self resolveLocation:YES
           openingPreview:YES
                   action:^(NSURL *url) {
                       if (NSApp.keyWindow != self.window) return;
                       QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanel;
                       self.window.previewURL = url;
                       [panel makeKeyAndOrderFront:nil];
                       [panel reloadData];
                   }];
}
- (void)reveal:(id)sender {
    if (![self enabled:@selector(reveal:)]) return;
    [self record:@"reveal" detail:@""];
    [self resolveLocation:selection != nullptr
           openingPreview:NO
                   action:^(NSURL *url) {
                       [desktop() activateFileViewerSelectingURLs:@[ url ]];
                   }];
}
- (void)duplicates:(id)sender {
    if (![self enabled:@selector(duplicates:)]) return;
    [self reviewDuplicates:selection && selection->folder ? selection->folder.get() : folder];
}
- (void)copyPath:(id)sender {
    if (![self enabled:@selector(copyPath:)]) return;
    copyText(native(pathOf(*snapshot, owner ? *owner : *folder, selection)));
    [self record:@"copy-path" detail:@""];
}
- (void)copySelection:(id)sender {
    if (highlight)
        copyText([NSString stringWithFormat:@"%@\t%llu\t%llu", native(highlight->suffix),
                                            (unsigned long long)highlight->count,
                                            (unsigned long long)highlight->bytes]);
    else
        [self copyPath:nil];
}
- (NSMenu *)contextMenu {
    NSMenu *menu = [NSMenu new];
    auto add = ^(NSString *name, NSString *icon, SEL action) {
        if ([self enabled:action]) addAction(menu, name, icon, action, self);
    };
    if (!folder) {
        if (_progress)
            add(@"Stop Scan", @"stop.circle", @selector(stop:));
        else {
            add(@"Scan Folder…", @"folder.badge.plus", @selector(pick:));
            add(@"Scan Home Folder", @"house", @selector(home:));
            add(@"Scan Startup Disk", @"internaldrive", @selector(disk:));
        }
        return menu;
    }
    if (highlight) {
        add(@"Show Files of This Type", @"doc.text.magnifyingglass", @selector(activateRow:));
        add(@"Copy Extension, Count and Bytes", @"doc.on.doc", @selector(copySelection:));
        return menu;
    }
    add(@"Explore Folder", @"folder", @selector(enter:));
    add(@"Show Containing Folder in Map", @"arrow.up", @selector(showContainer:));
    add(@"Zoom to Selection", @"plus.magnifyingglass", @selector(zoomSelection:));
    add(@"Fit Map", @"arrow.down.right.and.arrow.up.left", @selector(fitMap:));
    if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
    add(@"Storage Details", @"info.circle", @selector(getInfo:));
    add(@"Quick Look", @"eye", @selector(preview:));
    add(@"Reveal in Finder", @"finder", @selector(reveal:));
    add(@"Copy Path", @"doc.on.doc", @selector(copyPath:));
    if (!selection || selection->folder) add(@"Find Duplicates…", @"doc.on.doc", @selector(duplicates:));
    [menu addItem:NSMenuItem.separatorItem];
    NSMenu *map = selection ? [NSMenu new] : menu;
    addSubmenu(map, @"Color By", @"paintpalette", self.overlays.copy);
    addSubmenu(map, @"Measure By", @"ruler", self.measureMenu);
    addSubmenu(map, @"Filters", @"line.3.horizontal.decrease.circle", self.filterMenu);
    if (selection) addSubmenu(menu, @"Disk Map", @"square.grid.3x3", map);
    if (_report)
        add(@"Stop Report", @"stop.circle", @selector(stop:));
    else if (!selection) {
        add(@"Export Disk Usage…", @"square.and.arrow.up", @selector(exportUsage:));
        add(@"Compare with Report…", @"chart.bar", @selector(compareUsage:));
        add(@"Rescan", @"arrow.clockwise", @selector(refresh:));
    }
    if ([self enabled:@selector(trash:)]) {
        [menu addItem:NSMenuItem.separatorItem];
        add(@"Move to Trash…", @"trash", @selector(trash:));
    }
    return menu;
}
@end
