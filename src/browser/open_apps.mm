#import "app/defaults.hpp"
#import "browser/archives.hpp"
#import "browser/context.hpp"

@implementation SPWorkspace (Applications)
- (void)openFiles:(NSArray<NSURL *> *)urls using:(NSURL *)application {
    if (!urls.count) return;
    NSWorkspaceOpenConfiguration *config = NSWorkspaceOpenConfiguration.configuration;
    if (application) {
        [desktop() openURLs:urls
            withApplicationAtURL:application
                   configuration:config
               completionHandler:^(NSRunningApplication *, NSError *error) {
                   if (error)
                       dispatch_async(dispatch_get_main_queue(), ^{
                           [self alert:@"Couldn’t open the selection" detail:error.localizedDescription];
                       });
               }];
    } else
        for (NSURL *url in urls) {
            [desktop() openURL:url
                    configuration:config
                completionHandler:^(NSRunningApplication *, NSError *error) {
                    if (error)
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self alert:leaf(url) detail:error.localizedDescription];
                        });
                }];
        }
}

- (void)openDocuments:(NSArray<SPNode *> *)items {
    if (!items.count) return;
    // Keep the normal Open path per file. Launch Services can have a different
    // default even for two documents with the same extension.
    NSMutableArray *normal = [NSMutableArray new];
    NSMutableDictionary<NSDictionary *, NSMutableArray *> *custom = [NSMutableDictionary new];
    apps::Options *options = apps::current();
    for (SPNode *document in items) {
        NSDictionary *choice = apps::fileChoice(document, options);
        if (!choice)
            [normal addObject:document.url];
        else if ([choice[@"mode"] isEqual:@"spiral"]) {
            if (supportedArchive(document))
                [self browseArchive:document];
            else
                [self alert:@"Archive unavailable" detail:@"Download the archive before browsing its contents."];
        } else {
            if (!custom[choice]) custom[choice] = [NSMutableArray new];
            [custom[choice] addObject:document.url];
        }
    }
    [self openFiles:normal using:nil];
    for (NSDictionary *choice in custom) {
        NSArray *urls = custom[choice];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSURL *application = apps::resolve(choice);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!application)
                    [self alert:@"Couldn’t open the selection" detail:apps::unavailable(choice)];
                else
                    [self openFiles:urls using:application];
            });
        });
    }
}

- (void)chooseTool:(NSString *)key context:(SPFileContext *)context {
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.directoryURL = directoryURL(@"/Applications");
    panel.allowedContentTypes = @[ UTTypeApplicationBundle ];
    panel.prompt = @"Open";
    if (![key isEqual:@"openWith"]) panel.title = specFor(key).title;
    [panel beginSheetModalForWindow:self.window
                  completionHandler:^(NSModalResponse result) {
                      if (result != NSModalResponseOK) return;
                      if ([key isEqual:@"openWith"])
                          [self openFiles:[context.items valueForKey:@"url"] using:panel.URL];
                      else {
                          NSDictionary *choice = apps::application(panel.URL);
                          if (choice)
                              [self useTool:key choice:choice context:context];
                          else
                              [self alert:@"Choose a local application"
                                   detail:@"Select an installed app other than Spiral."];
                      }
                  }];
}
- (void)useTool:(NSString *)key choice:(NSDictionary *)choice context:(SPFileContext *)context {
    BOOL folder = ![key isEqual:@"editor"];
    NSURL *target = context.target;
    NSString *expected =
        context.items.count == 1 && context.items.firstObject.folder ? context.items.firstObject.identity : nil;
    NSArray *files = [context.items valueForKey:@"url"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSURL *directory = folder ? apps::checkedFolder(target, expected) : nil;
        NSURL *application = apps::tool(key, choice);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (folder && !directory)
                [self alert:@"Folder unavailable" detail:target.path];
            else if (!application && choice)
                [self alert:@"Couldn’t open the selection" detail:apps::unavailable(choice)];
            else if (!application)
                [self chooseTool:key context:context];
            else
                [self openFiles:folder ? @[ directory ] : files using:application];
        });
    });
}
- (void)openWithTool:(NSString *)key context:(SPFileContext *)context {
    NSDictionary *choice = apps::current()[key];
    if ([key isEqual:@"openWith"] || [choice[@"mode"] isEqual:@"ask"] ||
        ([key isEqual:@"editor"] && !choice && context.items.firstObject.folder))
        [self chooseTool:key context:context];
    else
        [self useTool:key choice:choice context:context];
}
@end
