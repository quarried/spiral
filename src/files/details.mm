#import "files/details.hpp"
#import "files/document.hpp"
#import <ImageIO/ImageIO.h>
#include <fcntl.h>
#include <fts.h>
#include <sys/acl.h>
#include <set>
#include <unistd.h>

NSDictionary *iCloudResources(NSURL *url) {
    NSDictionary *values = [url resourceValuesForKeys:@[
        NSURLIsUbiquitousItemKey, NSURLUbiquitousItemContainerDisplayNameKey,
        NSURLUbiquitousItemDownloadingStatusKey, NSURLUbiquitousItemIsDownloadingKey,
        NSURLUbiquitousItemIsUploadingKey, NSURLUbiquitousItemIsUploadedKey,
        NSURLUbiquitousItemHasUnresolvedConflictsKey, NSURLUbiquitousItemDownloadingErrorKey,
        NSURLUbiquitousItemUploadingErrorKey, NSURLUbiquitousItemDownloadRequestedKey,
        NSURLUbiquitousItemIsSharedKey, NSURLUbiquitousSharedItemCurrentUserRoleKey,
        NSURLUbiquitousSharedItemCurrentUserPermissionsKey, NSURLUbiquitousSharedItemOwnerNameComponentsKey,
        NSURLUbiquitousSharedItemMostRecentEditorNameComponentsKey
    ]
                                                error:nil];
    NSMutableDictionary *result = values.mutableCopy;
    [result removeObjectsForKeys:[values allKeysForObject:NSNull.null]];
    return result;
}
NSString *iCloudStatus(NSDictionary *values) {
    if (![values[NSURLIsUbiquitousItemKey] boolValue]) return nil;
    if ([values[NSURLUbiquitousItemHasUnresolvedConflictsKey] boolValue]) return @"Conflicting versions";
    if (values[NSURLUbiquitousItemUploadingErrorKey]) return @"Upload failed";
    if (values[NSURLUbiquitousItemDownloadingErrorKey]) return @"Download failed";
    if ([values[NSURLUbiquitousItemIsDownloadingKey] boolValue]) return @"Downloading…";
    if ([values[NSURLUbiquitousItemIsUploadingKey] boolValue]) return @"Uploading…";
    NSString *status = values[NSURLUbiquitousItemDownloadingStatusKey];
    if ([status isEqual:NSURLUbiquitousItemDownloadingStatusNotDownloaded])
        return [values[NSURLUbiquitousItemDownloadRequestedKey] boolValue] ? @"Download requested" : @"In iCloud";
    if ([status isEqual:NSURLUbiquitousItemDownloadingStatusDownloaded]) return @"Newer version in iCloud";
    if ([status isEqual:NSURLUbiquitousItemDownloadingStatusCurrent] &&
        [values[NSURLUbiquitousItemIsUploadedKey] boolValue])
        return @"Up to date";
    return @"Available on this Mac";
}
BOOL canRemoveDownload(NSDictionary *values) {
    return [values[NSURLIsUbiquitousItemKey] isEqual:@YES] &&
           [values[NSURLUbiquitousItemIsUploadedKey] isEqual:@YES] &&
           [values[NSURLUbiquitousItemDownloadingStatusKey] isEqual:NSURLUbiquitousItemDownloadingStatusCurrent] &&
           [values[NSURLUbiquitousItemHasUnresolvedConflictsKey] isEqual:@NO] &&
           [values[NSURLUbiquitousItemIsUploadingKey] isEqual:@NO] &&
           [values[NSURLUbiquitousItemIsDownloadingKey] isEqual:@NO] &&
           !values[NSURLUbiquitousItemUploadingErrorKey] && !values[NSURLUbiquitousItemDownloadingErrorKey];
}

