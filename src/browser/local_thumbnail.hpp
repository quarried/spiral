#pragma once
#import "files/catalog.hpp"
#import <AppKit/AppKit.h>

// Returns nil for providers, oversized images and formats better handled by Quick Look.
NSImage *localThumbnail(SPNode *item, CGFloat size, CGFloat scale);
