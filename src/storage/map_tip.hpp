#pragma once
#import <AppKit/AppKit.h>

@interface SPMapTip : NSVisualEffectView
@property(copy) NSString * (^content)(void);
@property NSTimeInterval duration;
- (void)track:(NSPoint)point changedTarget:(BOOL)changed;
- (void)dismiss;
@end
