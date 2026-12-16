#import "browser/forms.hpp"
#import "browser/context.hpp"
#import "files/details.hpp"
#import "files/verification.hpp"

BOOL writeClipboard(NSString *key, NSArray<SPNode *> *items, NSURL *base) {
    SPApplication *app = spiralApp();
    NSPasteboard *pb = app.fileBoard;
    if ([key isEqual:@"shell"]) {
        NSMutableArray *quoted = [NSMutableArray new];
        for (NSString *path in items.count ? pathsOf(items) : @[ base.path ]) {
            NSString *escaped = [path stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"];
            [quoted addObject:[NSString stringWithFormat:@"'%@'", escaped]];
        }
        [pb clearContents];
        [pb setString:[quoted componentsJoinedByString:@" "] forType:NSPasteboardTypeString];
    } else if ([key isEqual:@"copy"] || [key isEqual:@"cut"]) {
        items = topLevelItems(items);
        [pb clearContents];
        if ([pb writeObjects:[items valueForKey:@"url"]]) {
            app.cut = [key isEqual:@"cut"];
            app.cutCount = pb.changeCount;
            app.clipboard = items;
        }
    } else if ([key isEqual:@"path"] || [key isEqual:@"names"]) {
        NSArray *values = [key isEqual:@"names"] ? [items valueForKey:@"name"]
                          : items.count          ? pathsOf(items)
                                                 : @[ base.path ];
        [pb clearContents];
        [pb setString:[values componentsJoinedByString:@"\n"] forType:NSPasteboardTypeString];
    } else
        return NO;
    return YES;
}

// Even a name collision check can block for seconds on a sleeping volume.
using PlanFiles = NSArray<SPChange *> * (^)(NSString **);
using CommitPlan = void (^)(NSArray<SPChange *> *);
static void prepareChanges(SPWorkspace *host, NSString *title, PlanFiles plan, CommitPlan commit,
                           NSProgress *check = nil) {
    __block NSAlert *checking = nil;
    __block dispatch_block_t ready = nil;
    if (check) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 350 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (host.trashCheck != check || check.cancelled || host.window.attachedSheet) return;
            checking = [NSAlert new];
            checking.messageText = @"Checking items…";
            checking.informativeText =
                @"Spiral is checking folder contents before asking you to move anything to Trash.";
            NSProgressIndicator *progress = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0, 0, 256, 12)];
            progress.indeterminate = YES;
            [progress startAnimation:nil];
            checking.accessoryView = progress;
            [checking addButtonWithTitle:@"Cancel"].keyEquivalent = @"\e";
            [checking beginSheetModalForWindow:host.window
                             completionHandler:^(NSModalResponse response) {
                                 if (response != NSModalResponseOK) [check cancel];
                                 if (host.trashCheck == check) host.trashCheck = nil;
                                 if (ready && !check.cancelled) ready();
                             }];
        });
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *problem = nil;
        NSArray *changes = plan(&problem);
        dispatch_async(dispatch_get_main_queue(), ^{
            ready = ^{
                if (check.cancelled || ![spiralApp().windows containsObject:host]) return;
                if (changes)
                    commit(changes);
                else
                    [host alert:title detail:problem];
            };
            if (checking) {
                [checking.window.sheetParent endSheet:checking.window returnCode:NSModalResponseOK];
            } else {
                if (check && host.trashCheck == check) host.trashCheck = nil;
                ready();
            }
        });
    });
}