NSString *changeDownload(SPNode *item, BOOL remove) {
    NSURL *url = [NSURL fileURLWithPath:item.url.path isDirectory:item.folder];
    SPNode *fresh = [SPNode read:url];
    if (![fresh.identity isEqual:item.identity] || fresh.alias || fresh.mount || fresh.remote ||
        !fresh.ubiquitous || ![files() isUbiquitousItemAtURL:url])
        return @"Choose the current item in iCloud Drive.";
    NSError *error;
    if (remove) {
        if (fresh.changeTime != item.changeTime || fresh.readOnly || fresh.package || fresh.folder ||
            fresh.unavailable || !canRemoveDownload(iCloudResources(url)))
            return @"This file changed or its iCloud copy could not be verified. Wait for syncing to finish and "
                   @"try again.";
        struct stat info{};
        if (lstat(url.fileSystemRepresentation, &info) || !S_ISREG(info.st_mode) || info.st_nlink != 1 ||
            nanoseconds(info.st_ctimespec) != fresh.changeTime ||
            ![fresh.identity isEqual:identityFor(info.st_dev, info.st_ino, info.st_mode)])
            return @"Only a single, unchanged file can be removed from this Mac.";
        if (![files() evictUbiquitousItemAtURL:url error:&error])
            return error.localizedDescription ?: @"iCloud Drive could not remove this download.";
    } else if (![files() startDownloadingUbiquitousItemAtURL:url error:&error])
        return error.localizedDescription ?: @"iCloud Drive could not start this download.";
    return nil;
}

// Spotlight may not have indexed a newly copied photo yet. Read a bounded
// header from a verified local file without decoding pixels or fetching it.
static void imageProperties(SPNode *item, NSMutableDictionary *values) {
    if ((values[NSMetadataItemPixelWidthKey] && values[NSMetadataItemPixelHeightKey]) || item.cloud ||
        item.remote || !convertibleImage(item))
        return;
    struct stat before{};
    if (lstat(item.url.fileSystemRepresentation, &before) || !S_ISREG(before.st_mode) ||
        (before.st_flags & SF_DATALESS) || nanoseconds(before.st_ctimespec) != item.changeTime ||
        ![item.identity isEqual:identityFor(before.st_dev, before.st_ino, before.st_mode)])
        return;
    int fd = open(item.url.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return;
    struct stat st{};
    NSMutableData *data = [NSMutableData dataWithLength:128 * 1024];
    ssize_t count = 0;
    if (!fstat(fd, &st) && sameVersion(before, st) && !(st.st_flags & SF_DATALESS))
        count = read(fd, data.mutableBytes, data.length);
    close(fd);
    if (count <= 0) return;
    data.length = count;
    NSDictionary *options = @{(__bridge NSString *)kCGImageSourceShouldCache : @NO};
    CGImageSourceRef source = CGImageSourceCreateIncremental((__bridge CFDictionaryRef)options);
    if (!source) return;
    CGImageSourceUpdateData(source, (__bridge CFDataRef)data, count == st.st_size);
    NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, nullptr));
    CFRelease(source);
    auto add = [&](NSString *key, CFStringRef property) {
        id value = properties[(__bridge NSString *)property];
        if (value && !values[key]) values[key] = value;
    };
    add(NSMetadataItemPixelWidthKey, kCGImagePropertyPixelWidth);
    add(NSMetadataItemPixelHeightKey, kCGImagePropertyPixelHeight);
    add(NSMetadataItemHasAlphaChannelKey, kCGImagePropertyHasAlpha);
    add(NSMetadataItemColorSpaceKey, kCGImagePropertyColorModel);
    add(NSMetadataItemProfileNameKey, kCGImagePropertyProfileName);
    add(NSMetadataItemResolutionWidthDPIKey, kCGImagePropertyDPIWidth);
    add(NSMetadataItemResolutionHeightDPIKey, kCGImagePropertyDPIHeight);
}

