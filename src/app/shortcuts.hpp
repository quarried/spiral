#pragma once
#import "app/application.hpp"

NSString *shortcutCode(NSString *command);
NSString *shortcutTitle(NSString *code);
NSString *commandHint(NSString *command, NSString *title = nil);
NSString *commandName(NSString *key);
void applyShortcut(NSMenuItem *item, NSString *code);
NSString *shortcutForEvent(NSEvent *event);
NSString *changeShortcut(NSString *command, NSString *code);
NSArray<NSMenuItem *> *browserCommands();

@interface SPApplication (Shortcuts)
- (void)showShortcuts:(id)sender;
@end