@implementation SPWorkspace (FileActions)
- (void)confirm:(NSString *)title
         detail:(NSString *)detail
         accept:(NSString *)accept
         action:(dispatch_block_t)action {
    NSAlert *sheet = [NSAlert new];
    sheet.messageText = title;
    sheet.informativeText = detail;
    [sheet addButtonWithTitle:@"Cancel"];
    NSButton *ok = [sheet addButtonWithTitle:accept];
    ok.hasDestructiveAction = [accept containsString:@"Trash"];
    [sheet beginSheetModalForWindow:self.window
                  completionHandler:^(NSModalResponse response) {
                      if (response == NSAlertSecondButtonReturn) action();
                  }];
}
- (void)organize:(NSArray<SPNode *> *)items byDate:(BOOL)date inFolder:(NSURL *)base {
    __block NSString *title, *detail;
    prepareChanges(
        self, @"Can’t organize these files",
        ^NSArray *(NSString **problem) {
            NSMutableDictionary<NSString *, NSMutableArray<SPNode *> *> *groups = [NSMutableDictionary new];
            NSDateFormatter *month = [NSDateFormatter new];
            month.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
            month.dateFormat = @"yyyy-MM";
            for (SPNode *node in items) {
                NSString *name =
                    date ? [month stringFromDate:node.modified] : node.name.pathExtension.uppercaseString;
                if (!name.length || !validName(name)) name = @"Other";
                if (!groups[name]) groups[name] = [NSMutableArray new];
                [groups[name] addObject:node];
            }
            NSMutableSet *reserved = [NSMutableSet new];
            NSMutableArray *changes = [NSMutableArray new], *lines = [NSMutableArray new];
            for (NSString *group in
                 [groups.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
                NSString *name = nextName(base, group, reserved);
                if (!validName(name)) {
                    *problem = [@"Choose a shorter extension for " stringByAppendingString:group];
                    return nil;
                }
                NSURL *folder = childURL(base, name);
                NSArray *grouped = planGroup(groups[group], folder, problem);
                if (!grouped) return nil;
                [changes addObjectsFromArray:grouped];
                if (lines.count < 8)
                    [lines
                        addObject:[NSString stringWithFormat:@"%@   ·   %@", name, number(groups[group].count)]];
            }
            if (groups.count > lines.count)
                [lines addObject:[NSString
                                     stringWithFormat:@"and %@ more folders", number(groups.count - lines.count)]];
            title = [NSString
                stringWithFormat:@"Move %@ files into %@ new folders?", number(items.count), number(groups.count)];
            detail = [NSString stringWithFormat:@"%@ in %@\n\n%@", date ? @"By month modified" : @"By extension",
                                                base.path, [lines componentsJoinedByString:@"\n"]];
            return changes;
        },
        ^(NSArray<SPChange *> *changes) {
            [self confirm:title
                   detail:detail
                   accept:@"Organize"
                   action:^{
                       [spiralApp() submit:changes title:@"Organize"];
                   }];
        });
}
- (void)manage:(NSString *)key context:(SPFileContext *)context {
    SPApplication *app = spiralApp();
    SPPane *pane = context.pane ?: self.active;
    NSArray<SPNode *> *items = context.items;
    if (writeClipboard(key, items, context.directory)) return;
    SPNode *one = items.firstObject;
    NSPasteboard *pb = app.fileBoard;
    NSURL *base = context.directory;
    if (items.count == 1 && commandIn(key, {@"group", @"byExtension", @"byDate"}))
        base = one.url.URLByDeletingLastPathComponent;
    if (context.contextual &&
        commandIn(key, {@"paste", @"pasteMove", @"folder", @"file", @"copyShelf", @"moveShelf"}))
        base = context.target;
    if ([key isEqual:@"evict"] || [key isEqual:@"download"]) {
        BOOL remove = [key isEqual:@"evict"];
        dispatch_block_t run = ^{
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSString *problem = changeDownload(one, remove);
                SPChange *change = [SPChange action:SPAttribute node:one to:nil];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (problem)
                        [self alert:remove ? @"Couldn’t remove download" : @"Couldn’t download file"
                             detail:problem];
                    [app reconcile:@[ change ] owner:nil];
                });
            });
        };
        if (remove)
            [self confirm:[NSString stringWithFormat:@"Remove the download of “%@”?", one.name]
                   detail:@"The file will stay in iCloud Drive. You’ll need an internet connection to download it "
                          @"again."
                   accept:@"Remove Download"
                   action:run];
        else
            run();
    } else if ([key isEqual:@"byExtension"] || [key isEqual:@"byDate"]) {
        [self organize:items byDate:[key isEqual:@"byDate"] inFolder:base];
    } else if ([key isEqual:@"undo"] || [key isEqual:@"redo"]) {
        SPHistoryStep *step = [key isEqual:@"undo"] ? app.transfers.undo : app.transfers.redo;
        dispatch_block_t run = ^{
            [app submitStep:step];
        };
        for (SPChange *change in step.changes)
            if (change.action == SPTrash) {
                [self confirm:@"Move created items to Trash?"
                       detail:@"Spiral will stop if it finds changes to the items it created."
                       accept:@"Move to Trash"
                       action:run];
                return;
            }
        run();
    } else if ([key isEqual:@"paste"] || [key isEqual:@"pasteMove"]) {
        BOOL internal = app.clipboard && app.cutCount == pb.changeCount;
        BOOL move = (internal && app.cut) || [key isEqual:@"pasteMove"];
        if (internal)
            [self transfer:app.clipboard to:base move:move];
        else
            [self transferURLs:[pb readObjectsForClasses:@[ NSURL.class ]
                                                 options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}]
                            to:base
                          move:move];
    } else if ([key isEqual:@"copyAcross"] || [key isEqual:@"moveAcross"]) {
        [self transfer:items to:self.other.url move:[key isEqual:@"moveAcross"]];
    } else if ([key isEqual:@"collect"]) {
        [app collectItems:items];
    } else if ([key isEqual:@"clearShelf"] || [key isEqual:@"removeShelf"]) {
        if ([key isEqual:@"clearShelf"])
            [app.shelf removeAllObjects];
        else
            [app.shelf removeObjectsInArray:items];
        [app reloadSidebars];
    } else if ([key isEqual:@"shelf"]) {
        [app showShelf];
    } else if ([key hasSuffix:@"Shelf"]) {
        [self transfer:app.shelf.copy to:base move:[key isEqual:@"moveShelf"]];
    } else if ([key isEqual:@"putBack"]) {
        [app reviewPutBack:[app.transfers restoresFor:items requireAll:YES] inWindow:self.window];
    } else if ([key isEqual:@"trash"]) {
        if (self.trashCheck) return;
        NSProgress *check = self.trashCheck = [NSProgress discreteProgressWithTotalUnitCount:1];
        prepareChanges(
            self, @"Couldn’t prepare these items",
            ^NSArray *(NSString **problem) {
                NSMutableArray *changes = [NSMutableArray new];
                for (SPNode *node in topLevelItems(items)) {
                    if (check.cancelled) return nil;
                    SPChange *change = [SPChange action:SPTrash node:node to:nil];
                    change.sourceRevision = fileRevision(node.url);
                    BOOL directory = node.folder || node.package;
                    if (directory)
                        change.childrenRevision = contentsRevision(node.url, ^BOOL {
                            return check.cancelled;
                        });
                    if (!change.sourceParentIdentity || !change.sourceRevision ||
                        (directory && !change.childrenRevision) ||
                        ![node.identity isEqual:fileIdentity(node.url)]) {
                        *problem = [@"This item changed or moved. " stringByAppendingString:node.url.path];
                        return nil;
                    }
                    [changes addObject:change];
                }
                return changes;
            },
            ^(NSArray<SPChange *> *changes) {
                NSString *subject = changes.count == 1
                                        ? [NSString stringWithFormat:@"“%@”", leaf(changes.firstObject.source)]
                                        : [number(changes.count) stringByAppendingString:@" items"];
                [self confirm:[NSString stringWithFormat:@"Move %@ to Trash?", subject]
                       detail:changes.count == 1
                                  ? changes.firstObject.source.path
                                  : @"Folders include their contents. You can undo verified moves in this session."
                       accept:@"Move to Trash"
                       action:^{
                           [app submit:changes title:@"Move to Trash"];
                       }];
            },
            check);
    } else if ([key isEqual:@"tags"]) {
        editTags(self.window, items);
    } else if ([key isEqual:@"duplicate"] || [key isEqual:@"alias"] || [key isEqual:@"link"]) {
        SPAction action = [key isEqual:@"alias"] ? SPAlias : [key isEqual:@"link"] ? SPLink : SPCopy;
        prepareChanges(
            self, @"Can’t create these items",
            ^NSArray *(NSString **problem) {
                return planDuplicates(action == SPCopy ? topLevelItems(items) : items, action, problem);
            },
            ^(NSArray<SPChange *> *changes) {
                [app submit:changes title:specFor(key).title];
            });
    } else if ([key isEqual:@"rename"] && context.selection && [items isEqual:pane.chosen] && [pane beginRename]) {
        return;
    } else if ([key isEqual:@"rename"] && items.count > 1) {
        [self renameBatch:items];
    } else if ([@[ @"folder", @"group", @"file", @"rename" ] containsObject:key]) {
        BOOL group = [key isEqual:@"group"], rename = [key isEqual:@"rename"], file = [key isEqual:@"file"];
        NSString *title = rename ? @"Rename" : file ? @"New Text File" : @"New Folder";
        NSString *initial = rename ? one.name : file ? @"Untitled.txt" : @"Untitled Folder";
        NSURL *parent = rename ? one.url.URLByDeletingLastPathComponent : base;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *identity = directoryIdentity(parent);
            NSString *suggestion = rename ? initial : nextName(parent, initial, nil);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (![app.windows containsObject:self] || self.window.attachedSheet) return;
                if (!identity) return [self alert:@"Folder unavailable" detail:parent.path];
                [self prompt:title
                       initial:suggestion
                        accept:rename ? title : @"Create"
                    completion:^(NSString *name) {
                        if (!validName(name)) {
                            [self alert:@"Invalid name" detail:@"Choose a single file name without a slash."];
                            return;
                        }
                        if (rename && [name isEqual:one.name]) return;
                        NSURL *dest = childURL(parent, name);
                        prepareChanges(
                            self, @"Can’t create this item",
                            ^NSArray *(NSString **problem) {
                                NSArray<SPChange *> *changes = group ? planGroup(items, dest, problem)
                                                                     : @[ [SPChange action:rename ? SPMove
                                                                                           : file ? SPFile
                                                                                                  : SPFolder
                                                                                      node:rename ? one : nil
                                                                                        to:dest] ];
                                if (changes && ![identity isEqual:changes.firstObject.parentIdentity]) {
                                    *problem = @"The folder changed. Refresh and try again.";
                                    return nil;
                                }
                                return changes;
                            },
                            ^(NSArray<SPChange *> *changes) {
                                if (group)
                                    for (SPChange *move in changes) {
                                        if (move.action != SPMove ||
                                            [leaf(move.source) isEqual:leaf(move.destination)])
                                            continue;
                                        [self
                                            confirm:@"Keep items with matching names?"
                                             detail:[NSString stringWithFormat:
                                                                  @"Spiral will give each item a unique name in "
                                                                  @"“%@”. For example, “%@” becomes “%@”.",
                                                                  name, leaf(move.source), leaf(move.destination)]
                                             accept:@"Keep Both"
                                             action:^{
                                                 [app submit:changes title:title];
                                             }];
                                        return;
                                    }
                                [app submit:changes title:title];
                            });
                    }];
            });
        });
    }
}
@end
