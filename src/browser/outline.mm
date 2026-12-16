#import "browser/file_views.hpp"
#import "browser/drag.hpp"
#import "files/reader.hpp"

@interface SPBranch : NSObject
@property SPNode *folder;
@property NSArray<SPNode *> *children;
@property SPFolderWatch *watch;
@property NSProgress *task;
@end
@implementation SPBranch
- (void)dealloc {
    [_task cancel];
}
@end

@interface SPOutline : NSObject <NSOutlineViewDataSource, NSOutlineViewDelegate>
@property(weak) SPTable *table;
@property NSArray<SPNode *> *roots;
@property NSMutableDictionary<NSString *, SPBranch *> *branches;
@property BOOL restoring;
- (void)display:(NSArray<SPNode *> *)roots;
@end

@implementation SPTable (Content)
- (BOOL)showsFolders:(NSSet<NSString *> *)paths {
    for (NSString *folder in self.outline.branches)
        if ([paths containsObject:folder]) return YES;
    return NO;
}
- (void)showItems:(NSArray<SPNode *> *)items {
    if (!self.outline) {
        SPOutline *outline = [SPOutline new];
        outline.table = self;
        outline.branches = [NSMutableDictionary new];
        self.outline = outline;
        self.delegate = outline;
        self.dataSource = outline;
        self.indentationPerLevel = self.hierarchical ? 14 : 0;
    }
    [self.outline display:items ?: @[]];
}
@end

@implementation SPOutline
- (NSArray<SPNode *> *)children:(SPNode *)item {
    return item ? self.branches[item.url.path].children : self.roots;
}
- (NSInteger)outlineView:(NSOutlineView *)view numberOfChildrenOfItem:(SPNode *)item {
    return [self children:item].count;
}
- (id)outlineView:(NSOutlineView *)view child:(NSInteger)index ofItem:(SPNode *)item {
    return [self children:item][index];
}
- (BOOL)outlineView:(NSOutlineView *)view isItemExpandable:(SPNode *)item {
    return self.table.hierarchical && !self.table.pane.query.length && item.folder && !item.unavailable;
}
- (NSTableRowView *)outlineView:(NSOutlineView *)view rowViewForItem:(id)item {
    NSTableRowView *row = [view makeViewWithIdentifier:@"fileRow" owner:nil];
    if (!row) {
        row = [NSTableRowView new];
        row.identifier = @"fileRow";
        row.canDrawSubviewsIntoLayer = YES;
    }
    return row;
}
- (NSView *)outlineView:(NSOutlineView *)view viewForTableColumn:(NSTableColumn *)column item:(SPNode *)item {
    return [SPFileCell cellIn:view column:column item:item];
}
- (NSString *)outlineView:(NSOutlineView *)view
    typeSelectStringForTableColumn:(NSTableColumn *)column
                              item:(SPNode *)item {
    return item.name;
}
- (void)outlineView:(NSOutlineView *)view sortDescriptorsDidChange:(NSArray *)previous {
    [self.table.pane sortUsing:view.sortDescriptors.firstObject];
}
- (void)outlineViewSelectionDidChange:(NSNotification *)note {
    [self.table.pane sync];
}
- (id<NSPasteboardWriting>)outlineView:(NSOutlineView *)view pasteboardWriterForItem:(SPNode *)item {
    return fileWriter(item);
}
- (NSDragOperation)outlineView:(NSOutlineView *)view
                  validateDrop:(id<NSDraggingInfo>)info
                  proposedItem:(SPNode *)item
            proposedChildIndex:(NSInteger)index {
    if (!item.folder) item = index == NSOutlineViewDropOnItemIndex ? [view parentForItem:item] : nil;
    [view setDropItem:item dropChildIndex:NSOutlineViewDropOnItemIndex];
    return validateFileDrop(info, item.url ?: self.table.folder);
}
- (BOOL)outlineView:(NSOutlineView *)view
         acceptDrop:(id<NSDraggingInfo>)info
               item:(SPNode *)item
         childIndex:(NSInteger)index {
    return acceptFileDrop(info, item.folder ? item.url : self.table.folder, self.table.owner);
}

- (void)display:(NSArray<SPNode *> *)roots {
    // Reuse the visible children while their fresh listing is read. This also
    // keeps a nested selection stable during sorting or a root-folder refresh.
    NSDictionary *previous = self.branches.copy;
    self.restoring = YES;
    if (previous.count) [self.table collapseItem:nil collapseChildren:YES];
    [self.branches removeAllObjects];
    self.roots = roots;
    [self.table reloadData];
    if (previous.count && !self.table.pane.query.length) [self restore:previous under:nil];
    self.restoring = NO;
}

- (void)restore:(NSDictionary<NSString *, SPBranch *> *)previous under:(SPNode *)folder {
    for (SPNode *item in [self children:folder]) {
        if (!item.folder) continue;
        SPBranch *old = previous[item.url.path];
        if (!old || ![item.identity isEqual:old.folder.identity]) continue;
        SPBranch *branch = [self addBranch:item];
        branch.children = old.children;
        [self.table expandItem:item];
        [self restore:previous under:item];
        [self load:branch];
    }
}

- (SPBranch *)addBranch:(SPNode *)node {
    SPBranch *branch = [SPBranch new];
    branch.folder = node;
    self.branches[node.url.path] = branch;
    __weak SPOutline *weak = self;
    __weak SPBranch *observed = branch;
    branch.watch = [[SPFolderWatch alloc] initWithFolder:node.url
                                                 changed:^{
                                                     [weak load:observed];
                                                 }];
    return branch;
}
- (void)outlineViewItemDidExpand:(NSNotification *)note {
    if (self.restoring) return;
    SPNode *folder = note.userInfo[@"NSObject"];
    if (folder) [self load:[self addBranch:folder]];
}

- (void)removeSubtree:(SPNode *)folder {
    NSString *prefix = [folder.url.path stringByAppendingString:@"/"];
    for (NSString *path in self.branches.allKeys)
        if ([path hasPrefix:prefix]) [self.branches removeObjectForKey:path];
}
- (void)outlineViewItemDidCollapse:(NSNotification *)note {
    if (self.restoring) return;
    SPNode *folder = note.userInfo[@"NSObject"];
    if (!folder) return;
    [self removeSubtree:folder];
    [self.branches removeObjectForKey:folder.url.path];
    [self.table.pane sync];
}

- (void)load:(SPBranch *)branch {
    if (!branch) return;
    [branch.task cancel];
    __weak SPOutline *weak = self;
    __weak SPBranch *requested = branch;
    branch.task =
        [self.table.pane readChildren:branch.folder.url
                           completion:^(SPListing *listing) {
                               SPOutline *outline = weak;
                               SPBranch *current = requested;
                               if (!outline || !current || ![outline.table isItemExpanded:current.folder]) return;
                               [outline update:current listing:listing];
                           }];
}
- (void)update:(SPBranch *)branch listing:(SPListing *)listing {
    SPNode *folder = branch.folder;
    SPPane *pane = self.table.pane;
    if (listing.problem) {
        [self.table collapseItem:folder];
        if (!pane.host.window.attachedSheet) [pane.host alert:folder.name detail:listing.problem];
        return;
    }
    NSArray *selection = pathsOf(pane.chosen);
    NSDictionary *previous = self.branches.copy;
    [self removeSubtree:folder];
    self.restoring = YES;
    branch.children = listing.items;
    [self.table reloadItem:folder reloadChildren:YES];
    if (previous.count > 1) [self restore:previous under:folder];
    self.restoring = NO;
    [pane selectPaths:selection];
}
@end
