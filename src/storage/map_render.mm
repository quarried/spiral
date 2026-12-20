#import "storage/map_render.hpp"
#include <unordered_map>

@implementation SPMapRenderer {
    std::unordered_map<unsigned, NSColor *> _inks;
    NSDictionary *_names, *_sizes;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _names = @{
        NSFontAttributeName : [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName : NSColor.whiteColor,
        NSParagraphStyleAttributeName : style
    };
    _sizes = @{
        NSFontAttributeName : [NSFont monospacedDigitSystemFontOfSize:10 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName : [NSColor colorWithWhite:1 alpha:.87],
        NSParagraphStyleAttributeName : style
    };
    return self;
}

- (NSColor *)ink:(unsigned)color {
    auto [it, added] = _inks.try_emplace(color);
    if (added) it->second = rgb(color);
    return it->second;
}

- (void)labelTile:(const Tile &)tile visible:(NSRect)visible {
    if (NSWidth(visible) < 51 || NSHeight(visible) < 20) return;
    if (tile.entry->folder && (!tile.header || tile.rect.y < NSMinY(visible))) return;
    CGFloat inset = NSWidth(visible) < 80 ? 4 : 7;
    CGFloat x = NSMinX(visible) + inset, y = NSMinY(visible);
    CGFloat width = NSWidth(visible) - 2 * inset;
    if (tile.header && NSWidth(visible) > 136) {
        NSString *size = sizeText(tile.entry->bytes);
        CGFloat w = ceil([size sizeWithAttributes:_sizes].width);
        [size drawAtPoint:NSMakePoint(x + width - w, y + 4) withAttributes:_sizes];
        width -= w + 7;
    }
    NSString *name = native(tile.owner->name(*tile.entry));
    [name drawInRect:NSMakeRect(x, y + (tile.header ? 3 : 4), width, 15) withAttributes:_names];
    if (!tile.entry->folder && NSHeight(visible) >= 39) {
        NSString *size = sizeText(tile.entry->bytes);
        if (width >= 64 || [size sizeWithAttributes:_sizes].width <= width)
            [size drawInRect:NSMakeRect(x, y + 20, width, 14) withAttributes:_sizes];
    }
}

- (void)draw:(const std::vector<Tile> &)tiles analyzer:(SPAnalyzer *)app clip:(NSRect)clip dirty:(NSRect)dirty {
    if (!app || !app->folder) return;
    [(app->folder->bytes ? [self ink:0x15232E] : NSColor.windowBackgroundColor) setFill];
    NSRectFill(dirty);
    if (tiles.empty() || NSIsEmptyRect(clip)) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(ctx);
    CGContextClipToRect(ctx, clip);
    NSRect selected = NSZeroRect;
    // Keep coordinates submitted to Core Graphics near the screen even at maximum zoom.
    NSRect paintBounds = NSInsetRect(clip, -8, -8);
    for (const auto &tile : tiles) {
        const auto r = tile.rect;
        NSRect raw = NSMakeRect(r.x, r.y, r.w, r.h);
        NSRect box = NSIntersectionRect(paintBounds, NSInsetRect(raw, .65, .65));
        if (!NSIntersectsRect(dirty, box)) continue;
        unsigned color =
            tile.entry ? colorOf(*tile.owner, *tile.entry, app->mode, app->colorTime, app->folder) : 0x516371;
        const bool matches = app->listing.matchesTile(tile, app->highlight);
        CGContextSetAlpha(ctx, matches ? 1 : .28);
        CGContextSetFillColorWithColor(ctx, [self ink:color].CGColor);
        if (r.w > 18 && r.h > 18) {
            auto shape = CGPathCreateWithRoundedRect(box, 3, 3, nullptr);
            CGContextAddPath(ctx, shape);
            CGContextFillPath(ctx);
            CGPathRelease(shape);
        } else
            CGContextFillRect(ctx, box);
        if (!tile.entry) continue;
        if (tile.entry == app->selection) selected = NSIntersectionRect(box, clip);
        if (r.w >= 51 && r.h >= 20) {
            if (tile.header && !matches) CGContextSetAlpha(ctx, .72);
            [self labelTile:tile visible:NSIntersectionRect(raw, clip)];
        }
    }
    CGContextSetAlpha(ctx, 1);
    if (NSWidth(selected) > 3 && NSHeight(selected) > 3) {
        [NSColor.whiteColor setStroke];
        NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(selected, 1, 1)
                                                                xRadius:2
                                                                yRadius:2];
        outline.lineWidth = 2;
        [outline stroke];
    }
    CGContextRestoreGState(ctx);
}
@end
