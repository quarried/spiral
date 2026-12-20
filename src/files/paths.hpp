#pragma once
#import <Foundation/Foundation.h>
#include <sys/stat.h>

inline NSFileManager *files() {
    return NSFileManager.defaultManager;
}
inline NSUserDefaults *prefs() {
    return NSUserDefaults.standardUserDefaults;
}
inline NSURL *directoryURL(NSString *path) {
    return [NSURL fileURLWithPath:path isDirectory:YES];
}
inline NSURL *childURL(NSURL *parent, NSString *name) {
    return [parent URLByAppendingPathComponent:name isDirectory:NO];
}
inline NSString *leaf(NSURL *url) {
    return url.lastPathComponent ?: url.path;
}
NSString *fileIdentity(NSURL *url);
NSString *directoryIdentity(NSURL *url);
NSString *fileRevision(NSURL *url);
BOOL canTrashPath(NSURL *url);
BOOL isTrashLocation(NSURL *url);
BOOL canTrashOnDisk(NSURL *url);
bool sameVersion(const struct stat &a, const struct stat &b);
NSError *posixError(int code);
