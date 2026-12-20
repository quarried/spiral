#import "storage/analyzer_private.hpp"

@implementation SPAnalyzer (Rows)
- (void)reloadRows {
    self.syncing = YES;
    [self.table reloadData];
    size_t row = listing.indexOf(selection, owner);
    if (highlight) {
        for (size_t i = 0; i < listing.size(); ++i)
            if (listing.type(i) == highlight) {
                row = i;
                break;
            }
    }
    if (row < listing.size()) {
        [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
        [self.table scrollRowToVisible:row];
    } else {
        [self.table deselectAll:nil];
        if (listing.size()) [self.table scrollRowToVisible:0];
    }
    self.syncing = NO;
    NSString *caption = @"";
    if (!listing.error().empty())
        caption = native(listing.error());
    else if (listing.busy())
        caption = @"Searching…";
    else if (folder && !listing.size())
        caption = folder->items.empty() ? @"No items" : @"No matches";
    else if (listing.size()) {
        if (listing.panel == Panel::Types)
            caption = [NSString
                stringWithFormat:@"%@ types · %@ files", number(listing.size()), number(listing.count())];
        else if (listing.size() < listing.count())
            caption = [NSString stringWithFormat:listing.ranked() ? @"Best %@ of %@" : @"Largest %@ of %@",
                                                 number(listing.size()), number(listing.count())];
        else {
            caption = [NSString
                stringWithFormat:@"%@ %@", number(listing.size()), listing.size() == 1 ? @"item" : @"items"];
            if (!listing.filtered() && snapshot->volume.capacity)
                caption = [caption stringByAppendingFormat:@" · %@ free", sizeText(snapshot->volume.available)];
        }
    }
    if (listing.filtered() && listing.size())
        caption = [caption stringByAppendingFormat:@" · %@", sizeText(listing.bytes())];
    self.listSummary.stringValue = caption;
    self.listSummary.toolTip =
        folder && snapshot->volume.capacity
            ? [NSString
                  stringWithFormat:@"%@ on disk · %@ logical\n%@ available on a %@ volume at the last scan.\nHard "
                                   @"links count once. Shared blocks may reduce space recovered.",
                                   sizeText(snapshot->sizeOf(*folder, Measure::Allocated)),
                                   sizeText(snapshot->sizeOf(*folder, Measure::Logical)),
                                   sizeText(snapshot->volume.available), sizeText(snapshot->volume.capacity)]
            : nil;
}
- (void)rebuildList {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(rebuildList) object:nil];
    [self.resultsTimer invalidate];
    self.resultsTimer = nil;
    const bool clearedType = highlight != nullptr;
    highlight = nullptr;
    listing.begin(folder, static_cast<Panel>(self.panels.selectedSegment), self.search.stringValue.UTF8String,
                  snapshot ? snapshot->path : "");
    [self.map setNeedsDisplay:YES];
    if (clearedType) NSAccessibilityPostNotification(self.map, NSAccessibilityValueChangedNotification);
    [self reloadRows];
    if (listing.busy()) {
        self.resultsTimer = [NSTimer scheduledTimerWithTimeInterval:.025
                                                            repeats:YES
                                                              block:^(NSTimer *timer) {
                                                                  if (!self->listing.finish()) return;
                                                                  [timer invalidate];
                                                                  self.resultsTimer = nil;
                                                                  [self reloadRows];
                                                                  [self.map setNeedsDisplay:YES];
                                                              }];
    }
}
- (void)controlTextDidChange:(NSNotification *)note {
    [self.resultsTimer invalidate];
    self.resultsTimer = nil;
    [self selectOwner:nullptr entry:nullptr];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(rebuildList) object:nil];
    [self performSelector:@selector(rebuildList) withObject:nil afterDelay:.055];
}
- (void)panelChanged:(id)sender {
    [self selectOwner:nullptr entry:nullptr];
    [self rebuildList];
}
- (void)find:(id)sender {
    self.split.splitViewItems.firstObject.collapsed = NO;
    [self.window makeFirstResponder:self.search];
    [self.search selectText:nil];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t {
    return listing.size();
}
- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)col row:(NSInteger)row {
    if (!folder || row < 0 || size_t(row) >= listing.size()) return nil;
    UsageCell *cell = [t makeViewWithIdentifier:@"row" owner:self];
    if (!cell) {
        cell = [UsageCell new];
        cell.identifier = @"row";
        NSImageView *icon = [NSImageView new];
        NSTextField *name = [NSTextField labelWithString:@""];
        NSTextField *size = [NSTextField labelWithString:@""];
        name.font = [NSFont systemFontOfSize:12];
        name.lineBreakMode = NSLineBreakByTruncatingMiddle;
        name.usesSingleLineMode = YES;
        size.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
        size.textColor = NSColor.secondaryLabelColor;
        [size setContentCompressionResistancePriority:NSLayoutPriorityRequired
                                       forOrientation:NSLayoutConstraintOrientationHorizontal];
        for (NSView *v in @[ icon, name, size ]) {
            [cell addSubview:v];
            v.translatesAutoresizingMaskIntoConstraints = NO;
            [v.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor constant:-1].active = YES;
        }
        cell.imageView = icon;
        cell.textField = name;
        name.textColor = NSColor.labelColor;
        cell.amount = size;
        [NSLayoutConstraint activateConstraints:@[
            [icon.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:1],
            [icon.widthAnchor constraintEqualToConstant:16],
            [name.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:6],
            [name.trailingAnchor constraintLessThanOrEqualToAnchor:size.leadingAnchor constant:-6],
            [size.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-3]
        ]];
    }
    uint64_t bytes;
    if (auto *type = listing.type(row)) {
        NSString *suffix =
            type->suffix.empty() ? @"No extension" : [@"." stringByAppendingString:native(type->suffix)];
        cell.textField.stringValue = [NSString stringWithFormat:@"%@  ·  %@", suffix, number(type->count)];
        cell.imageView.image = symbol(@"square.fill");
        cell.ink = rgb(type->color);
        cell.toolTip = [NSString stringWithFormat:@"%@ · %@ files · %@ of this folder", suffix,
                                                  number(type->count), share(type->bytes, folder->bytes)];
        bytes = type->bytes;
    } else {
        auto [d, e] = listing.at(row);
        cell.textField.stringValue = native(d->name(*e));
        cell.imageView.image = symbol(d->isOffline(*e)    ? @"icloud"
                                      : !e->folder        ? @"doc.fill"
                                      : e->folder->unread ? @"folder.badge.questionmark"
                                                          : @"folder.fill");
        cell.ink = e->folder && mode == Overlay::Kind ? NSColor.controlAccentColor
                                                      : rgb(colorOf(*d, *e, mode, colorTime, folder));
        cell.toolTip = [self tip:d entry:e];
        bytes = e->bytes;
    }
    cell.fraction = folder->bytes ? double(bytes) / folder->bytes : 0;
    if ([[t.effectiveAppearance
            bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]]
            isEqual:NSAppearanceNameDarkAqua]) {
        cell.ink = [cell.ink blendedColorWithFraction:.28 ofColor:NSColor.whiteColor] ?: cell.ink;
    }
    cell.imageView.contentTintColor = cell.ink;
    auto *entry = listing.at(row).entry;
    cell.amount.stringValue = entry && entry->folder && entry->folder->unread && !bytes ? @"—" : sizeText(bytes);
    [cell setNeedsDisplay:YES];
    return cell;
}
- (void)tableViewSelectionDidChange:(NSNotification *)n {
    if (self.syncing) return;
    NSInteger row = self.table.selectedRow;
    if (auto *type = listing.type(row)) {
        selection = nullptr;
        [self updatePreview];
        owner = nullptr;
        highlight = type;
        listing.highlight(*type);
        [self.resultsTimer invalidate];
        self.resultsTimer = [NSTimer scheduledTimerWithTimeInterval:.025
                                                            repeats:YES
                                                              block:^(NSTimer *timer) {
                                                                  if (self->listing.finishMap())
                                                                      [self.map setNeedsDisplay:YES];
                                                                  else if (self->listing.indexingType())
                                                                      return;
                                                                  [timer invalidate];
                                                                  self.resultsTimer = nil;
                                                              }];
        NSAccessibilityPostNotification(self.map, NSAccessibilityValueChangedNotification);
        [self describe:nullptr entry:nullptr];
        [self.map setNeedsDisplay:YES];
        [self.window.toolbar validateVisibleItems];
        return;
    }
    auto item = listing.at(row);
    [self selectOwner:item.owner entry:item.entry];
}
@end

