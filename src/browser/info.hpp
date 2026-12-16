#pragma once
#import "browser/inspection.hpp"
#import "files/details.hpp"

@interface SPInfoPanel : SPInspectionPanel
@end

@interface SPItemInfo : NSWindowController <NSWindowDelegate>
@property SPFileIcon *icon;
@property NSTextField *name, *subtitle, *sizeField, *allocated, *countField;
@property NSButton *analyze, *quickLook, *reveal;
@property NSStackView *fields;
@property NSScrollView *scroll;
@property NSLayoutConstraint *height;
@property NSArray<SPNode *> *items;
@property NSArray<NSURL *> *urls;
@property SPDetails *details;
@property NSProgress *measurement;
@property SPContentsSize totals;
@property BOOL measured;
@property NSUInteger generation;
@property NSMutableSet<NSString *> *expanded;
@property NSMutableArray<NSButton *> *permissions;
@property NSButton *applyMode;
@property NSPopUpButton *applications;
@property(weak) NSTextField *spiralAppChoice;
@property NSButton *useForItem, *useForType;
@property NSURL *preferred;
@property SPPreview *preview;
@property BOOL restricted;
- (void)present:(NSArray<SPNode *> *)items directory:(NSURL *)directory parent:(NSWindow *)parent;
- (void)reload;
- (void)fit;
- (void)addRow:(NSView *)row;
- (NSTextField *)field:(NSString *)name value:(NSString *)text;
- (void)addControl:(NSView *)control label:(NSString *)name;
- (BOOL)section:(NSString *)title;
- (void)showProblem:(NSString *)message;
@end

@interface SPItemInfo (Sections)
- (void)populate;
@end

@interface SPApplication (Information)
- (void)showInfo:(NSArray<SPNode *> *)items directory:(NSURL *)directory inWindow:(NSWindow *)window;
- (void)refreshInformation:(NSArray<SPChange *> *)changes;
@end

@interface SPItemInfo (Access)
- (void)accessSection;
- (void)applicationPicker;
- (void)updateAppChoice;
@end
