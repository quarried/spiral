#import "browser/file_views.hpp"
#import "browser/workspace.hpp"
#import "files/reader.hpp"

@implementation SPColumn {
    __weak SPPane *_owner;
    NSURL *_folder;
    NSString *_selected;
    SPFolderWatch *_watch;
    NSProgress *_read;
    NSTimer *_delay;
}

- (SPPane *)owner {
    return self.pane ?: _owner;
}
- (NSURL *)folder {
    return self.pane.url ?: _folder;
}

- (void)dealloc {
    [_read cancel];
    [_delay invalidate];
}

- (NSView *)containerInPane:(SPPane *)pane {
    NSView *container = [NSView new];
    pin(browserScroller(self, pane), container);
    if (self.pane) return container;
    _notice = label(@"", 12, YES);
    _notice.alignment = NSTextAlignmentCenter;
    [_notice setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_notice setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _notice.hidden = YES;
    _notice.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:_notice];
    [NSLayoutConstraint activateConstraints:@[
        [_notice.leadingAnchor constraintEqualToAnchor:container.leadingAnchor constant:10],
        [_notice.trailingAnchor constraintEqualToAnchor:container.trailingAnchor constant:-10],
        [_notice.centerYAnchor constraintEqualToAnchor:container.centerYAnchor]
    ]];
    return container;
}

- (void)reset {
    if (!_folder && !_read && !self.numberOfRows && (!_notice || _notice.hidden)) return;
    [_read cancel];
    [_delay invalidate];
    _watch = nil;
    _folder = nil;
    _selected = nil;
    _notice.hidden = YES;
    [self showItems:@[]];
}

- (void)showDirectory:(NSURL *)folder inPane:(SPPane *)owner selected:(NSString *)path {
    if (!folder) {
        [self reset];
        return;
    }
    _owner = owner;
    if ([_folder.path isEqual:folder.path]) {
        _selected = path;
        [self refresh];
        return;
    }
    [self reset];
    _folder = folder;
    _selected = path;
    __weak SPColumn *weak = self;
    _watch = [[SPFolderWatch alloc] initWithFolder:folder
        ready:^{
            [weak refresh];
        }
        changed:^{
            [weak schedule];
        }];
}

- (void)schedule {
    [_delay invalidate];
    __weak SPColumn *weak = self;
    _delay = [NSTimer scheduledTimerWithTimeInterval:.15
                                             repeats:NO
                                               block:^(NSTimer *) {
                                                   [weak refresh];
                                               }];
}

- (void)refresh {
    [_delay invalidate];
    [_read cancel];
    __weak SPColumn *weak = self;
    _read = [_owner readChildren:_folder
                      completion:^(SPListing *listing) {
                          [weak displayListing:listing];
                      }];
}

- (void)displayListing:(SPListing *)listing {
    [self showItems:listing.items];
    _notice.hidden = listing.items.count > 0;
    _notice.stringValue = listing.problem ?: (listing.skipped ? @"Couldn’t read these items" : @"No items");
    _notice.toolTip = listing.problem;
    if (!_selected || !listing.items.count) return;
    NSUInteger index = [listing.items indexOfObjectPassingTest:^BOOL(SPNode *item, NSUInteger, BOOL *) {
        return [item.url.path isEqual:self->_selected];
    }];
    if (index != NSNotFound) {
        [self selectRowIndexes:[NSIndexSet indexSetWithIndex:index] byExtendingSelection:NO];
        [self scrollRowToVisible:index];
    }
}

- (void)otherMouseDown:(NSEvent *)event {
    if (event.buttonNumber == 2 && _owner && !self.window.attachedSheet) {
        NSInteger row = [self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
        SPNode *item = row >= 0 ? [self itemAtRow:row] : nil;
        if (item.folder) {
            [spiralApp() open:item.url tab:YES state:nil];
            return;
        }
    }
    [super otherMouseDown:event];
}
@end
