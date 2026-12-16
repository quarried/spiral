#pragma once
#import "files/changes.hpp"

typedef NS_ENUM(NSInteger, SPDecision) { SPKeepBoth, SPSkipItem, SPReplaceItem };
@interface SPIncoming : NSObject
@property SPNode *item, *existing;
@property SPChange *keep, *replace;
@property SPDecision decision;
@property BOOL conflict, mergeable;
- (SPChange *)chosenChange;
@end
NSArray<SPIncoming *> *planTransfer(NSArray<SPNode *> *items, NSURL *destination, BOOL move, BOOL merge,
                                    NSString **problem);

NSArray<SPChange *> *planGroup(NSArray<SPNode *> *items, NSURL *folder, NSString **problem);
NSArray<SPChange *> *planDuplicates(NSArray<SPNode *> *items, SPAction action, NSString **problem);
