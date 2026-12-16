#import "browser/file_views.hpp"

static NSColor *finderLabel(NSUInteger index) {
    NSArray *labels = @[
        NSColor.tertiaryLabelColor, NSColor.systemGrayColor, NSColor.systemGreenColor, NSColor.systemPurpleColor,
        NSColor.systemBlueColor, NSColor.systemYellowColor, NSColor.systemRedColor, NSColor.systemOrangeColor
    ];
    return labels[MIN(index, 7)];
}

@implementation SPFileCell {
    NSString *_value;
}
- (void)setValueText:(NSString *)value {
    if ([_value isEqual:value]) return;
    _value = value;
    self.needsDisplay = YES;
    [self setAccessibilityValue:value];
}
- (void)setBackgroundStyle:(NSBackgroundStyle)style {
    [super setBackgroundStyle:style];
    if (_value) self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirtyRect {
    if (!_value) return;
    static NSDictionary *styles[2][2];
    BOOL right = [self.identifier isEqual:@"size"];
    BOOL emphasized = self.backgroundStyle == NSBackgroundStyleEmphasized;
    NSDictionary *__strong &style = styles[right][emphasized];
    if (!style) {
        NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
        paragraph.alignment = right ? NSTextAlignmentRight : NSTextAlignmentNatural;
        paragraph.lineBreakMode = NSLineBreakByTruncatingMiddle;
        style = @{
            NSFontAttributeName : [NSFont systemFontOfSize:12],
            NSParagraphStyleAttributeName : paragraph,
            NSForegroundColorAttributeName : emphasized ? NSColor.alternateSelectedControlTextColor
                                                        : NSColor.secondaryLabelColor
        };
    }
    [_value drawInRect:NSMakeRect(2, floor((NSHeight(self.bounds) - 16) / 2), MAX(0, NSWidth(self.bounds) - 4), 16)
        withAttributes:style];
}
- (void)layout {
    [super layout];
    if (!self.imageView) return;
    // Rows have a fixed height. Keep their labels and icons out of the constraint solver.
    CGFloat width = NSWidth(self.bounds);
    CGFloat height = NSHeight(self.bounds);
    CGFloat leading = 0, trailing = 0;
    BOOL rtl = self.userInterfaceLayoutDirection == NSUserInterfaceLayoutDirectionRightToLeft;
    CGFloat side = std::clamp<CGFloat>(height - 4, 0, 24);
    self.imageView.frame = NSMakeRect(rtl ? width - side : 0, floor((height - side) / 2), side, side);
    leading = side + 6;
    if (self.badge && !self.badge.hidden) {
        self.badge.frame = NSMakeRect(rtl ? 0 : width - 13, floor((height - 12) / 2), 13, 12);
        trailing = 18;
    }
    constexpr CGFloat line = 17;
    self.textField.frame =
        NSMakeRect(rtl ? trailing : leading, floor((height - line) / 2), MAX(0, width - leading - trailing), line);
}
+ (instancetype)cellIn:(NSTableView *)table column:(NSTableColumn *)column item:(SPNode *)item {
    NSString *key = column.identifier;
    BOOL name = [key isEqual:@"name"];
    SPFileCell *cell = [table makeViewWithIdentifier:key owner:nil];
    if (!cell) {
        cell = [SPFileCell new];
        cell.identifier = key;
        if (name) {
            NSTextField *text = label(@"");
            [cell addSubview:text];
            cell.textField = text;
            NSImageView *icon = [NSImageView new];
            [cell addSubview:icon];
            cell.imageView = icon;
        } else {
            [cell setAccessibilityElement:YES];
            [cell setAccessibilityRole:NSAccessibilityStaticTextRole];
            [cell setAccessibilityLabel:column.title];
        }
    }
    NSString *text;
    if (name) {
        cell.textField.stringValue = item.name;
        cell.imageView.alphaValue = item.hidden ? .55 : 1;
        cell.textField.textColor = item.hidden ? NSColor.secondaryLabelColor : NSColor.labelColor;
        [cell bind:item inTable:table];
        return cell;
    }
    if ([key isEqual:@"size"])
        text = item.folder || item.package ? @"—" : sizeText(item.size.unsignedLongLongValue);
    else if ([key isEqual:@"kind"])
        text = item.kind;
    else if ([key isEqual:@"tags"]) {
        [cell bind:item inTable:table];
        return cell;
    } else if ([key isEqual:@"path"])
        text = item.url.URLByDeletingLastPathComponent.path.stringByAbbreviatingWithTildeInPath;
    else
        text = dateText([item valueForKey:key]);
    [cell setValueText:text ?: @""];
    cell.toolTip = item.url.path;
    return cell;
}
- (void)prepareForReuse {
    [self.artwork remove:self];
    self.artwork = nil;
    self.node = nil;
    [super prepareForReuse];
}
- (void)showMetadata {
    SPNode *item = self.node;
    if (!item) return;
    NSString *tags = [item.tags componentsJoinedByString:@", "] ?: @"";
    if ([self.identifier isEqual:@"tags"]) [self setValueText:tags];
    self.toolTip = tags.length ? [item.url.path stringByAppendingFormat:@"\n%@", tags] : item.url.path;
    if (self.imageView) {
        BOOL cloud = item.unavailable || item.cloud;
        if (!cloud && !item.label && !tags.length) {
            if (self.badge && !self.badge.hidden) {
                self.badge.hidden = YES;
                self.needsLayout = YES;
            }
            return;
        }
        if (!self.badge) {
            self.badge = [NSImageView new];
            [self addSubview:self.badge];
        }
        self.badge.hidden = NO;
        self.needsLayout = YES;
        self.badge.image =
            symbol(cloud ? (item.unavailable ? @"icloud.and.arrow.down" : @"icloud") : @"circle.fill");
        self.badge.contentTintColor = cloud ? NSColor.secondaryLabelColor : finderLabel(item.label);
        self.badge.toolTip = cloud ? (item.unavailable ? @"Stored in the cloud" : @"Available on this Mac") : tags;
        [self.badge setAccessibilityLabel:self.badge.toolTip];
    }
}
- (void)bind:(SPNode *)item inTable:(NSTableView *)table {
    [self.artwork remove:self];
    self.node = item;
    CGFloat size = self.imageView ? MIN(24, table.rowHeight - 4) : 0;
    self.artwork = [SPArtwork observe:self size:size scale:table.window.backingScaleFactor];
}
@end

@interface SPTileView : NSView
@property NSImageView *icon;
@property NSTextField *name;
@end

@implementation SPTileView
- (BOOL)isFlipped {
    return YES;
}
- (void)layout {
    [super layout];
    CGFloat width = MAX(0, NSWidth(self.bounds) - 10);
    CGFloat height = MAX(0, NSHeight(self.bounds) - 47);
    self.icon.frame = NSMakeRect(5, 6, width, height);
    self.name.frame = NSMakeRect(5, height + 11, width, 32);
}
@end

@implementation SPTile
- (void)loadView {
    SPTileView *view = [SPTileView new];
    self.view = view;
    self.view.wantsLayer = YES;
    self.view.layer.cornerRadius = 9;
    NSImageView *image = [NSImageView new];
    image.imageScaling = NSImageScaleProportionallyUpOrDown;
    NSTextField *text = label(@"");
    text.alignment = NSTextAlignmentCenter;
    text.usesSingleLineMode = NO;
    text.maximumNumberOfLines = 2;
    text.lineBreakMode = NSLineBreakByTruncatingTail;
    view.icon = image;
    view.name = text;
    [view addSubview:image];
    [view addSubview:text];
    self.textField = text;
    self.imageView = image;
}
- (void)setSelected:(BOOL)selected {
    [super setSelected:selected];
    self.view.layer.backgroundColor =
        selected ? [NSColor.controlAccentColor colorWithAlphaComponent:.21].CGColor : nil;
}
- (void)stopObserving {
    [self.artwork remove:self];
    self.artwork = nil;
}
- (void)prepareForReuse {
    [self stopObserving];
    self.node = nil;
    [super prepareForReuse];
}
- (void)showMetadata {
    NSString *path = self.node.url.path;
    NSArray *tags = self.node.tags;
    self.view.toolTip =
        tags.count ? [path stringByAppendingFormat:@"\n%@", [tags componentsJoinedByString:@", "]] : path;
}
- (void)display:(SPNode *)item size:(CGFloat)size {
    self.textField.stringValue = item.name;
    self.textField.textColor = item.hidden ? NSColor.secondaryLabelColor : NSColor.labelColor;
    self.node = item;
    [self refreshArtworkAtSize:size];
}
- (void)refreshArtworkAtSize:(CGFloat)size {
    SPArtwork *previous = self.artwork;
    self.artwork = [SPArtwork observe:self size:size scale:self.collectionView.window.backingScaleFactor];
    if (previous != self.artwork) [previous remove:self];
}
@end