@implementation SPDetails
+ (instancetype)read:(NSURL *)url expected:(NSString *)identity error:(NSError **)error {
    NSURL *fresh = [NSURL fileURLWithPath:url.path isDirectory:url.hasDirectoryPath];
    SPDetails *details = [SPDetails new];
    details.attributes = [files() attributesOfItemAtPath:fresh.path error:error];
    if (!details.attributes) return nil;
    SPNode *item = [SPNode read:fresh];
    if (!item || (identity && ![identity isEqual:item.identity])) return nil;
    details.item = item;
    details.revision = fileRevision(fresh);
    details.resources = [fresh resourceValuesForKeys:@[
        NSURLContentTypeKey, NSURLContentAccessDateKey, NSURLIsUserImmutableKey, NSURLIsSystemImmutableKey,
        NSURLHasHiddenExtensionKey, NSURLIsReadableKey, NSURLIsWritableKey, NSURLIsExecutableKey,
        NSURLVolumeLocalizedFormatDescriptionKey, NSURLVolumeLocalizedNameKey, NSURLVolumeTotalCapacityKey,
        NSURLVolumeAvailableCapacityKey, NSURLIsExcludedFromBackupKey, NSURLFileResourceTypeKey,
        NSURLTotalFileAllocatedSizeKey
    ]
                                               error:nil];
    NSMutableDictionary *resources = details.resources.mutableCopy ?: [NSMutableDictionary new];
    [resources removeObjectsForKeys:[resources allKeysForObject:NSNull.null]];
    if (item.ubiquitous) [resources addEntriesFromDictionary:iCloudResources(fresh) ?: @{}];
    details.resources = resources;
    if (item.link)
        details.original = [files() destinationOfSymbolicLinkAtPath:fresh.path error:nil];
    else if (item.alias && !item.remote && !item.unavailable)
        details.original = [NSURL URLByResolvingAliasFileAtURL:fresh
                                                       options:NSURLBookmarkResolutionWithoutUI |
                                                               NSURLBookmarkResolutionWithoutMounting
                                                         error:nil]
                               .path;
    if (!item.remote && !item.unavailable && !item.link) {
        NSMetadataItem *metadata = [[NSMetadataItem alloc] initWithURL:fresh];
        NSMutableDictionary *values = [[metadata valuesForAttributes:@[
            NSMetadataItemTitleKey,
            NSMetadataItemAuthorsKey,
            NSMetadataItemVersionKey,
            NSMetadataItemLastUsedDateKey,
            NSMetadataItemWhereFromsKey,
            NSMetadataItemCommentKey,
            NSMetadataItemFinderCommentKey,
            NSMetadataItemPixelWidthKey,
            NSMetadataItemPixelHeightKey,
            NSMetadataItemProfileNameKey,
            NSMetadataItemDurationSecondsKey,
            NSMetadataItemCodecsKey,
            NSMetadataItemNumberOfPagesKey,
            NSMetadataItemColorSpaceKey,
            NSMetadataItemHasAlphaChannelKey,
            NSMetadataItemResolutionWidthDPIKey,
            NSMetadataItemResolutionHeightDPIKey,
            NSMetadataItemLensModelKey,
            NSMetadataItemAcquisitionMakeKey,
            NSMetadataItemAcquisitionModelKey,
            NSMetadataItemDownloadedDateKey,
            NSMetadataItemCreatorKey,
            NSMetadataItemCFBundleIdentifierKey,
            NSMetadataItemSecurityMethodKey,
            NSMetadataItemAudioSampleRateKey,
            NSMetadataItemAudioChannelCountKey,
            NSMetadataItemTotalBitRateKey,
            NSMetadataItemAlbumKey,
            NSMetadataItemMusicalGenreKey,
            NSMetadataItemContentCreationDateKey
        ]] mutableCopy]
                                          ?: [NSMutableDictionary new];
        [values removeObjectsForKeys:[values allKeysForObject:NSNull.null]];
        NSNumber *local = nil;
        if ([fresh getResourceValue:&local forKey:NSURLVolumeIsLocalKey error:nil] && [local isEqual:@YES])
            imageProperties(item, values);
        details.metadata = values;
    }
    acl_t acl = acl_get_link_np(fresh.fileSystemRepresentation, ACL_TYPE_EXTENDED);
    if (acl) {
        acl_entry_t entry;
        for (int which = ACL_FIRST_ENTRY; acl_get_entry(acl, which, &entry) == 0; which = ACL_NEXT_ENTRY)
            ++details.aclEntries;
        acl_free(acl);
    }
    return [item.identity isEqual:fileIdentity(fresh)] ? details : nil;
}

