#import "browser/workspace.hpp"
#import "app/defaults.hpp"
#import "browser/utility.hpp"
#import "network/sftp_view.hpp"
#import "storage/analyzer.hpp"
#include <dns_sd.h>
#include <arpa/inet.h>

@implementation SPApplication (Volumes)
- (void)refreshVolumes {
    NSUInteger generation = ++self.volumeGeneration;
    __weak SPApplication *weak = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSArray *volumes = volumeList();
        dispatch_async(dispatch_get_main_queue(), ^{
            SPApplication *app = weak;
            if (!app || app.volumeGeneration != generation) return;
            app.volumes = volumes;
            [app reloadSidebars];
        });
    });
}
- (void)ejectVolume:(NSDictionary *)volume host:(SPWorkspace *)host {
    if (![volume[@"ejectable"] boolValue] || !volume[@"path"]) return;
    NSString *path = volume[@"path"];
    if (!self.ejecting) self.ejecting = [NSMutableSet new];
    if ([self.ejecting containsObject:path]) return;
    if ([self.transfers usesVolume:path] ||
        (self.analyzer.moving && volumeContaining(@[ volume ], self.analyzer.rootURL.path))) {
        [host alert:@"This volume is in use"
             detail:@"Wait for file operations on this volume to finish before ejecting."];
        return;
    }
    [self.ejecting addObject:path];
    [self reloadSidebars];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        NSURL *url = directoryURL(path);
        BOOL ok = [volume[@"identity"] isEqual:directoryIdentity(url)] &&
                  [desktop() unmountAndEjectDeviceAtURL:url error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.ejecting removeObject:path];
            if (!ok)
                [host alert:@"Couldn’t eject the volume"
                     detail:error.localizedDescription
                                ?: @"The mounted device changed. Choose it again in the sidebar."];
            else
                for (SPWorkspace *window in self.windows) {
                    for (SPPane *pane in window.right ? @[ window.left, window.right ] : @[ window.left ])
                        if (volumeContaining(@[ volume ], pane.url.path)) [pane go:homeURL()];
                }
            [self refreshVolumes];
        });
    });
}
@end

@interface SPServerSheet : NSObject <NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate>
@property(weak) SPWorkspace *host;
@property NSPanel *panel;
@property NSSegmentedControl *source;
@property SPUtilityList *table;
@property NSTextField *entry, *status, *empty;
@property NSButton *add, *remove, *readOnly, *guest, *openInTab, *connect, *clear;
@property NSProgressIndicator *spinner;
@property NSArray<NSDictionary *> *records;
@property NSMutableDictionary<NSString *, NSDictionary *> *nearby;
@property DNSServiceRef browse, resolve;
@property SPMountRequest *request;
@property BOOL handingOff;
@property NSArray<NSURL *> *result;
- (void)show:(SPWorkspace *)host server:(NSDictionary *)server;
- (void)reload;
- (void)update;
- (void)stopResolve;
@end

static void discovered(DNSServiceRef ref, DNSServiceFlags flags, uint32_t index, DNSServiceErrorType error,
                       const char *name, const char *type, const char *domain, void *context) {
    SPServerSheet *sheet = (__bridge SPServerSheet *)context;
    if (ref != sheet.browse) return;
    if (error || !name || !type || !domain) {
        sheet.status.hidden = NO;
        sheet.status.stringValue = @"Nearby servers are unavailable. Check Local Network access.";
        return;
    }
    NSString *title = [NSString stringWithUTF8String:name];
    NSString *service = [NSString stringWithUTF8String:type];
    NSString *zone = [NSString stringWithUTF8String:domain];
    if (!title.length || !service.length || !zone.length) return;
    NSString *key = [NSString stringWithFormat:@"%u/%@/%@", index, zone, title];
    if (flags & kDNSServiceFlagsAdd)
        sheet.nearby[key] = @{@"title" : title, @"type" : service, @"domain" : zone, @"interface" : @(index)};
    else
        [sheet.nearby removeObjectForKey:key];
    if (!(flags & kDNSServiceFlagsMoreComing)) [sheet reload];
}