@implementation UsageCell
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    if (self.fraction <= 0) return;
    [self.ink setFill];
    NSRect r = self.bounds;
    r.origin.x = 23;
    r.origin.y = self.isFlipped ? r.size.height - 2 : 0;
    r.size = NSMakeSize(MAX(1, (r.size.width - 26) * self.fraction), 2);
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:1 yRadius:1] fill];
}
@end

@implementation SPStorageTable
- (void)copy:(id)sender {
    [self.app copySelection:sender];
}
- (void)showContextMenuForSelection:(id)sender {
    [self presentSelectionMenu];
}
- (void)presentSelectionMenu {
    NSInteger row = self.selectedRow;
    showMenu(self.app.contextMenu, self, row >= 0 ? [self rectOfRow:row] : self.visibleRect);
}
- (void)keyDown:(NSEvent *)ev {
    if (contextKey(ev))
        [self presentSelectionMenu];
    else if (ev.keyCode == 36 || ev.keyCode == 76)
        [self.app activateRow:self];
    else if (ev.keyCode == 49)
        [self.app preview:self];
    else
        [super keyDown:ev];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSInteger row = [self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    [self.window makeFirstResponder:self];
    if (row >= 0)
        [self selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    else
        [self.app selectOwner:nullptr entry:nullptr];
    return [self.app contextMenu];
}
@end
