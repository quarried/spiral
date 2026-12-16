#pragma once
#import "browser/workspace.hpp"

@interface SPPaneLink : NSObject
@property(copy) NSArray<NSString *> *roots;
@property(readonly) NSString *problem;
@property(readonly) BOOL pending;
- (instancetype)initWithRoots:(NSArray<NSString *> *)roots;
- (void)follow:(SPPane *)source;
- (void)updateIndicator:(SPPane *)pane;
@end
