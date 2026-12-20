#pragma once
#import "files/paths.hpp"

using SPCancelled = BOOL (^)(void);

BOOL equalContents(NSURL *left, NSURL *right, SPCancelled cancelled, NSURL **unread);
NSString *sha256(NSURL *url, SPCancelled cancelled, NSError **error);
BOOL hasResourceFork(NSURL *url, BOOL *unread = nullptr);
