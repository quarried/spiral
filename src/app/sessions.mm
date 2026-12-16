#import "browser/workspace.hpp"

@implementation SPApplication (Sessions)
- (NSArray<NSDictionary *> *)sessionGroups {
    NSMutableArray *groups = [NSMutableArray new];
    NSMutableSet *seen = [NSMutableSet new];
    for (SPWorkspace *host in self.windows) {
        if ([seen containsObject:host.window]) continue;
        NSWindowTabGroup *group = host.window.tabGroup;
        NSWindow *selected = group.selectedWindow ?: host.window;
        NSMutableArray *tabs = [NSMutableArray new];
        NSUInteger index = 0;
        for (NSWindow *window in group.windows ?: @[ host.window ]) {
            SPWorkspace *tab = (SPWorkspace *)window.windowController;
            if (![self.windows containsObject:tab]) continue;
            [seen addObject:window];
            if (window == selected) index = tabs.count;
            [tabs addObject:tab.state];
        }
        if (tabs.count)
            [groups addObject:@{
                @"tabs" : tabs,
                @"selected" : @(index),
                @"frame" : selected.stringWithSavedFrame,
                @"active" : @([group.windows containsObject:self.current.window] || host == self.current)
            }];
    }
    return groups;
}

- (void)saveSession {
    if ([prefs() boolForKey:@"Restore"])
        [prefs() setObject:self.sessionGroups forKey:@"Session"];
    else
        [prefs() removeObjectForKey:@"Session"];
}

- (void)restoreSession:(NSArray<NSDictionary *> *)groups {
    // Older workspaces are a flat sequence of tabs.
    if (groups.firstObject[@"left"]) groups = @[ @{@"tabs" : groups, @"selected" : @(groups.count - 1)} ];
    SPWorkspace *active = nil;
    for (NSDictionary *group in groups) {
        SPWorkspace *selected = nil;
        NSUInteger index = 0;
        for (NSDictionary *state in group[@"tabs"]) {
            if (![state[@"left"][@"path"] length]) continue;
            SPWorkspace *tab = [self open:homeURL() tab:index > 0 state:state];
            if (!index && [group[@"frame"] length]) [tab.window setFrameFromString:group[@"frame"]];
            if (!selected || index == [group[@"selected"] unsignedIntegerValue]) selected = tab;
            index++;
        }
        if (!selected) continue;
        self.current = selected;
        [selected.window makeKeyAndOrderFront:nil];
        if ([group[@"active"] boolValue]) active = selected;
    }
    if (active) self.current = active;
    [self.current.window makeKeyAndOrderFront:nil];
    [self.current.active focus];
}

- (void)saveWorkspace {
    SPWorkspace *host = self.current;
    [host prompt:@"Save Workspace"
           initial:@"Workspace"
            accept:@"Save"
        completion:^(NSString *text) {
            NSString *name =
                [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (!name.length) return;
            NSMutableDictionary *saved =
                [[prefs() dictionaryForKey:@"Workspaces"] mutableCopy] ?: [NSMutableDictionary new];
            dispatch_block_t save = ^{
                saved[name] = self.sessionGroups;
                [prefs() setObject:saved forKey:@"Workspaces"];
            };
            if (!saved[name]) {
                save();
                return;
            }
            NSAlert *alert = [NSAlert new];
            alert.messageText = [NSString stringWithFormat:@"Replace the workspace “%@”?", name];
            [alert addButtonWithTitle:@"Cancel"];
            [alert addButtonWithTitle:@"Replace"].hasDestructiveAction = YES;
            [alert beginSheetModalForWindow:host.window
                          completionHandler:^(NSModalResponse response) {
                              if (response == NSAlertSecondButtonReturn) save();
                          }];
        }];
}

- (void)loadWorkspace {
    NSDictionary *saved = [prefs() dictionaryForKey:@"Workspaces"];
    NSMenu *menu = [NSMenu new];
    NSMenu *remove = [NSMenu new];
    for (NSString *name in [saved.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
        command(menu, name, @selector(chooseWorkspace:), @"", self).representedObject = saved[name];
        command(remove, name, @selector(removeWorkspace:), @"", self).representedObject = name;
    }
    [menu addItem:NSMenuItem.separatorItem];
    command(menu, @"Delete Workspace", nil, @"", nil).submenu = remove;
    [menu popUpMenuPositioningItem:nil atLocation:NSEvent.mouseLocation inView:nil];
}

- (void)chooseWorkspace:(NSMenuItem *)item {
    [self restoreSession:item.representedObject];
}

- (void)removeWorkspace:(NSMenuItem *)item {
    NSString *name = item.representedObject;
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:@"Delete the workspace “%@”?", name];
    alert.informativeText = @"Open tabs and files will stay where they are.";
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:@"Delete"].hasDestructiveAction = YES;
    [alert beginSheetModalForWindow:self.current.window
                  completionHandler:^(NSModalResponse response) {
                      if (response != NSAlertSecondButtonReturn) return;
                      NSMutableDictionary *saved = [[prefs() dictionaryForKey:@"Workspaces"] mutableCopy];
                      [saved removeObjectForKey:name];
                      [prefs() setObject:saved forKey:@"Workspaces"];
                  }];
}
@end
