#pragma once
#import "common.hpp"
#import "files/catalog.hpp"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

// Document defaults belong to macOS. A Spiral override names a particular
// installation so a missing app doesn't silently route documents elsewhere.
namespace apps {
using Options = NSDictionary<NSString *, NSDictionary *>;
Options *current();
void save(NSString *key, NSDictionary *choice);
NSString *extensionKey(NSString *value);
NSDictionary *fileChoice(SPNode *file, Options *options);
NSDictionary *application(NSURL *url);
NSURL *resolve(NSDictionary *choice);
NSURL *terminal();
NSURL *tool(NSString *key, NSDictionary *choice);
NSDictionary *externalClient(NSURL *address, Options *options);
NSURL *checkedFolder(NSURL *path, NSString *expected);
NSArray<NSURL *> *candidates(NSString *key);
NSString *unavailable(NSDictionary *choice);
}
