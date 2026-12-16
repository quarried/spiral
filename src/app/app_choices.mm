#import "app/defaults.hpp"
#import "app/shortcuts.hpp"
#import "browser/workspace.hpp"
#import "browser/info.hpp"

namespace {
void changed(NSString *key, NSDictionary *choice) {
    apps::save(key, choice);
    if (commandIn(key, {@"terminal", @"editor", @"manager"})) {
        for (SPWorkspace *window in spiralApp().windows)
            for (NSToolbarItem *item in window.window.toolbar.items)
                if ([item.itemIdentifier isEqual:key]) {
                    item.label = item.paletteLabel = specFor(key).title;
                    item.toolTip = commandHint(key);
                }
    } else if (!commandIn(key, {@"sftp", @"vnc"})) {
        for (SPItemInfo *info in spiralApp().information)
            if ([info.expanded containsObject:@"Open With"]) [info updateAppChoice];
    }
}

NSMenuItem *entry(NSPopUpButton *picker, NSString *title, NSDictionary *choice) {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
    item.representedObject = choice;
    item.toolTip = choice[@"path"];
    [picker.menu addItem:item];
    return item;
}
}

@interface SPAppPicker : NSPopUpButton
@property NSArray<NSDictionary *> *installed;
@property NSString *automatic;
@property BOOL discovering;
- (void)refresh:(NSNotification *)note;
@end

@implementation SPAppPicker
- (instancetype)initWithKey:(NSString *)key label:(NSString *)name help:(NSString *)help {
    if (!(self = [super initWithFrame:NSZeroRect pullsDown:NO])) return nil;
    self.identifier = key;
    self.target = self;
    self.action = @selector(choose:);
    self.toolTip = help;
    self.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [self setAccessibilityLabel:name];
    [self.widthAnchor constraintEqualToConstant:249].active = YES;
    [self setContentCompressionResistancePriority:245 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [self refresh:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(refresh:)
                                               name:NSPopUpButtonWillPopUpNotification
                                             object:self];
    return self;
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window || self.discovering || self.installed) return;
    self.discovering = YES;
    NSString *key = self.identifier;
    __weak SPAppPicker *weak = self;
    static dispatch_queue_t queue = dispatch_queue_create("io.spiral.application-choices", DISPATCH_QUEUE_SERIAL);
    dispatch_async(queue, ^{
        @autoreleasepool {
            NSString *automatic = [key isEqual:@"terminal"] ? apps::application(apps::terminal())[@"name"] : nil;
            NSMutableOrderedSet *available = [NSMutableOrderedSet new];
            for (NSURL *url in apps::candidates(key)) {
                NSDictionary *record = apps::application(url);
                if (record) [available addObject:record];
            }
            NSArray *sorted =
                [available.array sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                    return [a[@"name"] localizedStandardCompare:b[@"name"]];
                }];
            dispatch_async(dispatch_get_main_queue(), ^{
                weak.automatic = automatic;
                weak.installed = sorted;
                weak.discovering = NO;
                if (!weak.highlighted) [weak refresh:nil];
            });
        }
    });
}
- (void)refresh:(NSNotification *)note {
    NSString *key = self.identifier;
    BOOL terminal = [key isEqual:@"terminal"], sftp = [key isEqual:@"sftp"], ext = [key hasPrefix:@"."];
    NSDictionary *choice = apps::current()[key];
    [self removeAllItems];
    NSString *title = @"macOS Default";
    if (terminal)
        title = self.automatic ? [NSString stringWithFormat:@"Automatic (%@)", self.automatic] : @"Automatic";
    if (sftp) title = @"Spiral";
    NSMenuItem *selected = entry(self, title, ext ? @{@"mode" : @"system"} : nil);
    if (sftp) entry(self, @"macOS Default", @{@"mode" : @"system"});
    if ([key isEqual:@"archives"]) entry(self, @"Browse in Spiral", @{@"mode" : @"spiral"});
    if (terminal || [key isEqual:@"editor"]) entry(self, @"Ask Each Time…", @{@"mode" : @"ask"});
    if (self.installed.count || choice[@"path"]) {
        [self.menu addItem:NSMenuItem.separatorItem];
        BOOL found = NO;
        for (NSDictionary *record in self.installed) {
            NSMenuItem *item = entry(self, record[@"name"], record);
            if ([choice[@"path"] isEqual:record[@"path"]] && [choice[@"id"] isEqual:record[@"id"]]) {
                selected = item;
                found = YES;
            }
        }
        if (!found && choice[@"path"]) selected = entry(self, choice[@"name"], choice);
    }
    for (NSMenuItem *item in self.itemArray) {
        if ([item.representedObject isEqual:choice]) selected = item;
        if (note && item.toolTip) {
            item.image = [[desktop() iconForFile:item.toolTip] copy];
            item.image.size = NSMakeSize(16, 16);
        }
    }
    [self.menu addItem:NSMenuItem.separatorItem];
    entry(self, @"Other…", nil).tag = 1;
    [self selectItem:selected];
}
- (void)choose:(id)sender {
    if (self.selectedItem.tag != 1) {
        changed(self.identifier, self.selectedItem.representedObject);
        [self refresh:nil];
        return;
    }
    [self refresh:nil];
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.allowedContentTypes = @[ UTTypeApplicationBundle ];
    panel.directoryURL = directoryURL(@"/Applications");
    panel.prompt = @"Choose";
    [panel beginSheetModalForWindow:self.window
                  completionHandler:^(NSModalResponse result) {
                      if (result != NSModalResponseOK) return;
                      NSDictionary *record = apps::application(panel.URL);
                      if (record) {
                          changed(self.identifier, record);
                          [self refresh:nil];
                      } else {
                          NSAlert *problem = [NSAlert new];
                          problem.messageText = @"Choose a local application";
                          problem.informativeText =
                              @"Select an installed app other than Spiral. The previous choice is unchanged.";
                          [problem beginSheetModalForWindow:self.window completionHandler:nil];
                      }
                  }];
}
@end

