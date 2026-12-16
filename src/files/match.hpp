#pragma once
#import <Foundation/Foundation.h>

// One instance per search. Matching never changes the shared directory snapshot.
@interface SPNameSearch : NSObject
- (instancetype)initWithText:(NSString *)text;
- (BOOL)accept:(id)item name:(NSString *)name;
- (void)rank:(NSMutableArray *)results;
@end
