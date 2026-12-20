#pragma once
#import <AppKit/AppKit.h>
#import <Quartz/Quartz.h>
#import <QuartzCore/QuartzCore.h>
#import "files/paths.hpp"
#include <algorithm>
#include <string>

inline NSString *native(const std::string &s) {
    return [[NSFileManager defaultManager] stringWithFileSystemRepresentation:s.c_str() length:s.size()] ?: @"�";
}
inline NSString *sizeText(uint64_t n) {
    return [NSByteCountFormatter stringFromByteCount:n countStyle:NSByteCountFormatterCountStyleFile];
}
inline NSString *number(uint64_t n) {
    return [NSNumberFormatter localizedStringFromNumber:@(n) numberStyle:NSNumberFormatterDecimalStyle];
}
inline NSString *exactSize(uint64_t bytes) {
    if (bytes < 1000) return [NSString stringWithFormat:@"%@ %@", number(bytes), bytes == 1 ? @"byte" : @"bytes"];
    return [NSString stringWithFormat:@"%@ (%@ bytes)", sizeText(bytes), number(bytes)];
}
inline NSImage *symbol(NSString *name) {
    if (!name.length) return nil;
    static NSCache<NSString *, NSImage *> *images = [NSCache new];
    NSImage *image = [images objectForKey:name];
    if (!image) {
        image = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
        if (!image && [name isEqual:@"finder"]) image = symbol(@"arrow.forward.folder");
        if (image) [images setObject:image forKey:name];
    }
    return image;
}
inline NSMenuItem *command(NSMenu *menu, NSString *title, SEL action, NSString *key, id target) {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:key];
    item.target = target;
    return item;
}

// AppKit can deliver the shifted character itself for a punctuation shortcut.
inline void alternateShortcut(NSMenuItem *item, NSString *character) {
    NSMenuItem *alternate = command(item.menu, item.title, item.action, character, item.target);
    alternate.identifier = item.identifier;
    alternate.hidden = YES;
    alternate.allowsKeyEquivalentWhenHidden = YES;
}

inline NSWorkspace *desktop() {
    return NSWorkspace.sharedWorkspace;
}
inline NSURL *startupDisk() {
    static NSURL *disk =
        directoryURL([files() fileExistsAtPath:@"/System/Volumes/Data/Users"] ? @"/System/Volumes/Data" : @"/");
    return disk;
}
inline NSString *titleFor(NSURL *url) {
    return [url.path isEqual:@"/"] || [url.path isEqual:@"/System/Volumes/Data"] ? @"Startup Disk" : leaf(url);
}
inline NSTextField *label(NSString *text, CGFloat size = 12, BOOL secondary = NO) {
    NSTextField *field = [NSTextField labelWithString:text];
    field.font = [NSFont systemFontOfSize:size];
    field.usesSingleLineMode = YES;
    field.lineBreakMode = NSLineBreakByTruncatingMiddle;
    if (secondary) field.textColor = NSColor.secondaryLabelColor;
    [field setContentCompressionResistancePriority:240 forOrientation:NSLayoutConstraintOrientationHorizontal];
    return field;
}
inline void pin(NSView *view, NSView *container, BOOL safe = NO) {
    [container addSubview:view];
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [view.topAnchor
            constraintEqualToAnchor:safe ? container.safeAreaLayoutGuide.topAnchor : container.topAnchor],
        [view.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
        [view.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [view.trailingAnchor constraintEqualToAnchor:container.trailingAnchor]
    ]];
}
inline NSStackView *stack(NSArray *views, BOOL vertical = NO, CGFloat spacing = 6, CGFloat inset = 0) {
    NSStackView *box = [NSStackView stackViewWithViews:views];
    box.orientation =
        vertical ? NSUserInterfaceLayoutOrientationVertical : NSUserInterfaceLayoutOrientationHorizontal;
    box.alignment = vertical ? NSLayoutAttributeLeading : NSLayoutAttributeCenterY;
    box.spacing = spacing;
    box.distribution = NSStackViewDistributionFill;
    box.detachesHiddenViews = YES;
    if (vertical)
        for (NSView *v in views)
            [v.widthAnchor constraintEqualToAnchor:box.widthAnchor constant:-2 * inset].active = YES;
    return box;
}
inline NSScrollView *scroller(NSView *document) {
    NSScrollView *scroll = [NSScrollView new];
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.documentView = document;
    scroll.drawsBackground = NO;
    return scroll;
}
inline NSButton *iconButton(NSString *icon, NSString *tip, id target, SEL action) {
    NSImage *image = symbol(icon) ?: symbol(@"circle");
    NSButton *b = image ? [NSButton buttonWithImage:image target:target action:action]
                        : [NSButton buttonWithTitle:tip target:target action:action];
    b.bordered = NO;
    b.toolTip = tip;
    [b setAccessibilityLabel:tip];
    return b;
}
inline NSString *dateText(NSDate *date) {
    if (!date || [date isEqual:NSDate.distantPast]) return @"—";
    static NSDateFormatter *format;
    if (!format) {
        format = [NSDateFormatter new];
        format.dateStyle = NSDateFormatterMediumStyle;
        format.timeStyle = NSDateFormatterShortStyle;
        format.doesRelativeDateFormatting = YES;
    }
    return [format stringFromDate:date];
}

inline NSMenuItem *addAction(NSMenu *menu, NSString *title, NSString *icon, SEL action, id target) {
    NSMenuItem *item = command(menu, title, action, @"", target);
    if (icon.length) item.image = symbol(icon);
    return item;
}
inline void addSubmenu(NSMenu *parent, NSString *title, NSString *icon, NSMenu *submenu) {
    if (!submenu.numberOfItems) return;
    submenu.title = title;
    addAction(parent, title, icon, nil, nil).submenu = submenu;
}
inline BOOL contextKey(NSEvent *event) {
    NSEventModifierFlags flags = event.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagCommand |
                                                        NSEventModifierFlagControl | NSEventModifierFlagOption);
    return (flags == NSEventModifierFlagShift && event.keyCode == 109) ||
           (flags == NSEventModifierFlagControl && (event.keyCode == 36 || event.keyCode == 76));
}

inline void showMenu(NSMenu *menu, NSView *view, NSRect selection) {
    if (!menu.numberOfItems) return;
    NSRect anchor = NSIntersectionRect(view.visibleRect, selection);
    if (NSIsEmptyRect(anchor)) anchor = view.visibleRect;
    NSPoint point = NSMakePoint(NSMinX(anchor) + MIN(32, NSWidth(anchor) / 2), NSMidY(anchor));
    [menu popUpMenuPositioningItem:nil atLocation:point inView:view];
}

inline void copyText(NSString *text) {
    if (!text.length) return;
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    [board clearContents];
    [board setString:text forType:NSPasteboardTypeString];
}
