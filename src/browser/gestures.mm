#import "browser/workspace.hpp"

BOOL historyGesture(SPPane *pane, BOOL back) {
    if (!pane || pane.host.window.attachedSheet || !(back ? pane.past : pane.future).count) return NO;
    [pane focus];
    [pane step:back];
    return YES;
}

BOOL pointerAction(SPPane *pane, NSEvent *event, NSInteger row) {
    if (!pane || pane.host.window.attachedSheet) return NO;
    if (event.buttonNumber == 3 || event.buttonNumber == 4) {
        if (![prefs() boolForKey:@"MouseNavigation"]) return NO;
        return historyGesture(pane, event.buttonNumber == 3);
    }
    if (event.buttonNumber != 2) return NO;
    SPNode *item = [pane itemAtRow:row];
    if (!item.folder) return NO;
    [spiralApp() open:item.url tab:YES state:nil];
    return YES;
}

BOOL pressurePreview(SPPane *pane, NSEvent *event, NSInteger row) {
    if (event.stage != 2 || ![prefs() boolForKey:@"ForceClick"] || !pane || row < 0 ||
        pane.host.window.attachedSheet)
        return NO;
    [pane focus];
    SPNode *item = [pane itemAtRow:row];
    if (!item) return NO;
    if (![pane.chosen containsObject:item]) [pane selectPaths:@[ item.url.path ]];
    if (!QLPreviewPanel.sharedPreviewPanelExists || !QLPreviewPanel.sharedPreviewPanel.visible)
        [pane.host previewSelection];
    return YES;
}

@interface SPDocumentScroll : NSScrollView
@property(weak) SPPane *pane;
@property BOOL trackingHistory;
@property CGFloat initialSize;
@property NSInteger initialDensity;
@end

@implementation SPDocumentScroll
- (void)swipeWithEvent:(NSEvent *)event {
    if (event.deltaX && [prefs() boolForKey:@"Swipe"] && historyGesture(self.pane, event.deltaX > 0)) return;
    [super swipeWithEvent:event];
}
- (void)scrollWheel:(NSEvent *)event {
    SPPane *pane = self.pane;
    CGFloat x = event.scrollingDeltaX;
    BOOL back = x > 0;
    if (self.trackingHistory) return;
    if (!pane || pane.host.window.attachedSheet || pane.mode == 3 ||
        !(event.phase & (NSEventPhaseBegan | NSEventPhaseChanged)) || !event.hasPreciseScrollingDeltas ||
        event.momentumPhase || fabs(x) < 1 || fabs(x) < 2.4 * fabs(event.scrollingDeltaY) ||
        self.documentView.frame.size.width > self.contentSize.width + 1 ||
        ![NSEvent isSwipeTrackingFromScrollEventsEnabled] || ![prefs() boolForKey:@"Swipe"] ||
        !(back ? pane.past : pane.future).count) {
        [super scrollWheel:event];
        return;
    }
    self.trackingHistory = YES;
    NSImageView *hint = iconView(symbol(back ? @"chevron.left.circle.fill" : @"chevron.right.circle.fill"));
    hint.imageScaling = NSImageScaleProportionallyUpOrDown;
    hint.contentTintColor = NSColor.controlAccentColor;
    hint.alphaValue = 0;
    [pane.body addSubview:hint];
    NSURL *start = pane.url;
    __weak SPDocumentScroll *weak = self;
    [event trackSwipeEventWithOptions:NSEventSwipeTrackingLockDirection | NSEventSwipeTrackingClampGestureAmount
             dampenAmountThresholdMin:back ? 0 : -1
                                  max:back ? 1 : 0
                         usingHandler:^(CGFloat value, NSEventPhase phase, BOOL complete, BOOL *stop) {
                             SPDocumentScroll *scroll = weak;
                             SPPane *current = scroll.pane;
                             if (!scroll.window || !current || current.url != start ||
                                 phase == NSEventPhaseCancelled) {
                                 scroll.trackingHistory = NO;
                                 [hint removeFromSuperview];
                                 *stop = YES;
                                 return;
                             }
                             CGFloat distance = fabs(value);
                             CGFloat offset =
                                 desktop().accessibilityDisplayShouldReduceMotion ? 22 : -14 + distance * 44;
                             NSSize size = current.body.bounds.size;
                             hint.frame = NSMakeRect(back ? offset : size.width - offset - 32,
                                                     size.height / 2 - 16, 32, 32);
                             hint.alphaValue = MIN(distance * 2, 1);
                             if (!complete) return;
                             scroll.trackingHistory = NO;
                             [hint removeFromSuperview];
                             if (distance > .5) historyGesture(current, back);
                         }];
}
- (void)magnify:(NSMagnificationGestureRecognizer *)gesture {
    SPPane *pane = self.pane;
    if (!pane || ![prefs() boolForKey:@"Pinch"] || pane.mode == 3 || pane.host.window.attachedSheet) return;
    if (gesture.state == NSGestureRecognizerStateBegan) {
        [pane activate];
        self.initialSize = pane.iconSize;
        self.initialDensity = pane.density;
    }
    if (self.initialSize <= 0) return;
    BOOL cancelled =
        gesture.state == NSGestureRecognizerStateCancelled || gesture.state == NSGestureRecognizerStateFailed;
    CGFloat scale = cancelled ? 0 : gesture.magnification;
    if (pane.mode == 0)
        pane.iconSize = std::clamp<CGFloat>(round(self.initialSize * (1 + scale)), 40, 160);
    else
        pane.density = std::clamp<NSInteger>(self.initialDensity + lround(scale * 4), 0, 2);
    [pane adjustItemSize];
    if (gesture.state == NSGestureRecognizerStateEnded || cancelled) {
        if (pane.chosen.count) [pane selectPaths:pathsOf(pane.chosen)];
        self.initialSize = 0;
    }
}
@end

NSScrollView *browserScroller(NSView *document, SPPane *pane) {
    SPDocumentScroll *scroll = [SPDocumentScroll new];
    scroll.pane = pane;
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.drawsBackground = NO;
    scroll.documentView = document;
    [scroll addGestureRecognizer:[[NSMagnificationGestureRecognizer alloc] initWithTarget:scroll
                                                                                   action:@selector(magnify:)]];
    return scroll;
}
