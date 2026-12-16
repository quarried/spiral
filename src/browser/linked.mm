#import "browser/linked.hpp"

@implementation SPPaneLink {
    BOOL _applying;
    NSUInteger _revision;
}
- (instancetype)initWithRoots:(NSArray<NSString *> *)roots {
    if (!(self = [super init]) || ![roots isKindOfClass:NSArray.class] || roots.count != 2) return nil;
    for (NSString *path in roots)
        if (![path isKindOfClass:NSString.class] || !path.isAbsolutePath) return nil;
    _roots = roots.copy;
    return self;
}
- (void)follow:(SPPane *)source {
    SPWorkspace *host = source.host;
    if (_applying || !host.right || (source != host.left && source != host.right)) return;
    SPPane *target = source == host.left ? host.right : host.left;
    NSUInteger index = source == host.left ? 0 : 1;
    NSString *path = source.url.path, *base = self.roots[index];
    NSUInteger revision = ++_revision;
    _pending = NO;
    _problem = nil;
    NSString *prefix = [base isEqual:@"/"] ? base : [base stringByAppendingString:@"/"];
    if (![path isEqual:base] && ![path hasPrefix:prefix]) {
        _problem = [@"Outside linked folder " stringByAppendingString:base.stringByAbbreviatingWithTildeInPath];
        [host sync];
        return;
    }
    NSURL *root = directoryURL(self.roots[1 - index]);
    NSString *relative = [path isEqual:base] ? @"" : [path substringFromIndex:prefix.length];
    NSURL *match = relative.length ? [root URLByAppendingPathComponent:relative isDirectory:YES] : root;
    if ([target.url.path isEqual:match.path]) {
        [host sync];
        return;
    }
    _pending = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // A link in either hierarchy must never take the other pane outside its root.
        NSURLRelationship relation = NSURLRelationshipOther;
        struct stat status{};
        BOOL present = lstat(match.fileSystemRepresentation, &status) == 0 && S_ISDIR(status.st_mode) &&
                       [files() getRelationship:&relation
                               ofDirectoryAtURL:root.URLByResolvingSymlinksInPath
                                    toItemAtURL:match.URLByResolvingSymlinksInPath
                                          error:nil] &&
                       relation != NSURLRelationshipOther;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (host.linked != self || self->_revision != revision || !host.right) return;
            self->_pending = NO;
            if (present && !target.editingItem && !host.window.attachedSheet) {
                self->_applying = YES;
                [target go:match];
                self->_applying = NO;
            } else {
                self->_problem = [NSString
                    stringWithFormat:present ? @"Finish editing to follow %@" : @"No matching folder at %@",
                                     match.path.stringByAbbreviatingWithTildeInPath];
            }
            [host sync];
        });
    });
}
- (void)updateIndicator:(SPPane *)pane {
    NSButton *button = pane.linkIndicator;
    button.image = symbol(_problem ? @"link.badge.plus" : @"link") ?: symbol(@"link");
    button.contentTintColor = _problem ? NSColor.systemOrangeColor : NSColor.secondaryLabelColor;
    button.toolTip =
        _problem
            ? [_problem stringByAppendingString:@"\nClick to stop linking."]
            : [NSString stringWithFormat:@"Follow matching subfolders between %@ and %@.\nClick to stop linking.",
                                         self.roots[0].stringByAbbreviatingWithTildeInPath,
                                         self.roots[1].stringByAbbreviatingWithTildeInPath];
    [button setAccessibilityLabel:_problem ?: @"Unlink pane navigation"];
}
@end
