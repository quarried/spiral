#import "browser/archives.hpp"
#import "browser/utility.hpp"

@interface SPArchiveOptions : NSObject <NSOpenSavePanelDelegate>
@property(weak) NSSavePanel *panel;
@property NSPopUpButton *formats;
@property NSButton *portable;
@property NSString *format;
@end

@implementation SPArchiveOptions
- (void)installIn:(NSSavePanel *)panel {
    self.panel = panel;
    panel.delegate = self;
    self.formats = [NSPopUpButton new];
    [self.formats addItemsWithTitles:@[ @"ZIP", @"7-Zip", @"Tar + Gzip", @"Tar + XZ", @"Tar + Bzip2", @"Tar" ]];
    self.formats.target = self;
    self.formats.action = @selector(changed:);
    [self.formats setAccessibilityLabel:@"Archive format"];
    self.format = archiveFormats().firstObject;
    self.portable = [NSButton checkboxWithTitle:@"Omit Mac metadata" target:nil action:nil];
    self.portable.toolTip =
        @"Leave out Finder display settings, resource forks, extended attributes and access lists.";
    NSStackView *options =
        stack(@[ stack(@[ label(@"Format", 13), self.formats ], NO, 8), self.portable ], YES, 6, 12);
    options.edgeInsets = NSEdgeInsetsMake(8, 12, 8, 12);
    [self.formats.widthAnchor constraintGreaterThanOrEqualToConstant:148].active = YES;
    [options setFrameSize:options.fittingSize];
    panel.accessoryView = options;
}
- (void)changed:(NSPopUpButton *)sender {
    NSString *name = self.panel.nameFieldStringValue;
    NSString *suffix = [@"." stringByAppendingString:self.format];
    if ([name.lowercaseString hasSuffix:suffix]) name = [name substringToIndex:name.length - suffix.length];
    self.format = archiveFormats()[sender.indexOfSelectedItem];
    self.panel.nameFieldStringValue = [name stringByAppendingPathExtension:self.format];
}
- (BOOL)panel:(id)sender validateURL:(NSURL *)url error:(NSError **)error {
    if ([leaf(url).lowercaseString hasSuffix:[@"." stringByAppendingString:self.format]]) return YES;
    if (error)
        *error = [NSError errorWithDomain:@"Spiral"
                                     code:1
                                 userInfo:@{
                                     NSLocalizedDescriptionKey : [NSString
                                         stringWithFormat:@"Use the .%@ extension for this format.", self.format]
                                 }];
    return NO;
}
@end

// Prepare on a worker even for a single member. Both the source and the
// destination may live on network volumes.
void extractArchives(NSArray<SPNode *> *items, NSURL *folder, NSArray<NSString *> *members, NSString *revision,
                     NSWindow *window) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray *changes = [NSMutableArray new];
        NSMutableDictionary *reserved = [NSMutableDictionary new];
        NSString *problem = nil;
        NSUInteger count = members ? members.count : items.count;
        for (NSUInteger i = 0; i < count; i++) {
            SPNode *item = members ? items.firstObject : items[i];
            NSURL *destination = folder ?: item.url.URLByDeletingLastPathComponent;
            NSString *member = members[i];
            NSString *base = member ? archiveMemberPath(member).lastPathComponent : archiveStem(item.name);
            if (!base) {
                problem = @"Choose entries with valid relative paths.";
                break;
            }
            if (!reserved[destination.path]) reserved[destination.path] = [NSMutableSet new];
            NSString *name = nextName(destination, base, reserved[destination.path]);
            if (!validName(name)) {
                problem = @"Couldn’t find an available name in the destination.";
                break;
            }
            SPChange *change = [SPChange action:SPExtract node:item to:childURL(destination, name)];
            change.archiveMember = member;
            change.sourceRevision = revision ?: fileRevision(item.url);
            [changes addObject:change];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (problem) {
                NSAlert *alert = [NSAlert new];
                alert.messageText = @"Couldn’t extract these items";
                alert.informativeText = problem;
                [alert beginSheetModalForWindow:window completionHandler:nil];
            } else if (changes.count)
                [spiralApp() submit:changes title:@"Extract"];
        });
    });
}

@implementation SPWorkspace (Archives)
- (void)compressItems:(NSArray<SPNode *> *)items {
    if (!items.count) return;
    SPNode *first = items.firstObject;
    NSURL *base = first.url.URLByDeletingLastPathComponent;
    for (SPNode *item in items)
        if (![item.url.URLByDeletingLastPathComponent.path isEqual:base.path]) {
            [self alert:@"Choose items in the same folder"
                 detail:@"Use the shelf to collect files from different folders and copy them together before "
                        @"compressing."];
            return;
        }
    NSSavePanel *panel = NSSavePanel.savePanel;
    panel.title = @"Compress";
    panel.prompt = @"Compress";
    panel.directoryURL = base;
    panel.nameFieldStringValue =
        [(items.count == 1 ? first.name : @"Archive") stringByAppendingPathExtension:@"zip"];
    panel.extensionHidden = NO;
    panel.canSelectHiddenExtension = NO;
    SPArchiveOptions *options = [SPArchiveOptions new];
    [options installIn:panel];
    [panel beginSheetModalForWindow:self.window
                  completionHandler:^(NSModalResponse result) {
                      if (result != NSModalResponseOK) return;
                      NSURL *target = panel.URL;
                      BOOL portable = options.portable.state == NSControlStateValueOn;
                      NSString *format = options.format;
                      dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                          SPChange *change = [SPChange action:SPArchive node:first to:target];
                          change.archiveItems = items;
                          change.archiveFormat = format;
                          change.portableArchive = portable;
                          change.sourceRevision = fileRevision(first.url);
                          dispatch_async(dispatch_get_main_queue(), ^{
                              [spiralApp() submit:@[ change ] title:@"Compress"];
                          });
                      });
                  }];
}
- (void)extractItems:(NSArray<SPNode *> *)items chooseFolder:(BOOL)choose {
    if (choose)
        chooseDestination(self.window, self.active.url, @"Extract", ^(NSURL *folder) {
            extractArchives(items, folder, nil, nil, self.window);
        });
    else
        extractArchives(items, nil, nil, nil, self.window);
}
- (void)browseArchive:(SPNode *)item {
    showArchive(self.active, item);
}
@end
