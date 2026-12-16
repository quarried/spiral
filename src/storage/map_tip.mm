#import "storage/map_tip.hpp"
#import "common.hpp"

@implementation SPMapTip {
    NSTimer *_timer;
    NSPoint _point;
    NSArray<NSTextField *> *_lines;
    BOOL _expired;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.identifier = @"SpiralMapTip";
    _duration = 2.1;
    self.hidden = YES;
    self.material = NSVisualEffectMaterialToolTip;
    self.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    self.wantsLayer = YES;
    self.layer.cornerRadius = 9;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.masksToBounds = YES;
    [self setAccessibilityElement:NO];

    NSTextField *title = label(@"");
    title.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
    _lines = @[ title, label(@"", 11), label(@"", 11, YES) ];
    NSStackView *stackView = stack(_lines, YES, 2, 10);
    stackView.edgeInsets = NSEdgeInsetsMake(7, 10, 7, 10);
    pin(stackView, self);
    return self;
}

- (NSView *)hitTest:(NSPoint)point {
    return nil;
}

- (void)dismiss {
    [_timer invalidate];
    _timer = nil;
    _expired = NO;
    self.hidden = YES;
}

- (void)schedule:(NSTimeInterval)delay {
    __weak SPMapTip *weak = self;
    _timer = [NSTimer timerWithTimeInterval:delay
                                    repeats:NO
                                      block:^(NSTimer *) {
                                          [weak advance];
                                      }];
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
}

- (void)track:(NSPoint)point changedTarget:(BOOL)changed {
    if (self.duration <= 0) return;
    BOOL wasVisible = !self.hidden;
    if (changed) [self dismiss];
    if (_expired && hypot(point.x - _point.x, point.y - _point.y) < 4) return;
    _expired = NO;
    _point = point;
    if (!self.hidden) {
        if (NSPointInRect(point, NSInsetRect(self.frame, -5, -5))) [self position];
        return;
    }
    if (!_timer) [self schedule:wasVisible ? .11 : .32];
}

- (void)position {
    NSRect bounds = NSInsetRect(self.superview.bounds, 6, 6);
    NSSize size = self.frame.size;
    CGFloat x = std::clamp(_point.x + 12, NSMinX(bounds), MAX(NSMinX(bounds), NSMaxX(bounds) - size.width));
    CGFloat y = _point.y + 19;
    if (y + size.height > NSMaxY(bounds)) y = _point.y - size.height - 12;
    [self setFrameOrigin:NSMakePoint(round(x), round(MAX(NSMinY(bounds), y)))];
}

- (void)advance {
    _timer = nil;
    if (!self.hidden) {
        self.hidden = YES;
        _expired = YES;
        return;
    }
    NSString *text = self.content ? self.content() : nil;
    if (!text.length || !self.window || self.window.attachedSheet) return;
    NSArray<NSString *> *parts = [text componentsSeparatedByString:@"\n"];
    CGFloat width = 0, height = 14;
    for (NSUInteger i = 0; i < _lines.count; ++i) {
        NSTextField *line = _lines[i];
        line.stringValue = i < parts.count ? parts[i] : @"";
        line.hidden = !line.stringValue.length;
        if (line.hidden) continue;
        width = MAX(width, line.intrinsicContentSize.width);
        height += line.intrinsicContentSize.height + (i ? 2 : 0);
    }
    CGFloat cap = MIN(310, NSWidth(self.superview.bounds) - 12);
    if (cap < 60 || height > NSHeight(self.superview.bounds) - 12) return;
    [self setFrameSize:NSMakeSize(MIN(ceil(width) + 20, cap), ceil(height))];
    [self position];
    self.hidden = NO;
    [self schedule:self.duration];
}
@end
