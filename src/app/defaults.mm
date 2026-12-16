#import "app/defaults.hpp"
#import "files/archives.hpp"
#import "network/network.hpp"

namespace apps {
namespace {
NSString *const preferences = @"ApplicationChoices";
Options *cached;

NSString *string(id value) {
    return [value isKindOfClass:NSString.class] && [value length] ? value : nil;
}
BOOL custom(NSDictionary *item) {
    return string(item[@"name"]) && string(item[@"id"]) && string(item[@"path"]).isAbsolutePath &&
           [string(item[@"path"]).pathExtension.lowercaseString isEqual:@"app"];
}
NSArray<NSString *> *terminals() {
    return @[
        @"com.apple.Terminal", @"com.googlecode.iterm2", @"com.mitchellh.ghostty", @"com.github.wez.wezterm",
        @"dev.warp.Warp-Stable", @"org.alacritty", @"net.kovidgoyal.kitty"
    ];
}
NSURL *handlerURL(NSString *scheme) {
    // Launch Services matches the scheme. No connection is made.
    return [NSURL URLWithString:[scheme stringByAppendingString:@"://localhost/"]];
}
BOOL reserved(NSString *extension) {
    return [@[ @"app", @"workflow", @"alias", @"webloc", @"fileloc" ] containsObject:extension];
}
}

Options *current() {
    if (cached) return cached;
    NSDictionary *stored = [prefs() dictionaryForKey:preferences];
    NSMutableDictionary *options = [NSMutableDictionary new];
    for (NSString *key in stored) {
        NSDictionary *choice = stored[key];
        if (![choice isKindOfClass:NSDictionary.class]) continue;
        NSString *mode = choice[@"mode"];
        if ((!mode && custom(choice)) ||
            ([mode isEqual:@"ask"] && [@[ @"terminal", @"editor" ] containsObject:key]) ||
            ([mode isEqual:@"spiral"] && [key isEqual:@"archives"]) ||
            ([mode isEqual:@"system"] && ([key isEqual:@"sftp"] || [key hasPrefix:@"."])))
            options[key] = choice;
    }
    if (!options[@"archives"] && [prefs() boolForKey:@"BrowseArchives"])
        options[@"archives"] = @{@"mode" : @"spiral"};
    cached = options.copy;
    return cached;
}
void save(NSString *key, NSDictionary *choice) {
    NSMutableDictionary *options = [current() mutableCopy];
    options[key] = choice;
    [prefs() setObject:options forKey:preferences];
    [prefs() removeObjectForKey:@"BrowseArchives"];
    cached = options.copy;
}

NSString *extensionKey(NSString *value) {
    NSString *ext =
        [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    if ([ext hasPrefix:@"."]) ext = [ext substringFromIndex:1];
    if (!ext.length || ext.length > 80 || reserved(ext.pathExtension.length ? ext.pathExtension : ext)) return nil;
    static NSCharacterSet *invalid = [] {
        NSMutableCharacterSet *allowed = [NSCharacterSet.alphanumericCharacterSet mutableCopy];
        [allowed addCharactersInString:@"+_-."];
        return allowed.invertedSet;
    }();
    if ([ext rangeOfCharacterFromSet:invalid].location != NSNotFound || [ext hasPrefix:@"."] ||
        [ext hasSuffix:@"."] || [ext containsString:@".."])
        return nil;
    return [@"." stringByAppendingString:ext];
}
static NSString *role(SPNode *file, Options *options) {
    if (file.folder || file.package || file.alias || file.link) return nil;
    NSString *name = file.name.lowercaseString;
    NSString *ext = name.pathExtension;
    if (!ext.length || reserved(ext)) return nil;
    // Longest matching extension wins, e.g. .tar.gz before .gz.
    for (NSUInteger i = 1; i < name.length; ++i) {
        if ([name characterAtIndex:i] != '.') continue;
        NSString *suffix = [name substringFromIndex:i];
        if (options[suffix]) return suffix;
    }
    if (archiveName(name)) return @"archives";
    UTType *type = [UTType typeWithFilenameExtension:ext];
    if ([type conformsToType:UTTypePDF]) return @"pdf";
    if ([type conformsToType:UTTypeImage]) return @"image";
    if ([type conformsToType:UTTypeAudio]) return @"audio";
    if ([type conformsToType:UTTypeMovie] || [type conformsToType:UTTypeVideo]) return @"movie";
    if ([type conformsToType:UTTypeSourceCode] || [type conformsToType:UTTypeScript]) return @"code";
    if ([type conformsToType:UTTypeText] || [ext isEqual:@"md"] || [ext isEqual:@"log"]) return @"text";
    return nil;
}
NSDictionary *fileChoice(SPNode *file, Options *options) {
    if (!options.count) return nil;
    NSString *key = role(file, options);
    NSDictionary *choice = key ? options[key] : nil;
    return [choice[@"mode"] isEqual:@"system"] ? nil : choice;
}

NSDictionary *application(NSURL *url) {
    if (!url.isFileURL || (url.host.length && ![url.host.lowercaseString isEqual:@"localhost"]) ||
        ![url.pathExtension.lowercaseString isEqual:@"app"] || currentShareStamp(url.path))
        return nil;
    NSURL *bundle = url.URLByResolvingSymlinksInPath;
    NSNumber *local = nil;
    if (![bundle getResourceValue:&local forKey:NSURLVolumeIsLocalKey error:nil] || !local.boolValue) return nil;
    NSURL *contents = [bundle URLByAppendingPathComponent:@"Contents" isDirectory:YES];
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:childURL(contents, @"Info.plist") error:nil];
    NSString *identifier = string(info[@"CFBundleIdentifier"]);
    NSString *executable = string(info[@"CFBundleExecutable"]);
    if (!identifier || [identifier isEqual:@"io.spiral.DiskUsage"] ||
        ![info[@"CFBundlePackageType"] isEqual:@"APPL"] || !executable || !validName(executable) ||
        ![files() isExecutableFileAtPath:childURL([contents URLByAppendingPathComponent:@"MacOS" isDirectory:YES],
                                                  executable)
                                             .path])
        return nil;
    NSString *name = [identifier isEqual:@"com.googlecode.iterm2"] ? @"iTerm2" :
        (string(info[@"CFBundleDisplayName"]) ?: string(info[@"CFBundleName"]) ?: leaf(bundle).stringByDeletingPathExtension);
    if (!name.length) return nil;
    return @{@"id" : identifier, @"name" : name, @"path" : bundle.path};
}
NSURL *resolve(NSDictionary *choice) {
    if (!custom(choice)) return nil;
    NSURL *url = directoryURL(choice[@"path"]);
    NSDictionary *current = application(url);
    return [current[@"id"] isEqual:choice[@"id"]] && [current[@"path"] isEqual:choice[@"path"]] ? url : nil;
}
NSURL *terminal() {
    // An SSH handler may be a connection manager, browser or other non-terminal.
    // Never hand it a local path just because it handles the URL scheme.
    NSURL *handler = [desktop() URLForApplicationToOpenURL:handlerURL(@"ssh")];
    NSString *identifier = application(handler)[@"id"];
    if (handler && identifier && [terminals() containsObject:identifier] &&
        [[desktop() URLsForApplicationsToOpenContentType:UTTypeFolder] containsObject:handler])
        return handler;
    return [desktop() URLForApplicationWithBundleIdentifier:@"com.apple.Terminal"];
}
NSURL *tool(NSString *key, NSDictionary *choice) {
    if (choice && ![choice[@"mode"] isEqual:@"system"]) return resolve(choice);
    if ([key isEqual:@"terminal"]) return terminal();
    if ([key isEqual:@"editor"]) return [desktop() URLForApplicationToOpenContentType:UTTypePlainText];
    if ([key isEqual:@"manager"]) return [desktop() URLForApplicationToOpenContentType:UTTypeFolder];
    if ([key isEqual:@"sftp"] || [key isEqual:@"vnc"])
        return [desktop() URLForApplicationToOpenURL:handlerURL(key)];
    return nil;
}
NSDictionary *externalClient(NSURL *address, Options *options) {
    if (!serverConnectionAllowed(address)) return nil;
    if ([address.scheme isEqual:@"vnc"]) return options[@"vnc"] ?: @{@"mode" : @"system"};
    if ([address.scheme isEqual:@"sftp"]) return options[@"sftp"];
    return nil;
}
NSURL *checkedFolder(NSURL *path, NSString *expected) {
    if (!path.isFileURL || (expected && ![expected isEqual:fileIdentity(path)])) return nil;
    NSString *identity = directoryIdentity(path);
    if (!identity) return nil;
    NSURL *folder = directoryURL(path.URLByResolvingSymlinksInPath.path);
    return [identity isEqual:directoryIdentity(folder)] ? folder : nil;
}
NSArray<NSURL *> *candidates(NSString *key) {
    if ([key isEqual:@"terminal"]) {
        NSMutableOrderedSet *urls = [NSMutableOrderedSet new];
        for (NSString *identifier in terminals()) {
            NSURL *url = [desktop() URLForApplicationWithBundleIdentifier:identifier];
            if (url) [urls addObject:url];
        }
        return urls.array;
    }
    if ([key isEqual:@"vnc"] || [key isEqual:@"sftp"])
        return [desktop() URLsForApplicationsToOpenURL:handlerURL(key)];
    static NSDictionary *types = @{
        @"editor" : UTTypePlainText,
        @"text" : UTTypePlainText,
        @"code" : UTTypeSourceCode,
        @"pdf" : UTTypePDF,
        @"image" : UTTypeJPEG,
        @"audio" : UTTypeMP3,
        @"movie" : UTTypeMPEG4Movie,
        @"manager" : UTTypeFolder,
        @"archives" : UTTypeZIP
    };
    UTType *type = [key hasPrefix:@"."]
                       ? [UTType typeWithFilenameExtension:[key componentsSeparatedByString:@"."].lastObject]
                       : types[key];
    return type ? [desktop() URLsForApplicationsToOpenContentType:type] : @[];
}
NSString *unavailable(NSDictionary *choice) {
    return [NSString stringWithFormat:@"%@ is unavailable. Choose another app in Spiral Settings → Apps.",
                                      choice[@"name"] ?: @"The selected app"];
}
}