// The system may need to look up account names. Do this on a worker only
// when the user expands Sharing & Permissions.
- (NSString *)accessRuleText {
    NSURL *url = self.item.url;
    if (!self.aclEntries || ![self.revision isEqual:fileRevision(url)]) return nil;
    acl_t acl = acl_get_link_np(url.fileSystemRepresentation, ACL_TYPE_EXTENDED);
    if (!acl) return nil;
    char *raw = acl_to_text(acl, nullptr);
    NSString *text = raw ? [NSString stringWithUTF8String:raw] : nil;
    if (raw) acl_free(raw);
    acl_free(acl);
    if (!text || ![self.revision isEqual:fileRevision(url)]) return nil;
    NSMutableArray *rows = [NSMutableArray new];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (!line.length || [line hasPrefix:@"!#acl"]) continue;
        NSArray<NSString *> *fields = [line componentsSeparatedByString:@":"];
        if (fields.count != 6) {
            [rows addObject:line];
            continue;
        }
        NSString *name = fields[2].length ? fields[2] : fields[1];
        NSString *kind = [fields[0] isEqual:@"group"] ? @"Group" : @"User";
        NSString *action = [[fields[4] stringByReplacingOccurrencesOfString:@"_" withString:@" "]
            stringByReplacingOccurrencesOfString:@","
                                      withString:@", "];
        NSString *rights = [[fields[5] stringByReplacingOccurrencesOfString:@"_" withString:@" "]
            stringByReplacingOccurrencesOfString:@","
                                      withString:@", "];
        [rows addObject:[NSString stringWithFormat:@"%@ %@  ·  %@\n%@", kind, name, action, rights]];
    }
    return rows.count ? [rows componentsJoinedByString:@"\n\n"] : nil;
}
@end

// Get Info needs totals without constructing (or replacing) the analyzer's map.
// Walk physical entries only. Never open file contents or cross a mount.
SPContentsSize measureContents(NSArray<SPNode *> *nodes, NSProgress *progress) {
    SPContentsSize totals;
    std::set<std::pair<dev_t, ino_t>> shared;
    NSArray *roots = topLevelItems(nodes);
    for (SPNode *node in roots) {
        if (progress.cancelled) break;
        const char *path = node.url.fileSystemRepresentation;
        if (!path || ![node.identity isEqual:fileIdentity(node.url)]) {
            ++totals.skipped;
            continue;
        }
        char *paths[] = {const_cast<char *>(path), nullptr};
        FTS *tree = fts_open(paths, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nullptr);
        if (!tree) {
            ++totals.skipped;
            continue;
        }
        while (!progress.cancelled) {
            errno = 0;
            FTSENT *entry = fts_read(tree);
            if (!entry) {
                if (errno) ++totals.skipped;
                break;
            }
            if (entry->fts_info == FTS_DP) continue;
            if (entry->fts_info == FTS_ERR || entry->fts_info == FTS_NS || entry->fts_info == FTS_DNR ||
                entry->fts_info == FTS_DC) {
                ++totals.skipped;
                continue;
            }
            const struct stat &st = *entry->fts_statp;
            if (entry->fts_level == 0 && ![node.identity isEqual:identityFor(st.st_dev, st.st_ino, st.st_mode)]) {
                ++totals.skipped;
                break;
            }
            if (entry->fts_level || roots.count > 1) ++totals.entries;
            if (entry->fts_info == FTS_D) {
                if (st.st_flags & SF_DATALESS) {
                    fts_set(tree, entry, FTS_SKIP);
                    ++totals.skipped;
                }
                continue;
            }
            totals.logical += st.st_size;
            if (st.st_nlink > 1 && !shared.emplace(st.st_dev, st.st_ino).second)
                ++totals.shared;
            else
                totals.allocated += uint64_t(st.st_blocks) * 512;
        }
        fts_close(tree);
    }
    return totals;
}
