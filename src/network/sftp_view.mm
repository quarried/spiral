#import "files/match.hpp"
#import "browser/forms.hpp"
#import "network/sftp_view.hpp"
#import "browser/artwork.hpp"
#import "browser/utility.hpp"
#import "app/shortcuts.hpp"

static NSURL *serverURL(SPSFTP *session, NSString *path) {
    NSURLComponents *parts = [NSURLComponents componentsWithURL:session.address resolvingAgainstBaseURL:NO];
    parts.path = path ?: @"";
    return parts.URL;
}

static NSString *modifiedDate(SPServerItem *item) {
    return item.hasDate ? dateText([NSDate dateWithTimeIntervalSince1970:item.modified]) : @"—";
}

static BOOL transferable(SPServerItem *item) {
    return item.folder || (item.regular && item.hasSize);
}

@interface SPServerInfo : SPUtilityController
@end
@implementation SPServerInfo
@end

@interface SPServerBrowser
    : SPUtilityController <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@property SPSFTP *session;
@property NSOperationQueue *worker;
@property SPServerFolder *folder;
@property NSArray<SPServerItem *> *visible;
@property NSMutableArray<NSString *> *past, *future;
@property SPUtilityList *list;
@property NSSearchField *filter;
@property NSTextField *location, *status, *message;
@property NSButton *back, *forward, *up, *home, *refresh, *hidden, *favorite, *create, *download, *upload,
    *transfers;
@property NSProgressIndicator *spinner;
@property NSUInteger filterGeneration;
@property BOOL reloadPending;
- (void)navigate:(NSString *)path history:(NSInteger)history;
@end