static void resolved(DNSServiceRef ref, DNSServiceFlags, uint32_t, DNSServiceErrorType error, const char *,
                     const char *host, uint16_t port, uint16_t, const unsigned char *, void *context) {
    SPServerSheet *sheet = (__bridge SPServerSheet *)context;
    if (ref != sheet.resolve) return;
    NSString *hostname = !error && host ? [NSString stringWithUTF8String:host] : nil;
    [sheet stopResolve];
    NSURLComponents *parts = [NSURLComponents new];
    parts.scheme = @"smb";
    if (hostname.length) parts.host = hostname;
    if (ntohs(port) && ntohs(port) != 445) parts.port = @(ntohs(port));
    NSURL *url = hostname.length && port ? serverAddress(parts.string) : nil;
    sheet.status.stringValue = url ? @"" : @"The selected server is no longer available.";
    if (url) sheet.entry.stringValue = url.absoluteString;
    [sheet update];
}

@implementation SPServerSheet
- (void)stopResolve {
    if (self.resolve) DNSServiceRefDeallocate(self.resolve);
    self.resolve = nullptr;
}
- (void)stopDiscovery {
    [self stopResolve];
    if (self.browse) DNSServiceRefDeallocate(self.browse);
    self.browse = nullptr;
    self.nearby = nil;
}
- (void)dealloc {
    [self stopDiscovery];
    [self.request cancel];
}
- (void)changeSource:(id)sender {
    [self stopDiscovery];
    self.status.stringValue = @"";
    if (self.source.selectedSegment == 2) {
        self.nearby = [NSMutableDictionary new];
        DNSServiceRef ref = nullptr;
        DNSServiceErrorType error =
            DNSServiceBrowse(&ref, 0, 0, "_smb._tcp", "local.", discovered, (__bridge void *)self);
        if (!error) error = DNSServiceSetDispatchQueue(ref, dispatch_get_main_queue());
        if (error) {
            if (ref) DNSServiceRefDeallocate(ref);
            self.status.hidden = NO;
            self.status.stringValue = @"Nearby servers are unavailable. Check Local Network access.";
        } else
            self.browse = ref;
    }
    [self reload];
}
- (NSString *)recordKey {
    return self.source.selectedSegment == 0 ? @"Servers" : @"RecentServers";
}
- (void)reload {
    NSInteger source = self.source.selectedSegment;
    if (source == 2) {
        self.records = [self.nearby.allValues
            sortedArrayUsingDescriptors:@[ [NSSortDescriptor
                                            sortDescriptorWithKey:@"title"
                                                        ascending:YES
                                                         selector:@selector(localizedStandardCompare:)] ]];
    } else
        self.records = savedServers(self.recordKey);
    [self.table deselectAll:nil];
    [self.table reloadData];
    self.empty.hidden = self.records.count != 0;
    self.empty.stringValue = @[
        @"No favorites", [prefs() boolForKey:@"RememberServers"] ? @"No recent connections" : @"History off",
        @"Searching…"
    ][source];
    [self update];
}
- (void)show:(SPWorkspace *)host server:(NSDictionary *)server {
    if (!host || host.window.attachedSheet) return;
    self.host = host;
    self.request = [SPMountRequest new];
    self.panel =
        [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 508, 416)
                                   styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView
                                     backing:NSBackingStoreBuffered
                                       defer:NO];
    self.panel.titleVisibility = NSWindowTitleHidden;
    self.panel.titlebarAppearsTransparent = YES;
    self.panel.title = @"Connect to Server";
    NSTextField *title = label(@"Connect to Server", 16);
    title.font = [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
    self.entry = [NSTextField textFieldWithString:server[@"address"] ?: @""];
    self.entry.placeholderString = @"smb://server/share";
    self.entry.bezelStyle = NSTextFieldRoundedBezel;
    self.entry.controlSize = NSControlSizeLarge;
    self.entry.delegate = self;
    self.entry.target = self;
    self.entry.action = @selector(connect:);
    self.entry.toolTip =
        @"SMB, AFP, NFS, HTTPS WebDAV, SFTP or Screen Sharing. For SFTP, enter sftp://user@server/folder.";
    [self.entry setAccessibilityLabel:@"Server address"];
    [self.entry setContentHuggingPriority:180 forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.add = iconButton(@"star", @"Save address and connection options", self, @selector(save:));
    self.remove = iconButton(@"minus.circle", @"Remove selected server", self, @selector(remove:));
    self.clear = [NSButton buttonWithTitle:@"Clear Recent" target:self action:@selector(clearRecent:)];
    self.clear.controlSize = NSControlSizeSmall;
    self.source = [NSSegmentedControl segmentedControlWithLabels:@[ @"Favorites", @"Recent", @"Nearby" ]
                                                    trackingMode:NSSegmentSwitchTrackingSelectOne
                                                          target:self
                                                          action:@selector(changeSource:)];
    self.source.selectedSegment = savedServers(@"Servers").count || !savedServers(@"RecentServers").count ? 0 : 1;
    self.table = [SPUtilityList new];
    self.table.allowsMultipleSelection = NO;
    self.table.headerView = nil;
    self.table.style = NSTableViewStyleInset;
    self.table.rowHeight = 30;
    [self.table addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"servers"]];
    self.table.delegate = self;
    self.table.dataSource = self;
    __weak SPServerSheet *weak = self;
    self.table.selectionMenu = ^{
        return [weak serverMenu];
    };
    self.table.openRows = ^{
        if (weak.source.selectedSegment != 2 && weak.connect.enabled) [weak connect:nil];
    };
    self.table.copyRows = ^{
        [weak copyAddress:nil];
    };
    [self.table setAccessibilityLabel:@"File servers"];
    NSScrollView *scroll = scroller(self.table);
    scroll.borderType = NSBezelBorder;
    self.empty = label(@"", 13, YES);
    self.empty.alignment = NSTextAlignmentCenter;
    NSView *body = [NSView new];
    pin(scroll, body);
    [body addSubview:self.empty];
    self.empty.translatesAutoresizingMaskIntoConstraints = NO;
    [self.empty.centerXAnchor constraintEqualToAnchor:body.centerXAnchor].active = YES;
    [self.empty.centerYAnchor constraintEqualToAnchor:body.centerYAnchor].active = YES;
    self.guest = [NSButton checkboxWithTitle:@"Guest" target:self action:@selector(updateOptions:)];
    self.readOnly = [NSButton checkboxWithTitle:@"Read only" target:self action:@selector(updateOptions:)];
    self.openInTab = [NSButton checkboxWithTitle:@"Open in new tab" target:nil action:nil];
    self.guest.state = [server[@"guest"] boolValue];
    self.readOnly.state = server[@"readOnly"] ? [server[@"readOnly"] boolValue] : YES;
    self.guest.toolTip = @"Use guest access if the server allows it";
    self.readOnly.toolTip = @"Browse and copy files without writing to the server";
    self.status = label(@"", 11, YES);
    self.status.lineBreakMode = NSLineBreakByTruncatingTail;
    self.spinner = [NSProgressIndicator new];
    self.spinner.style = NSProgressIndicatorStyleSpinning;
    self.spinner.controlSize = NSControlSizeSmall;
    self.spinner.displayedWhenStopped = NO;
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancel:)];
    cancel.keyEquivalent = @"\e";
    self.connect = [NSButton buttonWithTitle:@"Connect" target:self action:@selector(connect:)];
    self.connect.keyEquivalent = @"\r";
    NSImageView *network = iconView(symbol(@"network"));
    network.contentTintColor = NSColor.controlAccentColor;
    [network.widthAnchor constraintEqualToConstant:19].active = YES;
    NSStackView *box = stack(
        @[
            stack(@[ network, title, [NSView new] ], NO, 8), stack(@[ self.entry, self.add ]),
            stack(@[ self.source, [NSView new], self.clear, self.remove ]), body,
            stack(@[ self.readOnly, self.guest, [NSView new], self.openInTab ], NO, 16), self.status,
            stack(@[ self.spinner, [NSView new], cancel, self.connect ])
        ],
        YES, 12, 20);
    box.edgeInsets = NSEdgeInsetsMake(22, 20, 16, 20);
    pin(box, self.panel.contentView);
    [self reload];
    [host.window beginSheet:self.panel
          completionHandler:^(NSModalResponse response) {
              [self stopDiscovery];
              [self.request cancel];
              self.panel = nil;
              if (response != NSModalResponseOK || !self.host) return;
              [spiralApp() refreshVolumes];
              BOOL tab = self.openInTab.state == NSControlStateValueOn;
              for (NSURL *url in self.result) {
                  if (tab)
                      [spiralApp() open:url tab:YES state:nil];
                  else {
                      [self.host.active go:url];
                      [self.host.active focus];
                  }
                  tab = YES;
              }
          }];
    [self.panel makeFirstResponder:self.entry];
    [self.entry selectText:nil];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return self.records.count;
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    NSDictionary *record = self.records[row];
    NSString *name = record[@"title"] ?: [record[@"address"] stringByRemovingPercentEncoding] ?: record[@"address"];
    NSImageView *icon =
        iconView(symbol(record[@"title"] ? @"desktopcomputer" : @"externaldrive.connected.to.line.below")
                     ?: symbol(@"network"));
    icon.contentTintColor = NSColor.controlAccentColor;
    [icon.widthAnchor constraintEqualToConstant:20].active = YES;
    NSTextField *address = label(name, 13);
    [address setContentHuggingPriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSString *flags = [record[@"guest"] boolValue] ? @"Guest" : @"";
    if ([record[@"readOnly"] boolValue]) flags = flags.length ? @"Guest  ·  Read only" : @"Read only";
    return stack(@[ icon, address, label(flags, 11, YES) ], NO, 9);
}
- (void)tableViewSelectionDidChange:(NSNotification *)note {
    NSInteger row = self.table.selectedRow;
    if (row < 0 || (NSUInteger)row >= self.records.count) {
        self.remove.enabled = NO;
        return;
    }
    [self stopResolve];
    NSDictionary *record = self.records[row];
    self.status.stringValue = @"";
    if (record[@"title"]) {
        DNSServiceRef ref = nullptr;
        self.entry.stringValue = @"";
        self.readOnly.state = NSControlStateValueOn;
        self.guest.state = NSControlStateValueOff;
        DNSServiceErrorType error = DNSServiceResolve(
            &ref, 0, [record[@"interface"] unsignedIntValue], [record[@"title"] UTF8String],
            [record[@"type"] UTF8String], [record[@"domain"] UTF8String], resolved, (__bridge void *)self);
        if (!error) error = DNSServiceSetDispatchQueue(ref, dispatch_get_main_queue());
        if (!error)
            self.resolve = ref;
        else {
            if (ref) DNSServiceRefDeallocate(ref);
            self.status.hidden = NO;
            self.status.stringValue = @"Couldn’t find this server.";
        }
    } else {
        self.entry.stringValue = record[@"address"];
        self.guest.state = [record[@"guest"] boolValue];
        self.readOnly.state = [record[@"readOnly"] boolValue];
    }
    [self update];
}
- (void)copyAddress:(id)sender {
    if (self.table.selectedRow >= 0 && !self.resolve)
        copyText(serverAddress(self.entry.stringValue).absoluteString);
}
- (void)editAddress:(id)sender {
    [self.panel makeFirstResponder:self.entry];
    [self.entry selectText:nil];
}
- (NSMenu *)serverMenu {
    if (self.request.connecting || self.handingOff) return nil;
    NSMenu *menu = [NSMenu new];
    BOOL selected = self.table.selectedRow >= 0;
    if (selected && self.connect.enabled)
        addAction(menu, @"connect", @"Connect", @"network", @selector(connect:), self);
    if (selected && !self.resolve && serverAddress(self.entry.stringValue)) {
        addAction(menu, @"editAddress", @"Edit Address…", @"pencil", @selector(editAddress:), self);
        addAction(menu, @"copyAddress", @"Copy Server Address", @"link", @selector(copyAddress:), self)
            .keyEquivalent = @"c";
        if (self.add.enabled) addAction(menu, @"saveServer", self.add.toolTip, @"star", @selector(save:), self);
    }
    if (self.remove.enabled || (!self.clear.hidden && self.clear.enabled)) {
        if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
        if (self.remove.enabled)
            addAction(menu, @"removeServer",
                      self.source.selectedSegment == 1 ? @"Remove from Recent" : @"Remove from Favorites",
                      @"minus.circle", @selector(remove:), self);
        if (!self.clear.hidden && self.clear.enabled)
            addAction(menu, @"clearRecent", @"Clear Recent", @"clock.arrow.circlepath", @selector(clearRecent:),
                      self);
    }
    return menu.numberOfItems ? menu : nil;
}
- (void)controlTextDidChange:(NSNotification *)note {
    [self stopResolve];
    [self.table deselectAll:nil];
    self.readOnly.state = NSControlStateValueOn;
    self.guest.state = NSControlStateValueOff;
    self.status.stringValue = @"";
    [self update];
}
- (void)updateOptions:(id)sender {
    [self update];
}
- (void)update {
    NSURL *url = serverAddress(self.entry.stringValue);
    BOOL busy = self.request.connecting || self.handingOff;
    BOOL saved = url && [[savedServers(@"Servers") valueForKey:@"address"] containsObject:url.absoluteString];
    self.add.image = symbol(saved ? @"star.fill" : @"star");
    self.add.toolTip = saved ? @"Update saved options" : @"Add to Favorites";
    self.add.enabled = self.connect.enabled = serverConnectionAllowed(url) && !busy && !self.resolve;
    self.clear.hidden = self.source.selectedSegment != 1 || !self.records.count;
    self.clear.enabled = !busy;
    self.remove.enabled = self.table.selectedRow >= 0 && self.source.selectedSegment != 2 && !busy;
    self.entry.enabled = self.source.enabled = self.table.enabled = !busy;
    BOOL sftp = [url.scheme isEqual:@"sftp"];
    BOOL external = sftp && apps::current()[@"sftp"];
    self.connect.title = external || [url.scheme isEqual:@"vnc"] ? @"Continue…" : @"Connect";
    self.readOnly.title = external ? @"Read only in Spiral" : @"Read only";
    self.readOnly.enabled = !busy && ![url.scheme isEqual:@"vnc"];
    self.guest.enabled = self.openInTab.enabled = self.readOnly.enabled && !sftp;
    if (!busy && !self.resolve && url) {
        self.status.stringValue = [url.scheme isEqual:@"http"] ? @"HTTPS required"
                                  : [@[ @"smb", @"afp", @"nfs", @"vnc" ] containsObject:url.scheme]
                                      ? @"Encryption depends on the server"
                                      : @"";
    }
    if (busy || self.resolve)
        [self.spinner startAnimation:nil];
    else
        [self.spinner stopAnimation:nil];
    if (!url && self.entry.stringValue.length && !busy && !self.resolve)
        self.status.stringValue = @"Invalid server address";
    self.status.hidden = !self.status.stringValue.length;
    self.status.toolTip = self.status.stringValue;
}
- (void)save:(id)sender {
    NSURL *url = serverAddress(self.entry.stringValue);
    if (!serverConnectionAllowed(url)) return;
    saveServer(@"Servers", url, self.readOnly.state, self.guest.state, NO);
    self.source.selectedSegment = 0;
    [self changeSource:nil];
    [spiralApp() reloadSidebars];
}
- (void)clearRecent:(id)sender {
    [prefs() removeObjectForKey:@"RecentServers"];
    [self reload];
}
- (void)remove:(id)sender {
    NSInteger row = self.table.selectedRow;
    if (row < 0 || (NSUInteger)row >= self.records.count || self.source.selectedSegment == 2) return;
    saveServer(self.recordKey, serverAddress(self.records[row][@"address"]), NO, NO, YES);
    [self reload];
    [spiralApp() reloadSidebars];
}
- (void)openClient:(NSURL *)address choice:(NSDictionary *)choice {
    if (!serverConnectionAllowed(address) || !commandIn(address.scheme, {@"sftp", @"vnc"})) return;
    BOOL sftp = [address.scheme isEqual:@"sftp"];
    BOOL readOnly = self.readOnly.state == NSControlStateValueOn;
    self.handingOff = YES;
    [self update];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSURL *application = apps::tool(address.scheme, choice);
        NSString *name = choice[@"name"] ?: leaf(application).stringByDeletingPathExtension;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self.panel.sheetParent || !self.handingOff) return;
            self.handingOff = NO;
            [self update];
            NSAlert *confirm = [NSAlert new];
            if (application) {
                confirm.messageText = [NSString stringWithFormat:@"Open this address in %@?", name];
                NSString *notice =
                    sftp
                        ? @"This app receives the address and controls sign-in, host verification and write "
                          @"access. Spiral can enforce read-only access only in its own browser."
                        : @"Use a trusted network or VPN. The screen sharing app controls sign-in and encryption.";
                confirm.informativeText = [NSString stringWithFormat:@"%@\n\n%@", address.absoluteString, notice];
            } else {
                confirm.messageText = @"No app available for this connection";
                confirm.informativeText = apps::unavailable(choice);
            }
            [confirm addButtonWithTitle:@"Cancel"];
            if (sftp) [confirm addButtonWithTitle:readOnly ? @"Use Spiral Read-Only" : @"Use Spiral"];
            if (application) [confirm addButtonWithTitle:@"Open in App"];
            [confirm
                beginSheetModalForWindow:self.panel
                       completionHandler:^(NSModalResponse response) {
                           if (!self.panel.sheetParent || ![address isEqual:serverAddress(self.entry.stringValue)])
                               return;
                           if (sftp && response == NSAlertSecondButtonReturn) {
                               [self cancel:nil];
                               showSFTP([[SPSFTP alloc] initWithAddress:address readOnly:readOnly]);
                               return;
                           }
                           if (!application ||
                               response != (sftp ? NSAlertThirdButtonReturn : NSAlertSecondButtonReturn))
                               return;
                           self.handingOff = YES;
                           [self update];
                           NSWorkspaceOpenConfiguration *config = NSWorkspaceOpenConfiguration.configuration;
                           config.addsToRecentItems = NO;
                           [desktop() openURLs:@[ address ]
                               withApplicationAtURL:application
                                      configuration:config
                                  completionHandler:^(NSRunningApplication *, NSError *error) {
                                      dispatch_async(dispatch_get_main_queue(), ^{
                                          if (!self.panel.sheetParent) return;
                                          self.handingOff = NO;
                                          if (error) {
                                              [self update];
                                              self.status.hidden = NO;
                                              self.status.stringValue = self.status.toolTip =
                                                  error.localizedDescription;
                                          } else
                                              [self cancel:nil];
                                      });
                                  }];
                       }];
        });
    });
}
- (void)connect:(id)sender {
    NSURL *address = serverAddress(self.entry.stringValue);
    if (!serverConnectionAllowed(address) || self.request.connecting || self.handingOff || self.resolve) {
        [self update];
        return;
    }
    if (self.source.selectedSegment == 2) {
        self.source.selectedSegment = 1;
        [self changeSource:nil];
    }
    [self stopDiscovery];
    BOOL readOnly = self.readOnly.state == NSControlStateValueOn;
    BOOL guest = self.guest.state == NSControlStateValueOn;
    NSDictionary *client = apps::externalClient(address, apps::current());
    if (client) {
        [self openClient:address choice:client];
        return;
    }
    if ([address.scheme isEqual:@"sftp"]) {
        [self cancel:nil];
        showSFTP([[SPSFTP alloc] initWithAddress:address readOnly:readOnly]);
        return;
    }
    self.request.volumes = spiralApp().volumes;
    self.status.hidden = NO;
    self.status.stringValue = [NSString stringWithFormat:@"Connecting to %@…", address.host];
    __weak SPServerSheet *weak = self;
    [self.request start:address
               readOnly:readOnly
                  guest:guest
             completion:^(NSArray<NSURL *> *mounts, NSError *error) {
                 SPServerSheet *sheet = weak;
                 if (!sheet.panel.sheetParent) return;
                 if (error) {
                     if (error.code == ESTALE) [spiralApp() refreshVolumes];
                     [sheet update];
                     sheet.status.hidden = NO;
                     sheet.status.stringValue = error.localizedDescription;
                     sheet.status.toolTip = sheet.status.stringValue;
                     return;
                 }
                 saveServer(@"RecentServers", address, readOnly, guest, NO);
                 sheet.result = mounts;
                 [sheet.panel.sheetParent endSheet:sheet.panel returnCode:NSModalResponseOK];
             }];
    [self update];
}
- (void)cancel:(id)sender {
    self.handingOff = NO;
    [self.request cancel];
    [self stopDiscovery];
    [self.panel.sheetParent endSheet:self.panel returnCode:NSModalResponseCancel];
}
@end

@implementation SPWorkspace (Servers)
- (void)connectServer:(NSDictionary *)server {
    [[SPServerSheet new] show:self server:server];
}
- (void)copyServerLocations:(NSArray<NSString *> *)paths {
    NSMutableArray *addresses = [NSMutableArray new];
    for (NSString *path in paths) {
        NSDictionary *mount = volumeContaining(spiralApp().volumes, path);
        NSString *location = serverLocation(mount[@"address"], mount[@"path"], path);
        if (!location) {
            [self alert:@"Server address unavailable"
                 detail:@"Choose items on a mounted file share with a known server address."];
            return;
        }
        [addresses addObject:location];
    }
    NSPasteboard *pasteboard = spiralApp().fileBoard;
    [pasteboard clearContents];
    [pasteboard setString:[addresses componentsJoinedByString:@"\n"] forType:NSPasteboardTypeString];
}
@end
