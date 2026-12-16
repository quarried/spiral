#import "browser/context.hpp"
#import "storage/analyzer.hpp"
#import "browser/info.hpp"
#import "browser/archives.hpp"
#import "browser/linked.hpp"

void setPreference(NSString *key, id value) {
    [prefs() setObject:value forKey:key];
    if ([key isEqual:@"Appearance"]) [spiralApp() applyAppearance];
    for (SPWorkspace *window in spiralApp().windows) {
        if ([key isEqual:@"Sidebar"]) window.side.collapsed = ![value boolValue];
        if ([key isEqual:@"Inspector"]) window.info.collapsed = ![value boolValue];
        window.panes.splitView.vertical = ![prefs() boolForKey:@"VerticalSplit"];
        for (SPPane *pane in window.right ? @[ window.left, window.right ] : @[ window.left ]) {
            if ([key isEqual:@"AdaptiveColumns"]) [pane adaptColumns];
            if ([key isEqual:@"IconSize"]) pane.iconSize = [value doubleValue];
            if ([key isEqual:@"Density"]) pane.density = [value integerValue];
            if ([key isEqual:@"Hidden"]) pane.hidden = [value boolValue];
            if ([key isEqual:@"Recursive"]) pane.recursive = [value boolValue];
            if ([key isEqual:@"Hidden"])
                [pane reload];
            else if ([key isEqual:@"Recursive"] || [key isEqual:@"FoldersFirst"])
                [pane refilter];
            else if ([@[
                         @"Stripes", @"Density", @"IconSize", @"Thumbnails", @"NetworkThumbnails", @"PathBar",
                         @"StatusBar"
                     ] containsObject:key])
                [pane style];
        }
        [window reloadPlaces];
        [window sync];
    }
}
@implementation SPWorkspace (Commands)
- (NSMenu *)context {
    return [SPFileContext selection:self.active].menu;
}
- (void)tagItems:(NSArray<SPNode *> *)items tag:(NSString *)tag remove:(BOOL)remove {
    SPApplication *app = spiralApp();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray *changes = [NSMutableArray arrayWithCapacity:items.count];
        for (SPNode *node in items) {
            SPChange *change = [SPChange action:SPTags node:node to:nil];
            if (remove)
                change.removeTag = tag;
            else
                change.addTag = tag;
            [changes addObject:change];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [app submit:changes title:@"Tag"];
        });
    });
}
- (void)compareFolders {
    SPPane *left = self.left, *right = self.right;
    if (left.loading || right.loading || left.query.length || right.query.length || left.listing.problem ||
        right.listing.problem || left.listing.skipped || right.listing.skipped || left.hidden != right.hidden) {
        [self alert:@"Choose two readable folders"
             detail:@"Clear both searches, match hidden file settings and wait for both folders to load without "
                    @"unread items."];
        return;
    }
    NSMutableDictionary *others = [NSMutableDictionary new];
    for (SPNode *n in right.listing.items) others[n.name] = n;
    NSMutableArray *a = [NSMutableArray new], *b = [NSMutableArray new];
    NSUInteger different = 0;
    for (SPNode *n in left.listing.items) {
        SPNode *other = others[n.name];
        if (!other)
            [a addObject:n.url.path];
        else if (n.folder != other.folder || n.link != other.link || ![n.size isEqual:other.size] ||
                 ![n.modified isEqual:other.modified]) {
            [a addObject:n.url.path];
            [b addObject:other.url.path];
            different++;
        }
        [others removeObjectForKey:n.name];
    }
    [b addObjectsFromArray:pathsOf(others.allValues)];
    [left selectPaths:a];
    [right selectPaths:b];
    [self alert:@"Folder Comparison"
         detail:[NSString stringWithFormat:@"%@ only in the first pane  ·  %@ only in the second  ·  %@ "
                                           @"changed\n\nDifferences are selected. Compared immediate names, type, "
                                           @"size and modification date. Contents weren’t read.",
                                           number(a.count - different), number(b.count - different),
                                           number(different)]];
}
- (void)run:(NSString *)key {
    if (!enabledCommand(key, self)) {
        NSBeep();
        return;
    }
    [self run:key context:[SPFileContext selection:self.active]];
}
- (void)run:(NSString *)key context:(SPFileContext *)context {
    SPApplication *app = spiralApp();
    SPPane *p = context.pane ?: self.active;
    NSArray<SPNode *> *items = context.items;
    SPNode *one = items.firstObject;
    NSURL *target = context.target;
    NSDictionary *places = @{
        @"home" : @"~",
        @"desktop" : @"~/Desktop",
        @"docs" : @"~/Documents",
        @"downloads" : @"~/Downloads",
        @"applications" : @"/Applications",
        @"library" : @"~/Library",
        @"root" : @"/",
        @"bin" : @"~/.Trash"
    };
    if ([key isEqual:@"pinTab"]) {
        self.pinned = !self.pinned;
        [self sync];
    } else if ([key isEqual:@"history"]) {
        NSMenu *menu = p.historyMenu;
        [menu popUpMenuPositioningItem:[menu itemWithTag:0] atLocation:NSEvent.mouseLocation inView:nil];
    } else if ([key isEqual:@"renameTab"]) {
        [self prompt:@"Tab Name"
               initial:self.tabName ?: self.window.title
                accept:@"Rename"
            completion:^(NSString *text) {
                self.tabName = text;
                [self sync];
            }];
    } else if ([key isEqual:@"remember"] || [key isEqual:@"forget"]) {
        NSMutableDictionary *views =
            [[prefs() dictionaryForKey:@"FolderViews"] mutableCopy] ?: [NSMutableDictionary new];
        if ([key isEqual:@"forget"])
            [views removeObjectForKey:p.url.path];
        else {
            NSDictionary *state = p.state;
            views[p.url.path] = @{
                @"view" : state[@"view"],
                @"sort" : state[@"sort"],
                @"ascending" : state[@"ascending"],
                @"density" : state[@"density"],
                @"zoom" : state[@"zoom"],
                @"columns" : p.visibleColumns.allObjects,
                @"pinnedColumns" : p.pinnedColumns.allObjects,
                @"hidden" : state[@"hidden"]
            };
        }
        [prefs() setObject:views forKey:@"FolderViews"];
    } else if ([key isEqual:@"copyTo"] || [key isEqual:@"moveTo"]) {
        NSOpenPanel *panel = NSOpenPanel.openPanel;
        BOOL move = [key isEqual:@"moveTo"];
        panel.canChooseFiles = NO;
        panel.canChooseDirectories = YES;
        panel.canCreateDirectories = YES;
        panel.showsHiddenFiles = p.hidden;
        panel.prompt = move ? @"Move" : @"Copy";
        [panel beginSheetModalForWindow:self.window
                      completionHandler:^(NSModalResponse r) {
                          if (r == NSModalResponseOK) [self transfer:items to:panel.URL move:move];
                      }];
    } else if (places[key])
        [p go:directoryURL([places[key] stringByExpandingTildeInPath])];
    else if ([key isEqual:@"back"] || [key isEqual:@"forward"])
        [p step:[key isEqual:@"back"]];
    else if ([key isEqual:@"up"])
        [p visit:p.url.URLByDeletingLastPathComponent query:@"" recursive:p.recursive select:@[ p.url.path ]];
    else if ([key isEqual:@"finder"])
        [desktop()
            activateFileViewerSelectingURLs:items.count ? [items valueForKey:@"url"] : @[ context.directory ]];
    else if ([key isEqual:@"container"]) {
        [p revealItem:one];
        [p focus];
    } else if ([key isEqual:@"contents"])
        [p go:one.url];
    else if ([key isEqual:@"original"]) {
        NSError *error;
        NSURL *url = [NSURL URLByResolvingAliasFileAtURL:one.url
                                                 options:NSURLBookmarkResolutionWithoutUI
                                                   error:&error];
        if (url)
            [p visit:url.URLByDeletingLastPathComponent query:@"" recursive:p.recursive select:@[ url.path ]];
        else
            [self alert:@"Original Unavailable" detail:error.localizedDescription];
    } else if ([key isEqual:@"go"]) {
        [self goToFolder:nil];
    } else if ([key isEqual:@"location"]) {
        [self editLocation:p fromView:nil];
    } else if ([key isEqual:@"connect"]) {
        [self connectServer:nil];
    } else if ([key isEqual:@"eject"]) {
        [app ejectVolume:volumeContaining(app.volumes, p.url.path) host:self];
    } else if ([key isEqual:@"serverPath"]) {
        [self copyServerLocations:items.count ? pathsOf(items) : @[ context.directory.path ]];
    } else if ([key isEqual:@"open"] || [key isEqual:@"down"] || [key isEqual:@"openTab"] ||
               [key isEqual:@"openWindow"] || [key isEqual:@"openOther"]) {
        if (items.count > 24) {
            [self alert:@"Select fewer items" detail:@"Open up to 24 items at once."];
            return;
        }
        NSMutableArray *documents = [NSMutableArray new];
        for (SPNode *n in items) {
            SPNode *document = n;
            NSURL *url = n.url;
            if (n.alias) {
                url = [NSURL URLByResolvingAliasFileAtURL:n.url
                                                  options:NSURLBookmarkResolutionWithoutUI
                                                    error:nil];
                document = url ? [SPNode read:url] : nil;
                if (!document) {
                    [self alert:@"Original Unavailable" detail:n.url.path];
                    continue;
                }
            }
            if (document.folder) {
                if ([key isEqual:@"openOther"]) {
                    if (!self.right) [self toggleSplit];
                    [self.other go:url];
                    [self.other focus];
                } else if ([key isEqual:@"openWindow"])
                    [app open:url tab:NO state:nil];
                else if (items.count > 1 || [key isEqual:@"openTab"])
                    [app open:url tab:YES state:nil];
                else {
                    [p go:url];
                    [p focus];
                }
            } else
                [documents addObject:document];
        }
        [self openDocuments:documents];
    } else if ([key isEqual:@"openSystem"]) {
        [self openFiles:[items valueForKey:@"url"] using:nil];
    } else if (commandIn(key, {@"openWith", @"editor", @"manager", @"terminal"})) {
        [self openWithTool:key context:context];
    } else if ([key isEqual:@"convert"]) {
        [self convertImages:items];
    } else if ([key isEqual:@"createPDF"]) {
        [self createPDF:items];
    } else if ([key isEqual:@"zip"]) {
        [self compressItems:topLevelItems(items)];
    } else if ([key isEqual:@"archiveView"]) {
        [self browseArchive:one];
    } else if ([key isEqual:@"extract"] || [key isEqual:@"extractTo"]) {
        [self extractItems:items chooseFolder:[key isEqual:@"extractTo"]];
    } else if ([key isEqual:@"quick"])
        [self previewItems:context.selection && [items isEqual:p.chosen] ? nil : items];
    else if ([key isEqual:@"info"])
        [app showInfo:items directory:context.directory inWindow:context.inspectionWindow ?: context.analyzer.window ?: self.window];
    else if ([key isEqual:@"share"]) {
        self.sharePicker = [[NSSharingServicePicker alloc] initWithItems:[items valueForKey:@"url"]];
        [self.sharePicker showRelativeToRect:p.body.bounds ofView:p.body preferredEdge:NSRectEdgeMaxY];
    } else if ([key isEqual:@"duplicates"])
        [app reviewDuplicates:target hidden:p.hidden parent:self.window];
    else if ([key isEqual:@"checksum"])
        [self copyChecksums:items];
    else if ([key isEqual:@"scan"])
        [app scan:target];
    else if ([key isEqual:@"refresh"])
        [p reload];
    else if ([key isEqual:@"sidebar"])
        self.side.collapsed = !self.side.collapsed;
    else if ([key isEqual:@"inspector"]) {
        self.info.collapsed = !self.info.collapsed;
        [self sync];
    } else if ([key isEqual:@"split"])
        [self toggleSplit];
    else if ([key isEqual:@"swap"])
        [self.other focus];
    else if ([key isEqual:@"linked"]) {
        self.linked =
            self.linked ? nil : [[SPPaneLink alloc] initWithRoots:@[ self.left.url.path, self.right.url.path ]];
        [self sync];
    } else if ([key isEqual:@"mirror"]) {
        self.linked = nil;
        [self.other go:p.url];
    } else if ([key isEqual:@"compare"])
        [self compareFolders];
    else if ([key isEqual:@"compareTree"])
        [self compareTree:context];
    else if ([key isEqual:@"spotlight"]) {
        [self prompt:@"Search This Mac"
               initial:@""
                accept:@"Find"
            completion:^(NSString *text) {
                if (text.length) [p filter:[@"mac:" stringByAppendingString:text]];
            }];
    } else if ([key isEqual:@"find"]) {
        if (![self.window.toolbar.items valueForKey:@"itemIdentifier"] ||
            ![[self.window.toolbar.items valueForKey:@"itemIdentifier"] containsObject:@"find"] ||
            !self.window.toolbar.visible) {
            [self prompt:@"Find in Folder"
                   initial:p.query
                    accept:@"Find"
                completion:^(NSString *text) {
                    [p filter:text];
                }];
        } else {
            for (NSToolbarItem *item in self.window.toolbar.items)
                if ([item isKindOfClass:NSSearchToolbarItem.class])
                    [(NSSearchToolbarItem *)item beginSearchInteraction];
            [self.window makeFirstResponder:self.search];
            [self.search selectText:nil];
        }
    } else if ([key isEqual:@"hidden"]) {
        p.hidden = !p.hidden;
        [p reload];
        [self sync];
    } else if ([key isEqual:@"recursive"]) {
        p.recursive = !p.recursive;
        [p refilter];
        [self sync];
    } else if ([key isEqual:@"first"])
        setPreference(@"FoldersFirst", @(![prefs() boolForKey:@"FoldersFirst"]));
    else if ([key isEqual:@"reverse"]) {
        p.ascending = !p.ascending;
        [p refilter];
    } else if ([key hasPrefix:@"sort-"]) {
        p.sortKey = [key substringFromIndex:5];
        p.ascending = [@[ @"name", @"kind" ] containsObject:p.sortKey];
        [p refilter];
    } else if ([key hasPrefix:@"column-"]) {
        NSString *field = [key substringFromIndex:7];
        NSTableColumn *column = [p.list tableColumnWithIdentifier:field];
        if (column.hidden) {
            [p.visibleColumns addObject:field];
            [p.pinnedColumns addObject:field];
        } else {
            [p.visibleColumns removeObject:field];
            [p.pinnedColumns removeObject:field];
        }
        [prefs() setBool:[p.visibleColumns containsObject:field]
                  forKey:[@"Column-" stringByAppendingString:field]];
        [p adaptColumns];
    } else if ([key hasPrefix:@"view"]) {
        p.mode = [[key substringFromIndex:4] integerValue];
        [p style];
        [p focus];
    } else if ([key isEqual:@"larger"] || [key isEqual:@"smaller"]) {
        [p zoom:[key isEqual:@"larger"] ? 1 : -1];
    } else if ([key isEqual:@"actualSize"]) {
        [p fitZoom];
    } else if ([key isEqual:@"pattern"]) {
        [self prompt:@"Select Matching Names"
               initial:@"*.pdf"
                accept:@"Select"
            completion:^(NSString *pattern) {
                NSPredicate *match = [NSPredicate predicateWithFormat:@"name LIKE[cd] %@", pattern];
                [p selectPaths:pathsOf([p.visibleItems filteredArrayUsingPredicate:match])];
                [p focus];
            }];
    } else if ([key isEqual:@"all"] || [key isEqual:@"invert"]) {
        NSMutableOrderedSet *paths = [NSMutableOrderedSet orderedSetWithArray:pathsOf(p.visibleItems) ?: @[]];
        if ([key isEqual:@"invert"]) [paths removeObjectsInArray:pathsOf(items)];
        [p selectPaths:paths.array];
    } else if ([key isEqual:@"saveSearch"]) {
        [self prompt:@"Save Search in Sidebar"
               initial:p.query
                accept:@"Save"
            completion:^(NSString *text) {
                if (!text.length) return;
                NSMutableArray *values = [[prefs() arrayForKey:@"Searches"] mutableCopy] ?: [NSMutableArray new];
                [values addObject:@{
                    @"title" : text,
                    @"path" : p.url.path,
                    @"query" : p.query,
                    @"recursive" : @(p.recursive)
                }];
                [prefs() setObject:values forKey:@"Searches"];
                [app reloadSidebars];
            }];
    } else if ([key isEqual:@"favorite"]) {
        [self addFavorites:items.count ? pathsOf(items) : @[ target.path ] at:NSNotFound];
    } else
        [self manage:key context:context];
}
@end
