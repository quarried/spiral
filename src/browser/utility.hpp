#pragma once
#import "browser/inspection.hpp"

@interface SPUtilityController : NSWindowController <NSWindowDelegate>
@property NSProgress *progress;
- (instancetype)initWithTitle:(NSString *)title size:(NSSize)size minimum:(NSSize)minimum;
- (void)present;
- (void)showError:(NSError *)error;
@end

@interface SPUtilityList : NSTableView
@property(copy) NSMenu * (^selectionMenu)(void);
@property(copy) void (^copyRows)(void);
@property(copy) void (^openRows)(void);
@property(copy) void (^previewRows)(void);
@property(copy) BOOL (^keyHandler)(NSEvent *);
- (NSTableColumn *)column:(NSString *)key title:(NSString *)title width:(CGFloat)width;
@end

void chooseDestination(NSWindow *parent, NSURL *initial, NSString *action, void (^completion)(NSURL *));
void copyText(NSString *text);
NSView *centeredCell(NSView *content);
