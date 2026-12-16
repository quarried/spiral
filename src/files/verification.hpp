#pragma once
#import "files/contents.hpp"

NSData *contentsRevision(NSURL *folder, SPCancelled cancelled);
BOOL emptyDirectory(NSURL *folder);

@interface SPCopyVerification : NSObject
@property BOOL syncTarget;
- (BOOL)check:(NSURL *)source
         against:(NSURL *)copy
    trackChanges:(BOOL)track
       cancelled:(SPCancelled)cancelled
           error:(NSError **)error;
- (BOOL)unchangedAt:(NSURL *)destination cancelled:(SPCancelled)cancelled;
@end
