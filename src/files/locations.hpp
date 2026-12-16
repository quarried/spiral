#pragma once
#import "files/catalog.hpp"

BOOL isServerLocation(NSString *text);
NSString *localPath(NSString *text, NSURL *base);
NSArray<SPNode *> *pathSuggestions(NSString *text, NSURL *base, BOOL hidden, SPCancelled cancelled,
                                   SPListing *snapshot = nil);
NSString *completedPath(SPNode *item);
