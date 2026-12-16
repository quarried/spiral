#import "app/shortcuts.hpp"
#import "storage/analyzer.hpp"
#import "browser/utility.hpp"

@interface SPApplication ()
@property NSMutableArray *incoming;
@property BOOL launched;
@end
@implementation SPApplication
- (instancetype)init {
    if (!(self = [super init])) return nil;
    _fileBoard = NSPasteboard.generalPasteboard;
    _utilities = [NSMutableSet new];
    _transfers = [SPTransferQueue new];
    __weak SPApplication *weak = self;
    _transfers.changed = ^{
        [weak progressChanged];
    };
    return self;
}
- (void)invoke:(NSMenuItem *)item {
    [self execute:item.identifier];
}
- (SPWorkspace *)open:(NSURL *)url tab:(BOOL)tab state:(NSDictionary *)state {
    SPWorkspace *parent = self.current;
    SPWorkspace *host = [[SPWorkspace alloc] initWithURL:url state:state];
    [self.windows addObject:host];
    if (tab && parent) {
        host.window.tabbingMode = parent.window.tabbingMode = NSWindowTabbingModePreferred;
        [parent.window addTabbedWindow:host.window ordered:NSWindowAbove];
    } else if (parent) {
        NSRect r = parent.window.frame;
        [host.window cascadeTopLeftFromPoint:NSMakePoint(NSMinX(r) + 24, NSMaxY(r) - 24)];
    }
    self.current = host;
    [host.window makeKeyAndOrderFront:nil];
    host.window.tabbingMode = NSWindowTabbingModeAutomatic;
    parent.window.tabbingMode = NSWindowTabbingModeAutomatic;
    [host.active focus];
    return host;
}
- (void)close:(SPWorkspace *)host {
    if (self.closed.count >= 16) [self.closed removeObjectAtIndex:0];
    [self.closed addObject:host.state];
    [self.windows removeObject:host];
    if (self.current == host) self.current = self.windows.lastObject;
    [self refreshShelf];
}
- (void)sync {
    for (SPWorkspace *host in self.windows) [host sync];
}
- (void)reloadSidebars {
    [self refreshShelf];
    for (SPWorkspace *host in self.windows) [host reloadPlaces];
}
- (void)prepareAnalyzer {
    if (self.analyzer.window) return;
    if (!self.analyzer) self.analyzer = [SPAnalyzer new];
    self.analyzer.browser = self;
    __weak SPApplication *weak = self;
    self.analyzer.findDuplicates = ^(NSURL *folder) {
        SPApplication *app = weak;
        [app reviewDuplicates:folder hidden:YES parent:app.analyzer.window];
    };
    self.analyzer.browseItem = ^(NSURL *folder, SPNode *selection) {
        SPApplication *app = weak;
        SPWorkspace *host = app.current ?: [app open:folder tab:NO state:nil];
        if (selection)
            [host.active revealItem:selection];
        else
            [host.active go:folder];
        [host.window makeKeyAndOrderFront:nil];
        [host.active focus];
    };
    [self.analyzer prepareWindow];
    self.diskMenu = self.analyzer.diskMenu;
    NSMenu *file = [self.diskMenu itemAtIndex:1].submenu;
    [file insertItemWithTitle:@"Browse in Spiral" action:@selector(browse:) keyEquivalent:@"b" atIndex:0].target =
        self;
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(menuForKeyWindow:)
                                               name:NSWindowDidBecomeKeyNotification
                                             object:nil];
}
- (void)menuForKeyWindow:(NSNotification *)note {
    NSWindow *window = note.object;
    if (window == self.analyzer.window)
        [self useMenu:self.diskMenu];
    else if (window == self.preferences || [window isKindOfClass:SPInspectionPanel.class] ||
             [window.windowController isKindOfClass:SPWorkspace.class])
        [self useMenu:self.browserMenu];
}
- (void)browse:(id)sender {
    NSURL *url = self.analyzer.window.representedURL ?: homeURL();
    if (!self.current)
        [self open:url tab:NO state:nil];
    else {
        [self.current.active go:url];
        [self.current.window makeKeyAndOrderFront:nil];
    }
}
- (void)scan:(NSURL *)url {
    [self prepareAnalyzer];
    [self.analyzer.window makeKeyAndOrderFront:nil];
    [self.analyzer start:url];
}
- (void)execute:(NSString *)key {
    SPWorkspace *host = self.current;
    if (!enabledCommand(key, host)) {
        NSBeep();
        return;
    }
    if (editingText() && commandIn(key, {@"copy", @"paste", @"cut", @"all", @"undo", @"redo"})) {
        NSTextView *text = (NSTextView *)NSApp.keyWindow.firstResponder;
        if ([key isEqual:@"undo"])
            [text.undoManager undo];
        else if ([key isEqual:@"redo"])
            [text.undoManager redo];
        else
            [NSApp sendAction:NSSelectorFromString(
                                  [([key isEqual:@"all"] ? @"selectAll" : key) stringByAppendingString:@":"])
                           to:text
                         from:nil];
        return;
    }
    NSMenuItem *local = [host sidebarCommand:key];
    SPFileContext *focused = local || editingText() ? nil : focusedContext(key);
    if (local)
        [NSApp sendAction:local.action to:local.target from:local];
    else if (focused)
        [focused invokeKey:key];
    else if ([key isEqual:@"copy"] && [NSApp.keyWindow.firstResponder isKindOfClass:SPUtilityList.class])
        [NSApp sendAction:@selector(copy:) to:nil from:nil];
    else if ([key isEqual:@"all"] && [NSApp.keyWindow isKindOfClass:SPInspectionPanel.class])
        [NSApp sendAction:@selector(selectAll:) to:nil from:nil];
    else if ([key isEqual:@"about"])
        [NSApp orderFrontStandardAboutPanel:nil];
    else if ([key isEqual:@"shortcuts"])
        [self showShortcuts:nil];
    else if ([key isEqual:@"settings"])
        [self settings];
    else if ([key isEqual:@"preferencesDisk"])
        [self settingsSection:@"Disk Map"];
    else if (commandIn(key, {@"stop", @"pause"}))
        [self controlTransfer:key];
    else if ([key isEqual:@"transfers"])
        [self showTransfers];
    else if ([key isEqual:@"palette"])
        [self palette];
    else if (commandIn(key, {@"window", @"tab", @"duplicateTab", @"reopen"})) {
        NSDictionary *state = nil;
        if ([key isEqual:@"reopen"]) {
            state = self.closed.lastObject;
            [self.closed removeLastObject];
        }
        if ([key isEqual:@"duplicateTab"]) state = host.state;
        NSURL *url = [prefs() boolForKey:@"TabsFollow"] && host && ![key isEqual:@"window"]
                         ? host.active.url
                         : directoryURL([[prefs() stringForKey:@"Start"] stringByExpandingTildeInPath]);
        [self open:url tab:![key isEqual:@"window"] state:state];
    } else if ([key isEqual:@"saveWorkspace"])
        [self saveWorkspace];
    else if ([key isEqual:@"loadWorkspace"])
        [self loadWorkspace];
    else
        [host run:key];
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [prefs() registerDefaults:@{
        @"View" : @1,
        @"Density" : @1,
        @"AdaptiveColumns" : @YES,
        @"Swipe" : @YES,
        @"Pinch" : @YES,
        @"MouseNavigation" : @YES,
        @"ForceClick" : @YES,
        @"IconSize" : @80,
        @"FoldersFirst" : @YES,
        @"PathBar" : @YES,
        @"StatusBar" : @YES,
        @"Sidebar" : @YES,
        @"Start" : @"~",
        @"TabsFollow" : @YES,
        @"Thumbnails" : @YES,
        @"VerifyCopies" : @YES,
        @"ShowTags" : @YES,
        @"Tags" : @[ @"Red", @"Orange", @"Yellow", @"Green", @"Blue", @"Purple", @"Gray" ]
    }];
    [self applyAppearance];
    self.windows = [NSMutableArray new];
    self.closed = [NSMutableArray new];
    self.shelf = [NSMutableArray new];
    NSApp.mainMenu = self.browserMenu = [self mainMenu];
    [self registerServices];
    self.launched = YES;
    NSArray *args = NSProcessInfo.processInfo.arguments;
    if (self.incoming.count)
        [self application:NSApp openURLs:self.incoming];
    else if (args.count > 1 && ![args[1] hasPrefix:@"-"])
        [self application:NSApp openURLs:@[ [NSURL fileURLWithPath:args[1]] ]];
    else if ([prefs() boolForKey:@"Restore"])
        [self restoreSession:[prefs() arrayForKey:@"Session"]];
    self.incoming = nil;
    if (!self.windows.count) [self execute:@"window"];
}
- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls {
    if (!self.launched) {
        if (!self.incoming) self.incoming = [NSMutableArray new];
        [self.incoming addObjectsFromArray:urls];
        return;
    }
    for (NSURL *url in urls) {
        if (!url.isFileURL) continue;
        SPNode *node = [SPNode read:url];
        BOOL reveal = node && !node.folder;
        SPWorkspace *host = [self open:reveal ? url.URLByDeletingLastPathComponent : url
                                   tab:!!self.current
                                 state:nil];
        if (reveal) [host.active revealItem:node];
    }
}
- (NSMenu *)applicationDockMenu:(NSApplication *)sender {
    return [self menuWithKeys:@[ @"window", @"tab", @"reopen", @"-", @"home", @"downloads", @"scan" ]];
}
- (void)browseSelection:(NSPasteboard *)pasteboard userData:(NSString *)action error:(NSString **)error {
    NSArray *urls = [pasteboard readObjectsForClasses:@[ NSURL.class ]
                                              options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}];
    if (!urls.count) {
        if (error) *error = @"Choose a file or folder.";
        return;
    }
    for (NSURL *url in urls) {
        SPNode *node = [SPNode read:url];
        if (!node) continue;
        NSURL *folder = node.folder ? url : url.URLByDeletingLastPathComponent;
        if ([action isEqual:@"scan"]) {
            [self scan:folder];
            break;
        }
        SPWorkspace *host = [self open:folder tab:!!self.current state:nil];
        if (!node.folder) [host.active revealItem:node];
    }
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    if (!self.current)
        [self execute:@"window"];
    else
        [self.current.window makeKeyAndOrderFront:nil];
    return YES;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    if (self.transfers.current || self.analyzer.moving) {
        if (self.transfers.current)
            [self showTransfers];
        else
            [self.analyzer.window makeKeyAndOrderFront:nil];
        NSBeep();
        return NSTerminateCancel;
    }
    [self saveSession];
    return NSTerminateNow;
}
@end
