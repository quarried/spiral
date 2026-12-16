#import "browser/drag.hpp"

@implementation SPWorkspace (SidebarDrop)
- (id<NSPasteboardWriting>)tableView:(NSTableView *)table pasteboardWriterForRow:(NSInteger)row {
    if (row < 0 || (NSUInteger)row >= self.places.count) return nil;
    NSDictionary *place = self.places[row];
    BOOL folder = place[@"path"] && !place[@"query"];
    if (!folder && !place[@"custom"]) return nil;
    NSPasteboardItem *item = folder ? folderWriter(directoryURL(place[@"path"])) : [NSPasteboardItem new];
    if (place[@"custom"])
        [item setPropertyList:@{@"key" : place[@"custom"], @"value" : place[@"value"]} forType:SPPlaceType];
    return item;
}

// The row just past the last saved place still belongs to the same insertion range.
- (NSUInteger)indexInSection:(NSString *)key beforeRow:(NSInteger)row {
    if (row < 0 || (NSUInteger)row > self.places.count) return NSNotFound;
    if ((NSUInteger)row < self.places.count && [self.places[row][@"custom"] isEqual:key])
        return [[prefs() arrayForKey:key] indexOfObject:self.places[row][@"value"]];
    if (row > 0 && [self.places[row - 1][@"custom"] isEqual:key]) return [prefs() arrayForKey:key].count;
    return NSNotFound;
}

- (NSDragOperation)tableView:(NSTableView *)table
                validateDrop:(id<NSDraggingInfo>)info
                 proposedRow:(NSInteger)row
       proposedDropOperation:(NSTableViewDropOperation)operation {
    NSDictionary *source =
        info.draggingSource == table ? [info.draggingPasteboard propertyListForType:SPPlaceType] : nil;
    if (source) {
        if ([self indexInSection:source[@"key"] beforeRow:row] == NSNotFound) return NSDragOperationNone;
        [table setDropRow:row dropOperation:NSTableViewDropAbove];
        return NSDragOperationMove;
    }
    if (row < 0 || (NSUInteger)row >= self.places.count) return NSDragOperationNone;
    NSDictionary *place = self.places[row];
    if (![info.draggingPasteboard availableTypeFromArray:@[ NSPasteboardTypeFileURL ]] &&
        !(place[@"path"] && !place[@"query"] && operation == NSTableViewDropOn))
        return NSDragOperationNone;
    if (operation == NSTableViewDropAbove && [self indexInSection:@"Favorites" beforeRow:row] != NSNotFound)
        return NSDragOperationCopy;
    if ([place[@"custom"] isEqual:@"Tags"] || place[@"shelf"] ||
        (!place[@"icon"] && [place[@"title"] isEqual:@"Favorites"])) {
        [table setDropRow:row dropOperation:NSTableViewDropOn];
        return NSDragOperationCopy;
    }
    if (operation == NSTableViewDropOn && place[@"path"] && !place[@"query"] && ![place[@"readOnly"] boolValue] &&
        ![place[@"icon"] isEqual:@"trash"])
        return validateFileDrop(info, directoryURL(place[@"path"]));
    if (operation == NSTableViewDropAbove && !place[@"icon"] && [place[@"title"] isEqual:@"Smart Folders"])
        return NSDragOperationCopy;
    return NSDragOperationNone;
}

- (BOOL)movePlace:(NSDictionary *)source beforeRow:(NSInteger)row {
    NSString *key = source[@"key"];
    if (!commandIn(key, {@"Favorites", @"Searches", @"Tags"})) return NO;
    NSMutableArray *places = [[prefs() arrayForKey:key] mutableCopy];
    NSUInteger from = [places indexOfObject:source[@"value"]];
    NSUInteger to = [self indexInSection:key beforeRow:row];
    if (!places || from == NSNotFound || to == NSNotFound) return NO;
    [places removeObjectAtIndex:from];
    [places insertObject:source[@"value"] atIndex:to > from ? to - 1 : to];
    [prefs() setObject:places forKey:key];
    [spiralApp() reloadSidebars];
    return YES;
}

- (BOOL)tableView:(NSTableView *)table
       acceptDrop:(id<NSDraggingInfo>)info
              row:(NSInteger)row
    dropOperation:(NSTableViewDropOperation)operation {
    NSDictionary *source =
        info.draggingSource == table ? [info.draggingPasteboard propertyListForType:SPPlaceType] : nil;
    if (source) return [self movePlace:source beforeRow:row];
    if (row < 0 || (NSUInteger)row >= self.places.count) return NO;
    if (![self tableView:table validateDrop:info proposedRow:row proposedDropOperation:operation]) return NO;
    NSDictionary *place = self.places[row];
    NSString *tag = [place[@"custom"] isEqual:@"Tags"] ? place[@"value"] : nil;
    if (!tag && operation == NSTableViewDropOn && place[@"path"])
        return acceptFileDrop(info, directoryURL(place[@"path"]), self.active);
    NSUInteger index = [self indexInSection:@"Favorites" beforeRow:row];
    readDraggedFiles(info, ^(NSArray<SPNode *> *items, NSString *problem) {
        if (![spiralApp().windows containsObject:self]) return;
        if (problem)
            [self alert:@"Couldn’t add these items" detail:problem];
        else if (tag)
            [self tagItems:items tag:tag remove:NO];
        else if (place[@"shelf"])
            [spiralApp() collectItems:items];
        else {
            for (SPNode *item in items)
                if (!item.folder) {
                    [self alert:@"Couldn’t add these items" detail:@"Only folders can be added to Favorites."];
                    return;
                }
            [self addFavorites:pathsOf(items) at:index];
        }
    });
    return YES;
}
@end
