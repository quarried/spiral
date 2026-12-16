#import "browser/forms.hpp"
#import "storage/analyzer_private.hpp"

@implementation SPAnalyzer (Filters)
- (NSMenu *)filterMenu {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Filters"];
    auto add = ^(NSString *name, NSString *query, NSInteger panel) {
        NSMenuItem *item = command(menu, name, @selector(applyFilter:), @"", self);
        item.representedObject = query;
        item.tag = panel;
        item.toolTip = query;
    };
    add(@"Clear Filter", @"", -1);
    [menu addItem:NSMenuItem.separatorItem];
    add(@"Larger Than 1 GB", @">1G", 1);
    add(@"Over 100 MB and Older Than a Year", @">100M older:365", 1);
    add(@"Modified This Week", @"modified:7", 1);
    add(@"Empty Folders", @"kind:folder kind:empty", 0);
    add(@"Cache Files", @"kind:cache", 1);
    add(@"Build Output", @"kind:build", 1);
    add(@"Dependencies", @"kind:dependencies", 1);
    add(@"Hard Links", @"kind:link", 1);
    [menu addItem:NSMenuItem.separatorItem];
    NSArray *saved = [prefs() arrayForKey:@"MapFilters"];
    NSMenu *remove = [NSMenu new];
    for (NSDictionary *entry in saved) {
        add(entry[@"name"], entry[@"query"], [entry[@"panel"] integerValue]);
        command(remove, entry[@"name"], @selector(removeFilter:), @"", self).representedObject = entry;
    }
    if (remove.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
    command(menu, @"Save Current Filter…", @selector(saveFilter:), @"", self);
    addSubmenu(menu, @"Remove Saved Filter", @"minus.circle", remove);
    return menu;
}
- (void)updateFilters {
    self.search.searchMenuTemplate = self.filterMenu;
    NSMenu *view = [self.diskMenu itemWithTitle:@"View"].submenu;
    [view itemWithTitle:@"Filters"].submenu = self.filterMenu;
}
- (void)applyFilter:(NSMenuItem *)sender {
    if (!folder || self.moving) return;
    self.split.splitViewItems.firstObject.collapsed = NO;
    if (sender.tag >= 0 && sender.tag < self.panels.segmentCount) self.panels.selectedSegment = sender.tag;
    self.search.stringValue = sender.representedObject;
    [self panelChanged:nil];
    [self.window makeFirstResponder:self.table];
}
- (void)saveFilter:(id)sender {
    if (![self enabled:@selector(saveFilter:)]) return;
    NSString *query = self.search.stringValue;
    NSNumber *panel = @(self.panels.selectedSegment);
    promptForText(self.window, @"Save Filter", query, query, @"Save", ^(NSString *name) {
        name = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!name.length) return;
        NSMutableArray *saved = [[prefs() arrayForKey:@"MapFilters"] mutableCopy] ?: [NSMutableArray new];
        for (NSDictionary *other in saved)
            if ([name caseInsensitiveCompare:other[@"name"]] == NSOrderedSame) {
                [self error:@"A filter with that name already exists."];
                return;
            }
        [saved addObject:@{@"name" : name, @"query" : query, @"panel" : panel}];
        [prefs() setObject:saved forKey:@"MapFilters"];
        [self updateFilters];
    });
}
- (void)removeFilter:(NSMenuItem *)sender {
    NSMutableArray *saved = [[prefs() arrayForKey:@"MapFilters"] mutableCopy];
    [saved removeObject:sender.representedObject];
    [prefs() setObject:saved forKey:@"MapFilters"];
    [self updateFilters];
}
@end