@interface SPTypeRows : NSStackView
@end
@implementation SPTypeRows
- (BOOL)isFlipped {
    return YES;
}
@end

@interface SPFileApps : NSStackView
@property NSScrollView *scroll;
@property NSStackView *rows;
@end
@implementation SPFileApps
- (instancetype)init {
    if (!(self = [super init])) return nil;
    self.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.alignment = NSLayoutAttributeLeading;
    self.spacing = 6;
    self.rows = [SPTypeRows new];
    self.rows.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.rows.alignment = NSLayoutAttributeLeading;
    self.rows.spacing = 5;
    self.rows.edgeInsets = NSEdgeInsetsMake(7, 9, 7, 9);
    self.scroll = scroller(self.rows);
    self.scroll.borderType = NSBezelBorder;
    [self.scroll.widthAnchor constraintEqualToConstant:425].active = YES;
    [self.scroll.heightAnchor constraintEqualToConstant:206].active = YES;
    [self addArrangedSubview:self.scroll];
    NSButton *add = [NSButton buttonWithTitle:@"Add Extension…" target:self action:@selector(addExtension:)];
    add.controlSize = NSControlSizeSmall;
    add.toolTip = @"Set a separate choice for files ending in an extension such as .md or .tar.gz.";
    [self addArrangedSubview:add];
    [self rebuild:nil];
    return self;
}
- (void)rebuild:(NSString *)focus {
    for (NSView *row in self.rows.arrangedSubviews.copy) [row removeFromSuperview];
    NSMutableArray *types = [@[
        @[ @"archives", @"Archives" ], @[ @"text", @"Text" ], @[ @"code", @"Source code" ], @[ @"pdf", @"PDF" ],
        @[ @"image", @"Images" ], @[ @"audio", @"Audio" ], @[ @"movie", @"Video" ]
    ] mutableCopy];
    for (NSString *key in [apps::current().allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)])
        if ([key hasPrefix:@"."]) [types addObject:@[ key, key ]];
    SPAppPicker *selected = nil;
    for (NSArray *pair in types) {
        NSString *key = pair[0], *name = pair[1];
        NSTextField *title = label(name, 13);
        title.toolTip = name;
        [title.widthAnchor constraintEqualToConstant:99].active = YES;
        SPAppPicker *picker = [[SPAppPicker alloc]
            initWithKey:key
                  label:[@"Open " stringByAppendingString:name]
                   help:@"Choose the app Spiral uses to open these files. Open With still lets you choose once."];
        NSStackView *row = stack(@[ title, picker ]);
        if ([key hasPrefix:@"."]) {
            NSButton *remove = iconButton(@"minus.circle", [@"Remove the rule for " stringByAppendingString:name],
                                          self, @selector(removeExtension:));
            remove.identifier = key;
            [row addArrangedSubview:remove];
        }
        [self.rows addArrangedSubview:row];
        if ([focus isEqual:key]) selected = picker;
    }
    self.rows.frame = NSMakeRect(0, 0, 401, ceil(self.rows.fittingSize.height));
    [self.rows layoutSubtreeIfNeeded];
    if (selected) {
        [selected scrollRectToVisible:selected.bounds];
        [self.window makeFirstResponder:selected];
    } else {
        [self.rows.arrangedSubviews.firstObject scrollRectToVisible:self.rows.arrangedSubviews.firstObject.bounds];
    }
}
- (void)removeExtension:(NSButton *)sender {
    changed(sender.identifier, nil);
    [self rebuild:nil];
}
- (void)addExtension:(id)sender {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Add a file extension";
    NSTextField *text = [NSTextField textFieldWithString:@""];
    text.frame = NSMakeRect(0, 0, 290, 24);
    text.placeholderString = @"Extension";
    [text setAccessibilityLabel:@"File extension"];
    alert.accessoryView = text;
    alert.window.initialFirstResponder = text;
    [alert addButtonWithTitle:@"Add"];
    [alert addButtonWithTitle:@"Cancel"];
    [alert beginSheetModalForWindow:self.window
                  completionHandler:^(NSModalResponse result) {
                      if (result != NSAlertFirstButtonReturn) return;
                      NSString *key = apps::extensionKey(text.stringValue);
                      if (!key) {
                          NSAlert *error = [NSAlert new];
                          error.messageText = @"Enter a file extension";
                          error.informativeText = @"Use an extension such as md, txt or tar.gz. App bundles and "
                                                  @"web locations always use macOS.";
                          [error beginSheetModalForWindow:self.window completionHandler:nil];
                          return;
                      }
                      if (!apps::current()[key]) changed(key, @{@"mode" : @"system"});
                      [self rebuild:key];
                  }];
}
@end

@implementation SPApplication (AppChoices)
- (NSArray *)appChoiceRows {
    NSArray * (^picker)(NSString *, NSString *, NSString *) =
        ^NSArray *(NSString *key, NSString *title, NSString *tip) {
            return @[ label(title, 13), [[SPAppPicker alloc] initWithKey:key label:title help:tip] ];
        };
    return @[
        picker(@"terminal", @"Terminal",
               @"Open a folder in a terminal that accepts folder URLs. Automatic uses a compatible SSH handler or "
               @"Terminal."),
        picker(@"editor", @"Editor", @"Open in Editor uses the default plain text app or an editor you choose."),
        picker(@"manager", @"Folder viewer",
               @"Open Folder Externally sends the folder to the selected app. Show in Finder stays available."),
        picker(@"sftp", @"SFTP",
               @"Spiral enforces its own transfer checks. Another client controls its own access and host "
               @"verification."),
        picker(@"vnc", @"Screen sharing", @"Choose which app receives VNC addresses when you connect."),
        @[ label(@"Open files", 13), [SPFileApps new] ]
    ];
}
@end
