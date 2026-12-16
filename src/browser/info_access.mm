#import "browser/info.hpp"
#import "app/defaults.hpp"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@implementation SPItemInfo (Access)
- (void)showAccessRules {
    SPDetails *details = self.details;
    NSTextView *rules = [NSTextView new];
    rules.editable = NO;
    rules.drawsBackground = NO;
    rules.textContainer.widthTracksTextView = YES;
    rules.autoresizingMask = NSViewWidthSizable;
    rules.font = [NSFont systemFontOfSize:12];
    rules.string = @"Reading access rules…";
    [rules setAccessibilityLabel:@"Access control entries"];
    NSScrollView *list = scroller(rules);
    [self addRow:list];
    [list.heightAnchor constraintEqualToConstant:MIN(136, details.aclEntries * 46 + 8)].active = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *text = [details accessRuleText];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (list.window) rules.string = text ?: @"Access rules unavailable. Get Info again to refresh.";
        });
    });
}
- (NSUInteger)selectedMode {
    NSUInteger mode = 0;
    for (NSButton *flag in self.permissions)
        if (flag.state == NSControlStateValueOn) mode |= flag.tag;
    return mode;
}
- (void)checkMode:(id)sender {
    NSUInteger original = [self.details.attributes[NSFilePosixPermissions] unsignedIntegerValue] & 0777;
    self.applyMode.enabled = self.selectedMode != original;
}
- (void)applyPermissions:(id)sender {
    NSUInteger mode = self.selectedMode;
    NSNumber *old = @([self.details.attributes[NSFilePosixPermissions] unsignedIntegerValue] & 0777);
    SPNode *item = self.details.item;
    if (self.restricted || mode == old.unsignedIntegerValue) return;
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:@"Change permissions for “%@”?", item.name];
    alert.informativeText = [NSString
        stringWithFormat:
            @"Change mode from %04lo to %04lo for this item only. Existing access control entries stay in place.",
            (unsigned long)old.unsignedIntegerValue, (unsigned long)mode];
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:@"Apply"];
    [alert beginSheetModalForWindow:self.window
                  completionHandler:^(NSModalResponse response) {
                      if (response != NSAlertSecondButtonReturn || self.details.item != item) return;
                      SPChange *change = [SPChange action:SPAttribute node:item to:nil];
                      change.attribute = NSFilePosixPermissions;
                      change.attributeValue = @(mode);
                      change.expectedAttribute = old;
                      [spiralApp() submit:@[ change ] title:@"Change Permissions"];
                  }];
}
- (void)accessSection {
    NSDictionary *attributes = self.details.attributes, *values = self.details.resources;
    SPNode *item = self.details.item;
    NSString *owner = attributes[NSFileOwnerAccountName] ?: [attributes[NSFileOwnerAccountID] stringValue];
    NSString *group =
        attributes[NSFileGroupOwnerAccountName] ?: [attributes[NSFileGroupOwnerAccountID] stringValue];
    NSUInteger mode = [attributes[NSFilePosixPermissions] unsignedIntegerValue];
    NSString *access = [values[NSURLIsReadableKey] boolValue]
                           ? ([values[NSURLIsWritableKey] boolValue] ? @"Read and write" : @"Read only")
                           : ([values[NSURLIsWritableKey] boolValue] ? @"Write only" : @"No access");
    [self field:@"Your access" value:access];
    [self field:@"Owner" value:owner];
    [self field:@"Group" value:group];
    [self field:@"POSIX mode" value:[NSString stringWithFormat:@"%04lo", (unsigned long)mode]];
    BOOL editable = !self.restricted && !item.link && !item.mount && !item.readOnly && canRelocate(item.url) &&
                    ![values[NSURLIsUserImmutableKey] boolValue] &&
                    ![values[NSURLIsSystemImmutableKey] boolValue] && attributes[NSFilePosixPermissions] &&
                    !(mode & 06000) && attributes[NSFileOwnerAccountID] &&
                    [attributes[NSFileOwnerAccountID] unsignedIntValue] == geteuid();
    self.permissions = [NSMutableArray new];
    NSArray *names = @[ @"Owner", @"Group", @"Everyone else" ];
    NSArray *labels = @[ @"Read", @"Write", item.folder || item.package ? @"Enter" : @"Execute" ];
    for (NSInteger i = 0; i < 3; ++i) {
        NSMutableArray *buttons = [NSMutableArray new];
        for (NSInteger j = 0; j < 3; ++j) {
            NSInteger mask = 0400 >> (3 * i + j);
            NSButton *button = [NSButton checkboxWithTitle:labels[j] target:self action:@selector(checkMode:)];
            button.tag = mask;
            button.enabled = editable;
            button.controlSize = NSControlSizeSmall;
            button.state = (mode & mask) != 0;
            [button setAccessibilityLabel:[NSString stringWithFormat:@"%@ %@", names[i], labels[j]]];
            [button.widthAnchor constraintEqualToConstant:76].active = YES;
            [self.permissions addObject:button];
            [buttons addObject:button];
        }
        [buttons addObject:[NSView new]];
        [self addControl:stack(buttons, NO, 4) label:names[i]];
    }
    if (editable) {
        self.applyMode = [NSButton buttonWithTitle:@"Apply Permissions…"
                                            target:self
                                            action:@selector(applyPermissions:)];
        self.applyMode.enabled = NO;
        self.applyMode.controlSize = NSControlSizeSmall;
        [self addControl:stack(@[ self.applyMode, [NSView new] ]) label:@""];
    }
    if (self.details.aclEntries) [self showAccessRules];
}
- (void)insertApp:(NSURL *)url {
    if (!url) return;
    NSString *name = leaf(url).stringByDeletingPathExtension;
    if ([url isEqual:self.preferred]) name = [name stringByAppendingString:@" (macOS default)"];
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:name action:nil keyEquivalent:@""];
    item.representedObject = url;
    item.toolTip = url.path;
    [self.applications.menu addItem:item];
}
- (void)chooseApplication:(id)sender {
    if (self.applications.selectedItem.representedObject) {
        self.useForItem.enabled = self.useForType.enabled = !self.restricted;
        return;
    }
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.directoryURL = directoryURL(@"/Applications");
    panel.allowedContentTypes = @[ UTTypeApplicationBundle ];
    [panel beginSheetModalForWindow:self.window
                  completionHandler:^(NSModalResponse response) {
                      [self.applications selectItemAtIndex:0];
                      if (response == NSModalResponseOK) {
                          [self insertApp:panel.URL];
                          [self.applications selectItem:self.applications.lastItem];
                      }
                      self.useForItem.enabled = self.useForType.enabled =
                          !!self.applications.selectedItem.representedObject;
                  }];
}
- (void)useApplication:(NSButton *)sender {
    NSURL *app = self.applications.selectedItem.representedObject;
    SPNode *item = self.details.item;
    if (!app || self.restricted || ![item.identity isEqual:fileIdentity(item.url)]) return;
    void (^finish)(NSError *) = ^(NSError *problem) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![spiralApp().information containsObject:self]) return;
            if (problem)
                [self showProblem:problem.localizedDescription];
            else
                [self reload];
        });
    };
    if (sender == self.useForItem) {
        [desktop() setDefaultApplicationAtURL:app toOpenFileAtURL:item.url completionHandler:finish];
        return;
    }
    NSAlert *confirm = [NSAlert new];
    confirm.messageText = [NSString
        stringWithFormat:@"Open all files of this type with %@?", leaf(app).stringByDeletingPathExtension];
    confirm.informativeText =
        [NSString stringWithFormat:@"This changes the default app for %@ files across macOS.", item.kind];
    [confirm addButtonWithTitle:@"Cancel"];
    [confirm addButtonWithTitle:@"Change All"];
    [confirm beginSheetModalForWindow:self.window
                    completionHandler:^(NSModalResponse response) {
                        if (response == NSAlertSecondButtonReturn && self.details.item == item &&
                            [item.identity isEqual:fileIdentity(item.url)])
                            [desktop() setDefaultApplicationAtURL:app
                                     toOpenContentTypeOfFileAtURL:item.url
                                                completionHandler:finish];
                    }];
}
- (void)updateAppChoice {
    if (!self.spiralAppChoice) return;
    NSDictionary *choice = apps::fileChoice(self.details.item, apps::current());
    self.spiralAppChoice.stringValue = choice ? choice[@"name"] ?: @"Browse Archive" : @"macOS Default";
    self.spiralAppChoice.toolTip = @"Change how Spiral opens this file type in Settings → Apps.";
}
- (void)applicationPicker {
    self.spiralAppChoice = [self field:@"In Spiral" value:nil];
    [self updateAppChoice];
    NSPopUpButton *picker = self.applications = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [picker setAccessibilityLabel:@"Choose the macOS default application"];
    picker.toolTip =
        @"Use for This File and Change All change the macOS default. Spiral can have a separate rule.";
    picker.target = self;
    picker.action = @selector(chooseApplication:);
    picker.enabled = NO;
    [picker addItemWithTitle:@"Finding applications…"];
    [self addRow:picker];
    self.useForItem = [NSButton buttonWithTitle:@"Use for This File"
                                         target:self
                                         action:@selector(useApplication:)];
    self.useForType = [NSButton buttonWithTitle:@"Change All…" target:self action:@selector(useApplication:)];
    self.useForItem.enabled = self.useForType.enabled = NO;
    self.useForItem.controlSize = self.useForType.controlSize = NSControlSizeSmall;
    [self addRow:stack(@[ [NSView new], self.useForItem, self.useForType ])];
    SPNode *item = self.details.item;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSURL *preferred = [desktop() URLForApplicationToOpenURL:item.url];
        NSArray<NSURL *> *apps = [desktop() URLsForApplicationsToOpenURL:item.url];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (picker != self.applications || item != self.details.item) return;
            [picker removeAllItems];
            self.preferred = preferred;
            [self insertApp:preferred];
            for (NSURL *url in apps)
                if (![url isEqual:preferred]) [self insertApp:url];
            if (picker.numberOfItems) [picker.menu addItem:NSMenuItem.separatorItem];
            [picker addItemWithTitle:@"Other…"];
            [picker selectItemAtIndex:0];
            picker.enabled = !self.restricted;
            self.useForItem.enabled = self.useForType.enabled =
                picker.enabled && picker.selectedItem.representedObject;
        });
    });
}
@end
