#pragma once
#import "files/catalog.hpp"

BOOL equalContents(NSURL *left, NSURL *right, SPCancelled cancelled, NSError **error, BOOL syncTarget = NO);
NSString *sha256(NSURL *url, SPCancelled cancelled, NSError **error);
BOOL hasResourceFork(NSURL *url);
