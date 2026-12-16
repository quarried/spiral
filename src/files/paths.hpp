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
inline uint64_t nanoseconds(timespec time) {
    return uint64_t(time.tv_sec) * 1000000000 + time.tv_nsec;
}

NSString *fileIdentity(NSURL *url);
NSString *directoryIdentity(NSURL *url);
BOOL outsideFolder(NSURL *source, NSURL *destinationFolder);
NSString *fileRevision(NSURL *url);
BOOL validName(NSString *name);
BOOL canRelocate(NSURL *url);
BOOL canRelocateOnDisk(NSURL *url);
BOOL isTrashLocation(NSURL *url);
BOOL canTrashOnDisk(NSURL *url);
NSString *nextName(NSURL *folder, NSString *name, NSMutableSet<NSString *> *reserved);
NSString *identityFor(dev_t device, ino_t inode, mode_t type);
struct FileVersion {
    explicit FileVersion(const struct stat &info);
    bool matches(const struct stat &now, bool renamed = false) const;

  private:
    dev_t device;
    mode_t mode;
    uid_t owner;
    gid_t group;
    ino_t inode;
    off_t size;
    timespec modified, changed;
};
inline bool sameVersion(const struct stat &a, const struct stat &b) {
    return FileVersion(a).matches(b);
}
NSError *posixError(int code);
