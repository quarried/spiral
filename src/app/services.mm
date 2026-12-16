#import "browser/context.hpp"
#import "storage/analyzer.hpp"

namespace {
NSArray<NSPasteboardType> *sendTypes() {
    static NSArray *types = @[ NSPasteboardTypeFileURL, NSPasteboardTypeURL, NSPasteboardTypeString ];
    return types;
}

SPFileContext *serviceSelection(SPApplication *app) {
    NSWindow *window = commandWindow();
    if (!window || window.attachedSheet || editingText()) return nil;
    SPAnalyzer *disk = app.analyzer;
    if (window == disk.window) {
        if (disk.moving || disk.detached || !disk->selection || !disk->owner) return nil;
        SPNode *item = [SPNode new];
        item.folder = !!disk->selection->folder;
        item.url = [NSURL fileURLWithPath:native(pathOf(*disk->snapshot, *disk->owner, disk->selection))
                              isDirectory:item.folder];
        SPFileContext *context = [SPFileContext items:@[ item ]
                                            directory:item.url.URLByDeletingLastPathComponent
                                                 pane:nil];
        uint64_t inode = disk->selection->inode;
        context.checkTarget = ^BOOL {
            return disk->selection && disk->selection->inode == inode &&
                   [native(pathOf(*disk->snapshot, *disk->owner, disk->selection)) isEqual:item.url.path] &&
                   stillMatches(*disk->snapshot, *disk->owner, *disk->selection);
        };
        return context;
    }
    SPFileContext *focused = focusedContext(@"copy");
    if (focused) return focused;
    if (window != app.current.window || window.firstResponder == app.current.sidebar) return nil;
    return [SPFileContext selection:app.current.active];
}
}

@implementation SPApplication (Services)
- (void)registerServices {
    [NSApp registerServicesMenuSendTypes:sendTypes() returnTypes:@[]];
    NSApp.servicesProvider = self;
}
- (id)validRequestorForSendType:(NSPasteboardType)sendType returnType:(NSPasteboardType)returnType {
    if (returnType.length || ![sendTypes() containsObject:sendType]) return nil;
    SPFileContext *context = serviceSelection(self);
    return context.items.count ? context : nil;
}
@end

@implementation SPFileContext (Services)
- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)board types:(NSArray<NSPasteboardType> *)types {
    if (!self.items.count || (self.checkTarget && !self.checkTarget())) return NO;
    BOOL urls = [types containsObject:NSPasteboardTypeFileURL] || [types containsObject:NSPasteboardTypeURL];
    if (!urls && ![types containsObject:NSPasteboardTypeString]) return NO;
    NSMutableArray *files = [NSMutableArray arrayWithCapacity:self.items.count];
    for (SPNode *item in self.items) {
        if (!item.url.isFileURL || (item.identity && ![fileIdentity(item.url) isEqual:item.identity])) return NO;
        [files addObject:item.url];
    }
    [board clearContents];
    if (urls) return [board writeObjects:files];
    return [board setString:[[files valueForKey:@"path"] componentsJoinedByString:@"\n"]
                    forType:NSPasteboardTypeString];
}
@end
