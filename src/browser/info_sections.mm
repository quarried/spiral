#import "browser/forms.hpp"
#import "browser/info.hpp"
#import "browser/file_views.hpp"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

namespace {
NSString *timestamp(NSDate *date) {
    return date ? [NSDateFormatter localizedStringFromDate:date
                                                 dateStyle:NSDateFormatterMediumStyle
                                                 timeStyle:NSDateFormatterMediumStyle]
                : nil;
}
NSString *valueText(id value) {
    if (!value || value == NSNull.null) return nil;
    if ([value isKindOfClass:NSArray.class]) return [value componentsJoinedByString:@", "];
    if ([value isKindOfClass:NSDate.class]) return timestamp(value);
    return [value description];
}
NSButton *smallButton(NSString *title, id target, SEL action) {
    NSButton *button = [NSButton buttonWithTitle:title target:target action:action];
    button.controlSize = NSControlSizeSmall;
    return button;
}
}

@implementation SPItemInfo (Sections)
- (void)displayTotals {
    SPContentsSize totals = self.totals;
    self.sizeField.stringValue = exactSize(totals.logical);
    self.allocated.stringValue = exactSize(totals.allocated);
    self.countField.stringValue = [NSString
        stringWithFormat:@"%@%@", number(totals.entries),
                         totals.skipped ? [NSString stringWithFormat:@" · %@ unread", number(totals.skipped)]
                                        : @""];
    self.sizeField.toolTip = self.sizeField.stringValue;
    self.allocated.toolTip =
        totals.shared ? @"Hard links to the same file share their allocation." : self.allocated.stringValue;
    self.countField.toolTip =
        @"Includes hidden items and package contents. Links and other mounted volumes are not followed.";
}
- (void)measure:(id)sender {
    if (self.measured) {
        [self displayTotals];
        return;
    }
    if (self.measurement) return;
    if (!sender) {
        for (SPNode *item in self.items)
            if (item.mount || item.remote || item.unavailable) {
                self.sizeField.stringValue = @"Not measured";
                [self addControl:smallButton(@"Calculate Size", self, @selector(measure:)) label:@""];
                return;
            }
    }
    if (sender) {
        [sender setEnabled:NO];
        self.sizeField.stringValue = @"Calculating…";
    }
    NSArray *items = self.items;
    NSProgress *progress = self.measurement = [NSProgress discreteProgressWithTotalUnitCount:-1];
    __weak SPItemInfo *weak = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        SPContentsSize totals = measureContents(items, progress);
        dispatch_async(dispatch_get_main_queue(), ^{
            SPItemInfo *info = weak;
            if (!info || progress.cancelled || info.measurement != progress) return;
            info.totals = totals;
            info.measured = YES;
            [info displayTotals];
            if (sender) [info populate];
        });
    });
}
- (void)addSizes {
    self.sizeField = [self field:@"Size" value:@"Calculating…"];
    self.allocated = [self field:@"On disk" value:nil];
    self.countField = [self field:self.items.count == 1 ? @"Contents" : @"Items" value:nil];
    [self measure:nil];
}
- (void)displaySelection {
    NSUInteger folders = 0, packages = 0;
    for (SPNode *item in self.items) {
        if (item.folder)
            ++folders;
        else if (item.package)
            ++packages;
    }
    NSMutableArray *summary = [NSMutableArray new];
    auto addCount = ^(NSUInteger count, NSString *kind) {
        if (count)
            [summary
                addObject:[NSString stringWithFormat:@"%@ %@%@", number(count), kind, count == 1 ? @"" : @"s"]];
    };
    addCount(self.items.count - folders - packages, @"file");
    addCount(folders, @"folder");
    addCount(packages, @"package");
    self.subtitle.stringValue = [summary componentsJoinedByString:@"  ·  "];
    [self addSizes];
    NSTextView *paths = [NSTextView new];
    paths.string = [[self.urls valueForKey:@"path"] componentsJoinedByString:@"\n"];
    paths.editable = NO;
    paths.drawsBackground = NO;
    paths.textContainer.widthTracksTextView = YES;
    paths.autoresizingMask = NSViewWidthSizable;
    paths.font = [NSFont systemFontOfSize:12];
    [paths setAccessibilityLabel:@"Selected paths"];
    NSScrollView *list = scroller(paths);
    [self addRow:list];
    [list.heightAnchor constraintEqualToConstant:MIN(164, 20 * self.items.count + 20)].active = YES;
}
- (void)change:(NSFileAttributeKey)key from:(NSNumber *)old to:(NSNumber *)value title:(NSString *)title {
    SPNode *item = self.details.item;
    if (!item || !old || [old isEqual:value] || self.restricted) return;
    SPChange *change = [SPChange action:SPAttribute node:item to:nil];
    change.attribute = key;
    change.attributeValue = value;
    change.expectedAttribute = old;
    [spiralApp() submit:@[ change ] title:title];
}
- (void)toggleFlag:(NSButton *)sender {
    BOOL lock = [sender.identifier isEqual:NSURLIsUserImmutableKey];
    NSNumber *old = self.details.resources[sender.identifier];
    NSNumber *value = @(sender.state == NSControlStateValueOn);
    sender.state = old.boolValue;
    [self change:lock ? NSFileImmutable : NSFileExtensionHidden
            from:old
              to:value
           title:lock ? (value.boolValue ? @"Lock" : @"Unlock") : @"Change Extension Visibility"];
}
- (void)flag:(NSURLResourceKey)key title:(NSString *)title {
    NSNumber *value = self.details.resources[key];
    if (!value) return;
    NSButton *toggle = [NSButton checkboxWithTitle:title target:self action:@selector(toggleFlag:)];
    toggle.controlSize = NSControlSizeSmall;
    toggle.identifier = key;
    toggle.state = value.boolValue;
    toggle.enabled = !self.restricted && !self.details.item.readOnly && !self.details.item.link &&
                     !self.details.item.mount && canRelocate(self.details.item.url) &&
                     ![self.details.resources[NSURLIsSystemImmutableKey] boolValue];
    [self addControl:stack(@[ toggle, [NSView new] ]) label:@""];
}
- (void)editTags:(id)sender {
    SPNode *item = self.details.item;
    if (!item || self.restricted) return;
    editTags(self.window, @[ item ]);
}
- (void)general {
    SPNode *item = self.details.item;
    if (item.folder || item.package)
        [self addSizes];
    else {
        [self field:@"Size" value:exactSize(item.size.unsignedLongLongValue)];
        NSNumber *used = self.details.resources[NSURLTotalFileAllocatedSizeKey] ?: item.allocated;
        [self field:@"On disk" value:used ? exactSize(used.unsignedLongLongValue) : nil];
    }
    [self field:@"Where" value:item.url.URLByDeletingLastPathComponent.path.stringByAbbreviatingWithTildeInPath];
    if (self.details.original) [self field:@"Original" value:self.details.original];
    [self field:@"Created" value:timestamp(item.created)];
    [self field:@"Modified" value:timestamp(item.modified)];
    NSDate *last = self.details.metadata[NSMetadataItemLastUsedDateKey];
    if (last) [self field:@"Last opened" value:timestamp(last)];
    NSString *status = iCloudStatus(self.details.resources);
    if (status)
        [self field:@"iCloud" value:status];
    else if (item.cloud || item.unavailable)
        [self field:@"Availability" value:item.unavailable ? @"Online only" : @"Available on this Mac"];
    NSString *tags = [item.tags componentsJoinedByString:@", "];
    NSTextField *names = label(tags.length ? tags : @"None");
    names.selectable = YES;
    names.toolTip = tags;
    [names setAccessibilityLabel:@"Tags"];
    NSButton *edit = smallButton(@"Edit…", self, @selector(editTags:));
    edit.enabled = !self.restricted && !item.readOnly && !item.mount && !item.link;
    [edit setAccessibilityLabel:@"Edit tags"];
    [edit setContentHuggingPriority:NSLayoutPriorityRequired
                     forOrientation:NSLayoutConstraintOrientationHorizontal];
    [edit setContentCompressionResistancePriority:NSLayoutPriorityRequired
                                   forOrientation:NSLayoutConstraintOrientationHorizontal];
    [self addControl:stack(@[ names, [NSView new], edit ]) label:@"Tags"];
    if (!item.link && !item.mount) [self flag:NSURLIsUserImmutableKey title:@"Locked"];
}
- (void)rename:(NSTextField *)field {
    SPNode *item = self.details.item;
    NSString *name = field.stringValue;
    field.stringValue = item.name;
    if ([name isEqual:item.name] || self.restricted) return;
    if (!validName(name)) {
        [self showProblem:@"Choose a file name without a slash."];
        return;
    }
    NSURL *destination = childURL(item.url.URLByDeletingLastPathComponent, name);
    SPChange *change = [SPChange action:SPMove node:item to:destination];
    [spiralApp() submit:@[ change ] title:@"Rename"];
}
- (void)nameSection {
    SPNode *item = self.details.item;
    NSTextField *name = [NSTextField textFieldWithString:item.name];
    name.target = self;
    name.action = @selector(rename:);
    name.identifier = @"infoName";
    name.toolTip = @"Press Return to rename this item.";
    [name setAccessibilityLabel:@"Name and extension"];
    name.editable = !self.restricted && !item.readOnly && !item.mount && canRelocate(item.url);
    [self addRow:name];
    if (!item.folder && !item.link && item.name.pathExtension.length)
        [self flag:NSURLHasHiddenExtensionKey title:@"Hide extension in Finder"];
}
- (void)moreInfo {
    NSDictionary *metadata = self.details.metadata, *values = self.details.resources;
    SPNode *item = self.details.item;
    UTType *type = values[NSURLContentTypeKey];
    [self field:@"Type" value:type.identifier];
    [self field:@"Date added" value:timestamp(item.added)];
    [self field:@"Last accessed" value:timestamp(values[NSURLContentAccessDateKey])];
    if (item.ubiquitous) {
        [self field:@"Container" value:values[NSURLUbiquitousItemContainerDisplayNameKey]];
        NSError *error =
            values[NSURLUbiquitousItemUploadingErrorKey] ?: values[NSURLUbiquitousItemDownloadingErrorKey];
        if (error) [self field:@"Sync error" value:error.localizedDescription];
        if ([values[NSURLUbiquitousItemIsSharedKey] boolValue]) {
            NSString *permissions = values[NSURLUbiquitousSharedItemCurrentUserPermissionsKey];
            [self field:@"Sharing"
                  value:[values[NSURLUbiquitousSharedItemCurrentUserRoleKey]
                            isEqual:NSURLUbiquitousSharedItemRoleOwner]
                            ? @"Shared by you"
                        : [permissions isEqual:NSURLUbiquitousSharedItemPermissionsReadWrite] ? @"Can make changes"
                        : [permissions isEqual:NSURLUbiquitousSharedItemPermissionsReadOnly]  ? @"View only"
                                                                                              : @"Shared"];
            for (NSArray *entry in @[
                     @[ NSURLUbiquitousSharedItemOwnerNameComponentsKey, @"Owner" ],
                     @[ NSURLUbiquitousSharedItemMostRecentEditorNameComponentsKey, @"Last editor" ]
                 ]) {
                NSPersonNameComponents *name = values[entry[0]];
                if (name)
                    [self
                        field:entry[1]
                        value:
                            [NSPersonNameComponentsFormatter
                                localizedStringFromPersonNameComponents:name
                                                                  style:NSPersonNameComponentsFormatterStyleDefault
                                                                options:0]];
            }
        }
    }
    if (metadata[NSMetadataItemPixelWidthKey] && metadata[NSMetadataItemPixelHeightKey])
        [self field:@"Dimensions"
              value:[NSString stringWithFormat:@"%@ × %@ pixels", metadata[NSMetadataItemPixelWidthKey],
                                               metadata[NSMetadataItemPixelHeightKey]]];
    if (metadata[NSMetadataItemResolutionWidthDPIKey] && metadata[NSMetadataItemResolutionHeightDPIKey])
        [self field:@"Resolution"
              value:[NSString stringWithFormat:@"%.0f × %.0f dpi",
                                               [metadata[NSMetadataItemResolutionWidthDPIKey] doubleValue],
                                               [metadata[NSMetadataItemResolutionHeightDPIKey] doubleValue]]];
    if (metadata[NSMetadataItemHasAlphaChannelKey])
        [self field:@"Alpha channel"
              value:[metadata[NSMetadataItemHasAlphaChannelKey] boolValue] ? @"Yes" : @"No"];
    if (metadata[NSMetadataItemDurationSecondsKey])
        [self field:@"Duration"
              value:[NSString stringWithFormat:@"%.2f seconds",
                                               [metadata[NSMetadataItemDurationSecondsKey] doubleValue]]];
    if (metadata[NSMetadataItemAudioSampleRateKey])
        [self field:@"Sample rate"
              value:[number([metadata[NSMetadataItemAudioSampleRateKey] unsignedLongLongValue])
                        stringByAppendingString:@" Hz"]];
    if (metadata[NSMetadataItemTotalBitRateKey])
        [self field:@"Bit rate"
              value:[number([metadata[NSMetadataItemTotalBitRateKey] unsignedLongLongValue] / 1000)
                        stringByAppendingString:@" kbps"]];
    for (NSArray *entry in @[
             @[ NSMetadataItemTitleKey, @"Title" ],
             @[ NSMetadataItemAuthorsKey, @"Authors" ],
             @[ NSMetadataItemCreatorKey, @"Creator" ],
             @[ NSMetadataItemCFBundleIdentifierKey, @"Bundle ID" ],
             @[ NSMetadataItemContentCreationDateKey, @"Content created" ],
             @[ NSMetadataItemColorSpaceKey, @"Color space" ],
             @[ NSMetadataItemVersionKey, @"Version" ],
             @[ NSMetadataItemProfileNameKey, @"Color profile" ],
             @[ NSMetadataItemAcquisitionMakeKey, @"Device maker" ],
             @[ NSMetadataItemAcquisitionModelKey, @"Device model" ],
             @[ NSMetadataItemLensModelKey, @"Lens" ],
             @[ NSMetadataItemAudioChannelCountKey, @"Audio channels" ],
             @[ NSMetadataItemAlbumKey, @"Album" ],
             @[ NSMetadataItemMusicalGenreKey, @"Genre" ],
             @[ NSMetadataItemCodecsKey, @"Codecs" ],
             @[ NSMetadataItemNumberOfPagesKey, @"Pages" ],
             @[ NSMetadataItemSecurityMethodKey, @"Protection" ],
             @[ NSMetadataItemDownloadedDateKey, @"Downloaded" ],
             @[ NSMetadataItemWhereFromsKey, @"Where from" ],
             @[ NSMetadataItemCommentKey, @"Comment" ],
             @[ NSMetadataItemFinderCommentKey, @"Finder comment" ]
         ]) {
        NSString *text = valueText(metadata[entry[0]]);
        if (text.length) [self field:entry[1] value:text];
    }
    [self field:@"Volume" value:values[NSURLVolumeLocalizedNameKey]];
    [self field:@"Format" value:values[NSURLVolumeLocalizedFormatDescriptionKey]];
    if (values[NSURLVolumeTotalCapacityKey])
        [self field:@"Capacity" value:exactSize([values[NSURLVolumeTotalCapacityKey] unsignedLongLongValue])];
    if (values[NSURLVolumeAvailableCapacityKey])
        [self field:@"Available" value:exactSize([values[NSURLVolumeAvailableCapacityKey] unsignedLongLongValue])];
    [self field:@"File ID" value:valueText(self.details.attributes[NSFileSystemFileNumber])];
    [self field:@"Links" value:valueText(self.details.attributes[NSFileReferenceCount])];
    if (values[NSURLIsExcludedFromBackupKey])
        [self field:@"Backup"
              value:[values[NSURLIsExcludedFromBackupKey] boolValue] ? @"Excluded" : @"Not excluded"];
}
- (void)populate {
    for (NSView *row in self.fields.arrangedSubviews) [row removeFromSuperview];
    self.sizeField = self.allocated = self.countField = nil;
    self.preview = nil;
    if (self.items.count > 1)
        [self displaySelection];
    else {
        SPNode *item = self.details.item;
        if ([self section:@"General"]) [self general];
        if ([self section:@"More Info"]) [self moreInfo];
        if ([self section:@"Name & Extension"]) [self nameSection];
        if (!item.folder && !item.package && !item.alias) {
            if ([self section:@"Open With"]) [self applicationPicker];
            if (automaticPreviewURL(item) && [self section:@"Preview"]) {
                self.preview = [[SPPreview alloc] initWithFrame:NSMakeRect(0, 0, 360, 190)];
                [self.preview.heightAnchor constraintEqualToConstant:190].active = YES;
                [self.preview display:self.items pane:nil];
                [self addRow:self.preview];
            }
        }
        if ([self section:@"Sharing & Permissions"]) [self accessSection];
    }
    [self fit];
}
@end
