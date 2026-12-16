#import "storage/analyzer_private.hpp"
#import "browser/context.hpp"
#import "browser/info.hpp"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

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
    }
    self.location.toolTip = self.location.stringValue;
    self.detail.toolTip = @(palette(mode).help);
}
- (void)selectOwner:(const Directory *)d entry:(const Entry *)e {
    if (highlight)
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
    if (self.window.firstResponder == self.map)
        NSAccessibilityPostNotification(self.map, NSAccessibilityValueChangedNotification);
    [self.window.toolbar validateVisibleItems];
}
- (NSString *)tip:(const Directory *)d entry:(const Entry *)e {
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
                                   e->linked ? @" (shared hard link)" : @"",
                                   native(overlayHint(*d, *e, mode, colorTime, folder)),
                                   modified ? (e->folder ? @"Latest file change:" : @"Modified:")
                                            : (e->folder ? @"Latest file access:" : @"Last access:"),
                                   date];
}
- (void)activateRow:(id)sender {
    if (self.moving) return;
    if (highlight) {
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
- (void)visit:(const Directory *)d {
    [self.map fitMap];
    folder = d;
    self.search.stringValue = @"";
    self.panels.selectedSegment = 0;
    [self showFolder];
}
- (void)navigate:(const Directory *)d {
    if (!d || self.moving) return;
    if (folder != d) {
        _back.push_back(folder);
        _forward.clear();
    }
    [self visit:d];
}
- (void)back:(id)sender {
    if (self.moving || _back.empty()) return;
    _forward.push_back(folder);
    auto *target = _back.back();
    _back.pop_back();
    [self visit:target];
}
- (void)forward:(id)sender {
    if (self.moving || _forward.empty()) return;
    _back.push_back(folder);
    auto *target = _forward.back();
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
- (SPNode *)menuSelection {
    if (!selection || self.moving || self.detached) return nil;
    if (_selectionDetails) return _selectionDetails;
    // A just-clicked tile has no resource values yet. Its name and type are
    // sufficient to build the menu. Commands get a fresh, verified file.
    SPNode *node = [SPNode new];
    NSString *path = native(pathOf(*snapshot, *owner, selection));
    node.url = [NSURL fileURLWithPath:path isDirectory:!!selection->folder];
    node.name = leaf(node.url);
    node.folder = !!selection->folder;
    if (node.folder && node.name.pathExtension.length) {
        UTType *type = [UTType typeWithFilenameExtension:node.name.pathExtension conformingToType:UTTypeDirectory];
        node.package = [type conformsToType:UTTypePackage];
        node.folder = !node.package;
    }
    node.link = node.alias = !selection->folder && !selection->regular;
    NSDictionary *volume = volumeContaining(self.browser.volumes, path);
    node.readOnly = [volume[@"readOnly"] boolValue];
    node.remote = [volume[@"remote"] boolValue] || (!volume && [path hasPrefix:@"/Volumes/"]);
    return node;
}
- (void)resolveSelection:(void (^)(SPNode *))action {
    if (!selection || !owner || !snapshot || self.moving || self.detached) return;
    // Never keep a pointer into a scan across a reindex or measurement change.
    ViewState state(*snapshot, snapshot->root, {owner, selection});
    NSUInteger generation = _selectionGeneration;
    NSURL *url = [NSURL fileURLWithPath:native(pathOf(*snapshot, *owner, selection))
                            isDirectory:!!selection->folder];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        SPNode *node = [SPNode read:url];
        if (node && (!state.matchesSelection() || ![node.identity isEqual:fileIdentity(url)])) node = nil;
        if (node) node.url = browserLocation(url, node.identity);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_selectionGeneration || self.moving || !self->selection) return;
            self->_selectionDetails = node;
            if (!action || self.window.attachedSheet) return;
            if (node)
                action(node);
            else {
                if (self.window.previewURL) {
                    self.window.previewURL = nil;
                    if (QLPreviewPanel.sharedPreviewPanelExists &&
                        QLPreviewPanel.sharedPreviewPanel.dataSource == self.window)
                        [QLPreviewPanel.sharedPreviewPanel orderOut:nil];
                }
                [self error:@"The item changed since the scan. Rescan to update the list."];
            }
        });
    });
}
- (void)updatePreview {
    NSUInteger generation = ++_selectionGeneration;
    _selectionDetails = nil;
    if (!self.window.previewURL) {
        if (selection && self.browser)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                if (self->_selectionGeneration == generation && !self->_selectionDetails)
                    [self resolveSelection:nil];
            });
        return;
    }
    QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanel;
    if (!selection || !panel.isVisible) {
        self.window.previewURL = nil;
        if (panel.isVisible) [panel orderOut:nil];
        return;
    }
    [self resolveSelection:^(SPNode *item) {
        if (!panel.isVisible || !self.window.previewURL) return;
        self.window.previewURL = item.url;
        [panel reloadData];
    }];
}
- (void)preview:(id)sender {
    QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanel;
    if (panel.isVisible) {
        self.window.previewURL = nil;
        [panel orderOut:nil];
        return;
    }
    [self resolveSelection:^(SPNode *item) {
        self.window.previewURL = item.url;
        [panel makeKeyAndOrderFront:nil];
        [panel reloadData];
    }];
}
- (void)reveal:(id)sender {
    if (!folder || !self.browseItem || self.detached) return;
    [self record:@"reveal" detail:@""];
    if (selection)
        [self resolveSelection:^(SPNode *node) {
            self.browseItem(node.url.URLByDeletingLastPathComponent, node);
        }];
    else
        self.browseItem(self.window.representedURL, nil);
}
- (void)getInfo:(id)sender {
    if (![self enabled:@selector(getInfo:)]) return;
    if (selection)
        [self resolveSelection:^(SPNode *node) {
            [self.browser showInfo:@[ node ] directory:self.window.representedURL inWindow:self.window];
        }];
    else
        [self.browser showInfo:@[] directory:self.window.representedURL inWindow:self.window];
}
- (void)duplicates:(id)sender {
    if (![self enabled:@selector(duplicates:)]) return;
    if (selection && selection->folder)
        [self resolveSelection:^(SPNode *node) {
            self.findDuplicates(node.url);
        }];
    else
        self.findDuplicates(self.window.representedURL);
}
- (void)copyPath:(id)sender {
    if (!folder) return;
    NSPasteboard *pb = NSPasteboard.generalPasteboard;
    [pb clearContents];
    NSString *path = native(pathOf(*snapshot, owner ? *owner : *folder, selection));
    [pb setString:path forType:NSPasteboardTypeString];
    [self record:@"copy-path" detail:@""];
}
- (SPNode *)fileForOwner:(const Directory *)directory entry:(const Entry *)entry {
    if (!snapshot || !directory || !entry || self.moving || self.detached) return nil;
    NSString *path = native(pathOf(*snapshot, *directory, entry));
    NSURL *url = [NSURL fileURLWithPath:path isDirectory:!!entry->folder];
    SPNode *node = [SPNode read:url];
    if (!node || !stillMatches(*snapshot, *directory, *entry)) return nil;
    node.url = browserLocation(url, node.identity);
    return node;
}
- (void)copySelection:(id)sender {
    if (highlight)
        [self copySummary:nil];
    else if (self.browser)
        [self resolveSelection:^(SPNode *node) {
            writeClipboard(@"copy", @[ node ], nil);
        }];
}
- (void)copySummary:(id)sender {
    if (!highlight) return;
    NSString *value =
        [NSString stringWithFormat:@"%@\t%llu\t%llu", native(highlight->suffix),
                                   (unsigned long long)highlight->count, (unsigned long long)highlight->bytes];
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:value forType:NSPasteboardTypeString];
}
- (NSMenu *)contextMenu {
    NSMenu *menu = [NSMenu new];
    if (self.detached) {
        addAction(menu, @"pick", @"Open Folder…", @"folder.badge.plus", @selector(pick:), self);
        if (folder) addAction(menu, @"path", @"Copy Path", @"doc.on.doc", @selector(copyPath:), self);
        return menu;
    }
    if (highlight) {
        addAction(menu, @"drill", @"Show Files of This Type", @"doc.text.magnifyingglass", @selector(activateRow:),
                  self);
        addAction(menu, @"summary", @"Copy Extension, Count and Bytes", @"doc.on.doc", @selector(copySummary:),
                  self);
        return menu;
    }
    if (selection && self.browser) {
        SPNode *node = [self menuSelection];
        if (node) {
            SPFileContext *context = [SPFileContext items:@[ node ]
                                                directory:node.url.URLByDeletingLastPathComponent
                                                     pane:nil];
            context.analyzer = self;
            __weak SPAnalyzer *weak = self;
            NSUInteger generation = _selectionGeneration;
            context.checkTarget = ^BOOL {
                SPAnalyzer *app = weak;
                if (!app || app.moving || app.window.attachedSheet) return NO;
                if (generation != app->_selectionGeneration || !app->selection) {
                    [app error:@"The selection changed. Select the item again or rescan."];
                    return NO;
                }
                return YES;
            };
            menu = context.menu;
        } else {
            menu.autoenablesItems = NO;
            addAction(menu, nil, @"Item Unavailable", @"exclamationmark.triangle", nil, nil).enabled = NO;
            addAction(menu, @"refresh", @"Rescan", @"arrow.clockwise", @selector(refresh:), self).enabled =
                [self enabled:@selector(refresh:)];
            return menu;
        }
    } else if (selection) {
        addAction(menu, @"quick", @"Quick Look", @"eye", @selector(preview:), self);
        addAction(menu, @"container", @"Show in Spiral", @"folder", @selector(reveal:), self);
        addAction(menu, @"path", @"Copy Path", @"doc.on.doc", @selector(copyPath:), self);
        if (self.canTrashSelection) {
            [menu addItem:NSMenuItem.separatorItem];
            addAction(menu, @"trash", @"Move to Trash…", @"trash", @selector(trash:), self);
        }
    }
    NSMenu *map = selection ? [NSMenu new] : menu;
    if ([self enabled:@selector(enter:)])
        addAction(map, @"enter", @"Open Folder in Map", @"folder", @selector(enter:), self);
    if ([self enabled:@selector(zoomSelection:)])
        addAction(map, @"zoomSelection", @"Zoom to Selection", @"plus.magnifyingglass", @selector(zoomSelection:),
                  self);
    if ([self enabled:@selector(showContainer:)])
        addAction(map, @"showContainer", @"Show Containing Folder in Map", @"arrow.up", @selector(showContainer:),
                  self);
    if ([self enabled:@selector(fitMap:)])
        addAction(map, @"fit", @"Fit Map", @"arrow.down.right.and.arrow.up.left", @selector(fitMap:), self);
    if (map.numberOfItems) [map addItem:NSMenuItem.separatorItem];
    addSubmenu(map, @"Color By", @"paintpalette", self.overlays.copy);
    addSubmenu(map, @"Measure By", @"ruler", self.measureMenu);
    if (folder) {
        addSubmenu(map, @"Filters", @"line.3.horizontal.decrease.circle", self.filterMenu);
        if (!selection) {
            if (self.browser)
                addAction(map, @"info", @"Get Info", @"info.circle", @selector(getInfo:), self).keyEquivalent =
                    @"i";
            addAction(map, @"reveal", @"Show in Spiral", @"folder", @selector(reveal:), self);
            addAction(map, @"path", @"Copy Path", @"doc.on.doc", @selector(copyPath:), self);
            if (self.findDuplicates)
                addAction(map, @"duplicates", @"Find Duplicates…", @"doc.on.doc", @selector(duplicates:), self);
        }
        addAction(map, @"refresh", @"Rescan", @"arrow.clockwise", @selector(refresh:), self);
        if (_report)
            addAction(map, @"stopReport", @"Stop Report", @"stop.circle", @selector(stop:), self);
        else {
            NSMenu *reports = [NSMenu new];
            addAction(reports, @"exportUsage", @"Export Disk Usage…", @"square.and.arrow.up",
                      @selector(exportUsage:), self);
            if (self.browser)
                addAction(reports, @"compareUsage", @"Compare with Report…", @"chart.bar",
                          @selector(compareUsage:), self);
            addSubmenu(map, @"Reports", @"chart.bar.doc.horizontal", reports);
        }
    } else if (_progress)
        addAction(map, @"stop", @"Stop Scan", @"stop.circle", @selector(stop:), self);
    else
        addAction(map, @"pick", @"Open Folder…", @"folder.badge.plus", @selector(pick:), self);
    if (selection) addSubmenu(menu, @"Disk Map", @"square.grid.3x3", map);
    return menu;
}
@end