@implementation SPServerBrowser
- (instancetype)initWithSession:(SPSFTP *)session {
    if (!(self = [super initWithTitle:session.address.host
                                 size:NSMakeSize(658, 440)
                              minimum:NSMakeSize(500, 246)]))
        return nil;
    self.session = session;
    self.worker = [NSOperationQueue new];
    self.worker.maxConcurrentOperationCount = 1;
    self.worker.qualityOfService = NSQualityOfServiceUserInitiated;
    self.past = [NSMutableArray new];
    self.future = [NSMutableArray new];
    self.window.subtitle = session.readOnly ? @"SFTP · Read Only" : @"SFTP";
    self.back = iconButton(@"chevron.left", @"Back (⌘[)", self, @selector(changeLocation:));
    self.forward = iconButton(@"chevron.right", @"Forward (⌘])", self, @selector(changeLocation:));
    self.up = iconButton(@"arrow.up", @"Enclosing folder (⌘↑)", self, @selector(changeLocation:));
    self.home = iconButton(@"house", @"Home folder on this server", self, @selector(changeLocation:));
    self.location = label(@"Connecting…", 13);
    self.location.delegate = self;
    NSClickGestureRecognizer *editPath =
        [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(editLocation:)];
    editPath.numberOfClicksRequired = 2;
    [self.location addGestureRecognizer:editPath];
    [self.location setAccessibilityLabel:@"Server folder path"];
    [self.location setAccessibilityHelp:commandHint(@"location", @"Edit the path on this server")];
    [self.location setContentHuggingPriority:180 forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.refresh = iconButton(@"arrow.clockwise", @"Reload (⌘R)", self, @selector(refresh:));
    self.favorite = iconButton(@"star", @"Save this folder to Favorites", self, @selector(bookmark:));
    self.hidden = iconButton(@"eye", @"Show hidden items (⇧⌘.)", self, @selector(toggleHidden:));
    self.filter = [NSSearchField new];
    self.filter.delegate = self;
    self.filter.placeholderString = @"Filter items";
    [self.filter.widthAnchor constraintEqualToConstant:150].active = YES;
    NSStackView *header = stack(
        @[
            self.back, self.forward, self.up, self.home, self.location, self.favorite, self.hidden, self.refresh,
            self.filter
        ],
        NO, 13);
    SPUtilityList *list = [SPUtilityList new];
    self.list = list;
    [list column:@"name" title:@"Name" width:290];
    [list column:@"modified" title:@"Date Modified" width:174];
    [list column:@"size" title:@"Size" width:95];
    for (NSTableColumn *column in list.tableColumns) {
        SEL compare =
            [column.identifier isEqual:@"name"] ? @selector(localizedStandardCompare:) : @selector(compare:);
        column.sortDescriptorPrototype = [NSSortDescriptor sortDescriptorWithKey:column.identifier
                                                                       ascending:YES
                                                                        selector:compare];
    }
    [list setAccessibilityLabel:@"Files on server"];
    list.dataSource = self;
    list.delegate = self;
    if (!session.readOnly) [list registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
    __weak SPServerBrowser *weak = self;
    list.selectionMenu = ^{
        return [weak menu];
    };
    list.copyRows = ^{
        [weak copyLocation:nil];
    };
    list.openRows = ^{
        [weak openSelection:nil];
    };
    list.previewRows = ^{
        [weak showInfo:nil];
    };
    list.keyHandler = ^BOOL(NSEvent *event) {
        return [weak handleKey:event];
    };
    NSView *center = [NSView new];
    pin(scroller(list), center);
    self.message = [NSTextField wrappingLabelWithString:@"Connecting…"];
    self.message.alignment = NSTextAlignmentCenter;
    self.message.textColor = NSColor.secondaryLabelColor;
    self.message.maximumNumberOfLines = 4;
    self.message.translatesAutoresizingMaskIntoConstraints = NO;
    [center addSubview:self.message];
    [NSLayoutConstraint activateConstraints:@[
        [self.message.centerXAnchor constraintEqualToAnchor:center.centerXAnchor],
        [self.message.centerYAnchor constraintEqualToAnchor:center.centerYAnchor],
        [self.message.widthAnchor constraintEqualToAnchor:center.widthAnchor constant:-40]
    ]];
    self.spinner = [NSProgressIndicator new];
    self.spinner.style = NSProgressIndicatorStyleSpinning;
    self.spinner.controlSize = NSControlSizeSmall;
    self.spinner.displayedWhenStopped = NO;
    self.status = label(@"", 11, YES);
    [self.status setContentHuggingPriority:180 forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.create = iconButton(@"folder.badge.plus", @"New folder on server (⇧⌘N)", self, @selector(editName:));
    self.upload = [NSButton buttonWithTitle:@"Upload…" target:self action:@selector(upload:)];
    self.upload.toolTip = @"Send files and folders here. Existing items are left in place.";
    self.download = [NSButton buttonWithTitle:@"Download…" target:self action:@selector(download:)];
    self.download.toolTip = @"Choose a destination or drag items to a local folder. Existing items are kept.";
    NSButton *transfers =
        iconButton(@"arrow.up.arrow.down.circle", @"Show transfers", self, @selector(transfers:));
    self.transfers = transfers;
    [self updateTransferButton];
    self.create.hidden = self.upload.hidden = session.readOnly;
    NSStackView *footer =
        stack(@[ self.spinner, self.status, transfers, self.create, self.upload, self.download ], NO, 10);
    NSStackView *box = stack(@[ header, center, footer ], YES, 10, 14);
    box.edgeInsets = NSEdgeInsetsMake(12, 14, 14, 14);
    pin(box, self.window.contentView);
    self.window.initialFirstResponder = list;
    return self;
}
- (void)windowWillClose:(NSNotification *)note {
    ++self.filterGeneration;
    [self.progress cancel];
    self.progress = nil;
    [self.worker cancelAllOperations];
    SPSFTP *session = self.session;
    [self.worker addOperationWithBlock:^{
        [session disconnect];
    }];
    [super windowWillClose:note];
}
- (NSArray<SPServerItem *> *)selection {
    return [self.visible objectsAtIndexes:self.list.selectedRowIndexes];
}
- (BOOL)canDownload {
    if (!self.list.numberOfSelectedRows) return NO;
    for (SPServerItem *item in self.selection)
        if (!transferable(item)) return NO;
    return YES;
}
- (void)update {
    BOOL busy = self.progress != nil;
    BOOL ready = !busy && self.folder;
    self.back.enabled = ready && self.past.count;
    self.forward.enabled = ready && self.future.count;
    self.up.enabled = ready && self.folder.path.length > 1;
    self.home.enabled = !busy;
    self.favorite.enabled = ready;
    self.filter.enabled = self.hidden.enabled = ready;
    self.upload.enabled = self.create.enabled = ready && !self.session.readOnly;
    self.download.enabled = ready && self.canDownload;
    self.refresh.image = symbol(busy ? @"stop.circle" : @"arrow.clockwise");
    self.refresh.toolTip = busy ? @"Stop" : @"Reload (⌘R)";
    [self.refresh setAccessibilityLabel:self.refresh.toolTip];
    if (busy) {
        [self.spinner startAnimation:nil];
        return;
    }
    [self.spinner stopAnimation:nil];
    if (!self.folder) return;
    NSUInteger n = self.visible.count, selected = self.list.numberOfSelectedRows;
    self.status.stringValue = selected
                                  ? [NSString stringWithFormat:@"%@ of %@ selected", number(selected), number(n)]
                                  : [NSString stringWithFormat:@"%@ %@", number(n), n == 1 ? @"item" : @"items"];
    self.message.hidden = n > 0;
    self.message.stringValue = self.filter.stringValue.length ? @"No matching items"
                               : self.folder.items.count      ? @"All items are hidden"
                                                              : @"This folder is empty";
}
- (void)updateFavorite {
    NSString *address = serverURL(self.session, self.folder.path).absoluteString;
    BOOL saved = [[savedServers(@"Servers") valueForKey:@"address"] containsObject:address];
    self.favorite.image = symbol(saved ? @"star.fill" : @"star");
    self.favorite.toolTip = saved ? @"Remove from Favorites" : @"Save this folder to Favorites";
    [self.favorite setAccessibilityLabel:self.favorite.toolTip];
}
- (void)bookmark:(id)sender {
    if (!self.folder) return;
    NSURL *url = serverURL(self.session, self.folder.path);
    BOOL saved = [[savedServers(@"Servers") valueForKey:@"address"] containsObject:url.absoluteString];
    saveServer(@"Servers", url, self.session.readOnly, NO, saved);
    [self updateFavorite];
    [spiralApp() reloadSidebars];
}
- (void)refresh:(id)sender {
    if (self.progress)
        [self.progress cancel];
    else
        [self navigate:self.folder.path ?: self.session.address.path history:0];
}
- (void)changeLocation:(id)sender {
    if (![sender isEnabled]) return;
    if (sender == self.back)
        [self navigate:self.past.lastObject history:-1];
    else if (sender == self.forward)
        [self navigate:self.future.lastObject history:1];
    else if (sender == self.up)
        [self navigate:self.folder.path.stringByDeletingLastPathComponent history:0];
    else
        [self navigate:nil history:0];
}
- (void)navigate:(NSString *)path history:(NSInteger)history {
    [self load:path history:history name:nil rename:nil relativeTo:nil];
}
- (void)editLocation:(id)sender {
    if (!self.folder || self.progress) return;
    self.location.editable = YES;
    self.location.bezelStyle = NSTextFieldRoundedBezel;
    self.location.bezeled = YES;
    self.location.drawsBackground = YES;
    [self.location selectText:nil];
}
- (void)controlTextDidEndEditing:(NSNotification *)note {
    if (note.object != self.location) return;
    self.location.editable = NO;
    self.location.selectable = NO;
    self.location.bezeled = NO;
    self.location.drawsBackground = NO;
    self.location.stringValue = self.folder.path;
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
    if (control != self.location) return NO;
    if (command == @selector(insertTab:)) {
        NSString *prefix = editor.string;
        NSString *base = [self.folder.path isEqual:@"/"] ? @"/" : [self.folder.path stringByAppendingString:@"/"];
        if ([prefix hasPrefix:base]) prefix = [prefix substringFromIndex:base.length];
        for (SPServerItem *item in self.folder.items)
            if ([item.name hasPrefix:prefix] &&
                (![item.name hasPrefix:@"."] || [prefix hasPrefix:@"."] || self.hidden.state)) {
                NSString *path = item.folder ? [item.path stringByAppendingString:@"/"] : item.path;
                [editor insertText:path replacementRange:NSMakeRange(0, editor.string.length)];
                break;
            }
        return YES;
    }
    if (command != @selector(cancelOperation:) && command != @selector(insertNewline:)) return NO;
    NSString *path = editor.string.copy;
    [self.window makeFirstResponder:self.list];
    if (path.length && command == @selector(insertNewline:))
        [self load:path history:0 name:nil rename:nil relativeTo:self.folder.path];
    return YES;
}
- (void)load:(NSString *)path
       history:(NSInteger)history
          name:(NSString *)name
        rename:(SPServerItem *)item
    relativeTo:(NSString *)base {
    if (self.progress) return;
    self.status.stringValue = name ? item ? @"Renaming…" : @"Creating folder…" : @"Loading…";
    self.progress = [NSProgress discreteProgressWithTotalUnitCount:-1];
    [self update];
    NSProgress *progress = self.progress;
    SPSFTP *session = self.session;
    [self.worker addOperationWithBlock:^{
        NSError *error = nil;
        SPServerFolder *next = nil;
        if (!name || (item ? [session rename:item to:name progress:progress error:&error]
                           : [session createFolder:name in:path progress:progress error:&error]))
            next = [session locate:path relativeTo:base progress:progress error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.progress != progress) return;
            self.progress = nil;
            if (next && !progress.cancelled) {
                NSString *previous = self.folder.path;
                if (!previous) saveServer(@"RecentServers", session.address, session.readOnly, NO, NO);
                BOOL changed = ![previous isEqual:next.path];
                if (previous && changed) {
                    if (history < 0) {
                        [self.past removeLastObject];
                        [self.future addObject:previous];
                    } else {
                        if (history > 0)
                            [self.future removeLastObject];
                        else
                            [self.future removeAllObjects];
                        [self.past addObject:previous];
                    }
                }
                self.folder = next;
                if (changed) {
                    [self.list deselectAll:nil];
                    self.visible = nil;
                    [self.list reloadData];
                }
                if (!self.location.currentEditor) self.location.stringValue = next.path;
                self.location.toolTip = [serverURL(session, next.path).absoluteString
                    stringByAppendingString:@"\nDouble-click to edit the server path"];
                [self updateFavorite];
                if (changed || name || base) self.filter.stringValue = @"";
                if ([next.selectedName hasPrefix:@"."] && !self.hidden.state) [self setHiddenFiles:YES];
                [self applyFilter:changed selecting:name ?: next.selectedName];
                if ((changed || name || base) && !self.location.currentEditor && !self.filter.currentEditor)
                    [self.window makeFirstResponder:self.list];
            } else {
                [self update];
                if (!self.folder) {
                    self.location.stringValue = session.address.absoluteString;
                    self.status.stringValue = @"Load failed";
                    self.message.hidden = NO;
                    self.message.stringValue = progress.cancelled ? @"Connection stopped" : error.localizedDescription ?: @"Unable to connect";
                    self.message.toolTip = self.message.stringValue;
                } else if (!progress.cancelled)
                    [self showError:error];
            }
            if (self.reloadPending || (progress.cancelled && name)) {
                self.reloadPending = NO;
                [self refresh:nil];
            }
        });
    }];
}
- (void)applyFilter:(BOOL)reset selecting:(NSString *)name {
    NSUInteger generation = ++self.filterGeneration;
    NSArray *all = self.folder.items;
    NSString *query = self.filter.stringValue;
    BOOL hidden = self.hidden.state == NSControlStateValueOn;
    NSArray *ordering = self.list.sortDescriptors;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray *rows = [NSMutableArray new];
        SPNameSearch *search = [[SPNameSearch alloc] initWithText:query];
        for (SPServerItem *item in all) {
            if (generation != self.filterGeneration) return;
            if (!hidden && [item.name hasPrefix:@"."]) continue;
            if ([search accept:item name:item.name]) [rows addObject:item];
        }
        if (ordering.count) [rows sortUsingDescriptors:ordering];
        if (!ordering.count || ([ordering.firstObject key] && [[ordering.firstObject key] isEqual:@"name"] &&
                                [ordering.firstObject ascending]))
            [search rank:rows];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self.filterGeneration) return;
            NSSet *selected = name    ? [NSSet setWithObject:name]
                              : reset ? nil
                                      : [NSSet setWithArray:[self.selection valueForKey:@"name"]];
            [self.list deselectAll:nil];
            self.visible = rows;
            [self.list reloadData];
            if (selected.count) {
                NSIndexSet *indexes =
                    [rows indexesOfObjectsPassingTest:^BOOL(SPServerItem *entry, NSUInteger, BOOL *) {
                        return [selected containsObject:entry.name];
                    }];
                [self.list selectRowIndexes:indexes byExtendingSelection:NO];
                if (indexes.count && name) [self.list scrollRowToVisible:indexes.firstIndex];
            } else if (reset && rows.count)
                [self.list scrollRowToVisible:0];
            [self update];
        });
    });
}
- (void)controlTextDidChange:(NSNotification *)note {
    if (note.object == self.filter) [self applyFilter:NO selecting:nil];
}
- (void)tableView:(NSTableView *)table sortDescriptorsDidChange:(NSArray *)old {
    [self applyFilter:NO selecting:nil];
}
- (void)toggleHidden:(id)sender {
    if (!self.hidden.enabled) return;
    [self setHiddenFiles:self.hidden.state != NSControlStateValueOn];
    [self applyFilter:NO selecting:nil];
}
- (void)setHiddenFiles:(BOOL)visible {
    self.hidden.state = visible;
    self.hidden.image = symbol(visible ? @"eye.slash" : @"eye");
    self.hidden.toolTip = visible ? @"Hide hidden items (⇧⌘.)" : @"Show hidden items (⇧⌘.)";
    [self.hidden setAccessibilityLabel:self.hidden.toolTip];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return self.visible.count;
}
- (void)tableViewSelectionDidChange:(NSNotification *)note {
    [self update];
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    SPServerItem *item = self.visible[row];
    if ([column.identifier isEqual:@"modified"]) return centeredCell(label(modifiedDate(item), 12, YES));
    if ([column.identifier isEqual:@"size"]) {
        NSTextField *size = label(item.regular && item.hasSize ? sizeText(item.size) : @"—", 12, YES);
        size.alignment = NSTextAlignmentRight;
        return centeredCell(size);
    }
    SPNode *node = [SPNode new];
    node.folder = item.folder;
    node.name = item.name;
    NSImageView *icon = [NSImageView imageViewWithImage:transferable(item) ? typeIcon(node, 18) : symbol(@"link")];
    [icon.widthAnchor constraintEqualToConstant:18].active = YES;
    NSView *cell = stack(@[ icon, label(item.name, 13) ], NO, 6);
    cell.toolTip = item.path;
    return centeredCell(cell);
}
- (NSArray<SPServerItem *> *)targets:(id)sender {
    return [sender isKindOfClass:NSMenuItem.class] ? [sender representedObject] : self.selection;
}
- (void)openSelection:(id)sender {
    NSArray<SPServerItem *> *items = [self targets:sender];
    if (self.progress || !items.count) return;
    if (items.count == 1 && items.firstObject.folder)
        [self navigate:items.firstObject.path history:0];
    else if (items.count == 1 && !transferable(items.firstObject))
        [self showInfo:sender];
    else
        [self download:sender];
}
- (void)showInfo:(id)sender {
    NSArray<SPServerItem *> *items = [self targets:sender];
    if (items.count != 1) return;
    SPServerItem *item = items.firstObject;
    NSString *title = [item.name stringByAppendingString:@" Info"];
    SPUtilityController *info = [[SPServerInfo alloc] initWithTitle:title
                                                               size:NSMakeSize(394, 232)
                                                            minimum:NSMakeSize(318, 192)];
    NSString *kind = item.folder          ? @"Folder"
                     : item.regular       ? @"File"
                     : S_ISLNK(item.mode) ? @"Symbolic link"
                                          : @"Special item";
    NSString *size = item.regular && item.hasSize ? exactSize(item.size) : @"—";
    NSString *owner = item.hasOwner ? [NSString stringWithFormat:@"%u / %u", item.owner, item.group] : @"—";
    NSArray *keys =
        @[ @"Name", @"Kind", @"Size", @"Server", @"Where", @"Modified", @"Owner / Group", @"Permissions" ];
    NSArray *values = @[
        item.name, kind, size, self.session.address.host, item.path.stringByDeletingLastPathComponent,
        modifiedDate(item), owner, item.mode ? [NSString stringWithFormat:@"%04o", item.mode & 07777] : @"—"
    ];
    NSMutableArray *rows = [NSMutableArray new];
    for (NSUInteger i = 0; i < keys.count; ++i) {
        NSTextField *value = label(values[i], 13);
        [value setContentHuggingPriority:180 forOrientation:NSLayoutConstraintOrientationHorizontal];
        value.selectable = YES;
        value.toolTip = values[i];
        NSTextField *key = label(keys[i], 12, YES);
        [key setContentCompressionResistancePriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
        [rows addObject:@[ key, value ]];
    }
    NSGridView *grid = [NSGridView gridViewWithViews:rows];
    grid.rowSpacing = 6;
    grid.columnSpacing = 10;
    [grid columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
    [grid columnAtIndex:0].width = 100;
    [grid columnAtIndex:1].xPlacement = NSGridCellPlacementFill;
    NSStackView *body = stack(@[ grid ], YES, 0, 16);
    body.edgeInsets = NSEdgeInsetsMake(16, 16, 16, 16);
    pin(body, info.window.contentView);
    info.window.styleMask &= ~NSWindowStyleMaskResizable;
    [info.window setContentSize:NSMakeSize(394, ceil(body.fittingSize.height))];
    [info present];
}
- (void)editName:(id)sender {
    if (!self.create.enabled) return;
    SPServerItem *item = [[sender identifier] isEqual:@"rename"] ? [self targets:sender].firstObject : nil;
    NSString *parent = self.folder.path;
    promptForText(self.window, item ? @"Rename on Server" : @"New Folder on Server", parent,
                  item.name ?: @"untitled folder", item ? @"Rename" : @"Create", ^(NSString *name) {
                      if (![item.name isEqual:name])
                          [self load:parent history:0 name:name rename:item relativeTo:nil];
                  });
}
- (void)copyLocation:(NSMenuItem *)sender {
    NSMutableArray *locations = [NSMutableArray new];
    BOOL path = [sender.identifier isEqual:@"path"];
    for (SPServerItem *item in [self targets:sender]) {
        NSString *value = path ? item.path : serverURL(self.session, item.path).absoluteString;
        if (value) [locations addObject:value];
    }
    copyText([locations componentsJoinedByString:@"\n"]);
}
- (void)transfers:(id)sender {
    [spiralApp() showTransfers];
}
- (void)updateTransferButton {
    SPApplication *app = spiralApp();
    NSString *title = app.transferIssue ? @"Review a transfer problem"
                      : app.activity    ? [@"Show transfers — " stringByAppendingString:app.activity]
                                        : @"Show transfers";
    if ([self.transfers.toolTip isEqual:title]) return;
    self.transfers.toolTip = title;
    [self.transfers setAccessibilityLabel:title];
    self.transfers.image = symbol(app.transferIssue ? @"exclamationmark.triangle"
                                  : app.activity    ? @"arrow.up.arrow.down.circle.fill"
                                                    : @"arrow.up.arrow.down.circle");
}
- (void)download:(id)sender {
    NSArray<SPServerItem *> *selection = [self targets:sender];
    if (!selection.count || self.progress) return;
    for (SPServerItem *item in selection)
        if (!transferable(item)) return;
    chooseDestination(self.window, spiralApp().current.active.url, @"Download", ^(NSURL *folder) {
        [self download:selection into:folder];
    });
}
- (void)download:(NSArray<SPServerItem *> *)items into:(NSURL *)folder {
    SPSFTP *session = self.session.newSession;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableSet *reserved = [NSMutableSet new];
        NSMutableArray *plan = [NSMutableArray new];
        for (SPServerItem *item in items) {
            NSString *name = nextName(folder, item.name, reserved);
            if (!name) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self showError:posixError(EEXIST)];
                });
                return;
            }
            [plan addObject:[SPServerTransfer download:item from:session to:childURL(folder, name)]];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![spiralApp().utilities containsObject:self]) return;
            [spiralApp() submit:plan title:@"Download"];
        });
    });
}
- (void)upload:(id)sender {
    if (!self.upload.enabled) return;
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.allowsMultipleSelection = panel.canChooseDirectories = YES;
    panel.directoryURL = spiralApp().current.active.url;
    panel.prompt = @"Choose";
    NSString *folder = self.folder.path;
    panel.message =
        [@"Choose items to upload to " stringByAppendingString:serverURL(self.session, folder).absoluteString];
    panel.resolvesAliases = NO;
    [panel beginSheetModalForWindow:self.window
                  completionHandler:^(NSModalResponse result) {
                      if (result != NSModalResponseOK) return;
                      NSArray *urls = panel.URLs;
                      dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                          NSString *problem = nil;
                          NSArray<SPNode *> *items = readItems(urls, &problem);
                          dispatch_async(dispatch_get_main_queue(), ^{
                              [self upload:items to:folder problem:problem];
                          });
                      });
                  }];
}
- (void)upload:(NSArray<SPNode *> *)items to:(NSString *)folder problem:(NSString *)problem {
    if (self.session.readOnly || !folder || self.progress || self.window.attachedSheet ||
        ![spiralApp().utilities containsObject:self])
        return;
    if (problem || !items.count) {
        [self showError:[NSError
                            errorWithDomain:@"SFTP"
                                       code:EINVAL
                                   userInfo:@{
                                       NSLocalizedDescriptionKey : problem ?: @"Select a file or folder to upload."
                                   }]];
        return;
    }
    SPSFTP *session = self.session.newSession;
    self.status.stringValue = @"Checking upload…";
    NSProgress *progress = [NSProgress discreteProgressWithTotalUnitCount:-1];
    self.progress = progress;
    [self update];
    [self.worker addOperationWithBlock:^{
        NSError *error = nil;
        NSUInteger count = 0;
        uint64_t bytes = 0;
        BOOL folders = NO;
        NSMutableArray *plan = [NSMutableArray new];
        for (SPNode *item in topLevelItems(items)) {
            SPServerTransfer *entry = [SPServerTransfer upload:item to:session directory:folder];
            if (![entry prepareUpload:progress error:&error]) break;
            if (entry.uploadBytes > UINT64_MAX - bytes) {
                error = posixError(EFBIG);
                break;
            }
            count += entry.uploadCount;
            bytes += entry.uploadBytes;
            folders |= item.folder || item.package;
            [plan addObject:entry];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.progress != progress) return;
            self.progress = nil;
            [self update];
            if (self.reloadPending) {
                self.reloadPending = NO;
                [self refresh:nil];
            }
            if (progress.cancelled || self.window.attachedSheet || ![spiralApp().utilities containsObject:self])
                return;
            if (error || !plan.count) {
                [self showError:error ?: posixError(EINVAL)];
                return;
            }
            NSAlert *review = [NSAlert new];
            NSString *subject = plan.count == 1 ? [NSString stringWithFormat:@"“%@”", items.firstObject.name]
                                                : [NSString stringWithFormat:@"%@ items", number(plan.count)];
            review.messageText = [NSString stringWithFormat:@"Upload %@ to %@?", subject, session.address.host];
            review.informativeText =
                [NSString stringWithFormat:@"%@\n%@ %@ · %@\n\n%@Existing server items will be kept.",
                                           serverURL(session, folder).absoluteString, number(count),
                                           count == 1 ? @"item" : @"items", sizeText(bytes),
                                           folders ? @"Folders include hidden files. " : @""];
            [review addButtonWithTitle:@"Cancel"];
            [review addButtonWithTitle:@"Upload"];
            [review beginSheetModalForWindow:self.window
                           completionHandler:^(NSModalResponse response) {
                               if (response == NSAlertSecondButtonReturn &&
                                   [spiralApp().utilities containsObject:self])
                                   [spiralApp() submit:plan title:@"Upload"];
                           }];
        });
    }];
}
- (id<NSPasteboardWriting>)tableView:(NSTableView *)table pasteboardWriterForRow:(NSInteger)row {
    if (row < 0 || (NSUInteger)row >= self.visible.count) return nil;
    SPServerItem *item = self.visible[row];
    if (!transferable(item)) return nil;
    SPSFTP *session = self.session;
    return promisedFile(item.name, item.folder, ^NSError *(NSURL *url) {
        NSError *error = nil;
        SPServerTransfer *change = [SPServerTransfer download:item from:session.newSession to:url];
        change.verify = [prefs() boolForKey:@"VerifyCopies"];
        [change perform:&error];
        return error;
    });
}
- (NSDragOperation)tableView:(NSTableView *)table
                validateDrop:(id<NSDraggingInfo>)info
                 proposedRow:(NSInteger)row
       proposedDropOperation:(NSTableViewDropOperation)op {
    if (!self.upload.enabled || info.draggingSource == self.list ||
        !(info.draggingSourceOperationMask & NSDragOperationCopy) ||
        ![info.draggingPasteboard availableTypeFromArray:@[ NSPasteboardTypeFileURL ]])
        return NSDragOperationNone;
    BOOL folder =
        op == NSTableViewDropOn && row >= 0 && (NSUInteger)row < self.visible.count && self.visible[row].folder;
    [table setDropRow:folder ? row : -1 dropOperation:NSTableViewDropOn];
    return NSDragOperationCopy;
}
- (BOOL)tableView:(NSTableView *)table
       acceptDrop:(id<NSDraggingInfo>)info
              row:(NSInteger)row
    dropOperation:(NSTableViewDropOperation)op {
    if (![self tableView:table validateDrop:info proposedRow:row proposedDropOperation:op]) return NO;
    NSString *folder = self.folder.path;
    if (op == NSTableViewDropOn && row >= 0 && (NSUInteger)row < self.visible.count && self.visible[row].folder)
        folder = self.visible[row].path;
    readDraggedFiles(info, ^(NSArray<SPNode *> *items, NSString *problem) {
        [self upload:items to:folder problem:problem];
    });
    return YES;
}
- (BOOL)handleKey:(NSEvent *)event {
    if ([shortcutForEvent(event) isEqual:shortcutCode(@"location")]) {
        [self editLocation:nil];
        return YES;
    }
    NSUInteger flags = event.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagCommand |
                                              NSEventModifierFlagOption | NSEventModifierFlagControl);
    NSString *key = event.charactersIgnoringModifiers.lowercaseString;
    if (flags == NSEventModifierFlagCommand) {
        if ([key isEqual:@"["])
            [self changeLocation:self.back];
        else if ([key isEqual:@"]"])
            [self changeLocation:self.forward];
        else if (event.keyCode == 126)
            [self changeLocation:self.up];
        else if ([key isEqual:@"o"] || event.keyCode == 125)
            [self openSelection:nil];
        else if ([key isEqual:@"r"])
            [self refresh:nil];
        else if ([key isEqual:@"i"])
            [self showInfo:nil];
        else if ([key isEqual:@"f"])
            [self.window makeFirstResponder:self.filter];
        else if ([key isEqual:@"c"])
            [self copyLocation:nil];
        else
            return NO;
    } else if (flags == (NSEventModifierFlagCommand | NSEventModifierFlagShift)) {
        if ([key isEqual:@"n"])
            [self editName:self.create];
        else if ([key isEqual:@"."] || [key isEqual:@">"])
            [self toggleHidden:nil];
        else
            return NO;
    } else
        return NO;
    return YES;
}
- (NSMenu *)menu {
    if (!self.folder || self.progress) return nil;
    NSArray<SPServerItem *> *items = self.selection;
    NSMenu *menu = [NSMenu new];
    if (items.count) {
        if (items.count == 1 && items.firstObject.folder)
            addAction(menu, @"open", @"Open", @"folder", @selector(openSelection:), self).keyEquivalent = @"o";
        if (self.canDownload)
            addAction(menu, @"download", @"Download…", @"arrow.down.circle", @selector(download:), self);
        if (items.count == 1) {
            addAction(menu, @"info", @"Get Info", @"info.circle", @selector(showInfo:), self).keyEquivalent = @"i";
            if (!self.session.readOnly)
                addAction(menu, @"rename", @"Rename…", @"pencil", @selector(editName:), self);
        }
        [menu addItem:NSMenuItem.separatorItem];
        addAction(menu, @"copy", @"Copy Server URL", @"link", @selector(copyLocation:), self).keyEquivalent = @"c";
        addAction(menu, @"path", @"Copy Path", @"doc.on.doc", @selector(copyLocation:), self);
        for (NSMenuItem *entry in menu.itemArray)
            if (!entry.isSeparatorItem) entry.representedObject = items;
    } else {
        if (self.upload.enabled) {
            addAction(menu, @"newFolder", @"New Folder…", @"folder.badge.plus", @selector(editName:), self);
            addAction(menu, @"upload", @"Upload…", @"arrow.up.circle", @selector(upload:), self);
            [menu addItem:NSMenuItem.separatorItem];
        }
        addCommand(menu, @"location", @selector(editLocation:), self);
        addAction(menu, @"favorite", self.favorite.toolTip, @"star", @selector(bookmark:), self);
        addAction(menu, @"hidden", @"Show Hidden Items", @"eye", @selector(toggleHidden:), self).state =
            self.hidden.state;
        addAction(menu, @"refresh", @"Reload", @"arrow.clockwise", @selector(refresh:), self).keyEquivalent = @"r";
    }
    return menu;
}
@end

void showSFTP(SPSFTP *session) {
    if (!session) return;
    SPServerBrowser *browser = [[SPServerBrowser alloc] initWithSession:session];
    [browser present];
    [browser navigate:session.address.path history:0];
}

void reviewUpload(SPServerTransfer *upload) {
    NSURL *address = serverURL(upload.session, upload.directory);
    SPSFTP *session = [[SPSFTP alloc] initWithAddress:address readOnly:YES];
    if (!session) return;
    SPServerBrowser *browser = [[SPServerBrowser alloc] initWithSession:session];
    [browser setHiddenFiles:YES];
    [browser present];
    [browser navigate:upload.directory history:0];
}

void updateServerTransfers() {
    for (SPServerBrowser *browser in spiralApp().utilities)
        if ([browser isKindOfClass:SPServerBrowser.class]) [browser updateTransferButton];
}

void refreshServerWindows(NSArray<SPChange *> *changes) {
    for (SPServerBrowser *browser in spiralApp().utilities) {
        if (![browser isKindOfClass:SPServerBrowser.class] || !browser.folder) continue;
        for (SPServerTransfer *transfer in changes) {
            if (![transfer isKindOfClass:SPServerTransfer.class] ||
                ![transfer.directory isEqual:browser.folder.path] ||
                ![serverURL(transfer.session, @"") isEqual:serverURL(browser.session, @"")])
                continue;
            if (browser.progress)
                browser.reloadPending = YES;
            else
                [browser refresh:nil];
            break;
        }
    }
}
