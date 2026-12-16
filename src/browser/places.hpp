#pragma once
#import "files/paths.hpp"

struct SidebarLocation {
    NSString *key, *title, *icon, *path;
    bool visible = true;
    NSString *query = nil;

    NSDictionary *entry() const {
        NSMutableDictionary *place =
            [@{@"title" : title, @"icon" : icon, @"path" : path.stringByExpandingTildeInPath, @"preference" : key}
                mutableCopy];
        if (query) place[@"query"] = query;
        return place;
    }
};

inline const auto &sidebarLocations() {
    static const SidebarLocation locations[] = {
        {@"PlaceRecents", @"Recents", @"clock", @"~", true, @"recent:30"},
        {@"PlaceHome", NSUserName(), @"house", @"~"},
        {@"PlaceDesktop", @"Desktop", @"menubar.dock.rectangle", @"~/Desktop"},
        {@"PlaceDocuments", @"Documents", @"doc", @"~/Documents"},
        {@"PlaceDownloads", @"Downloads", @"arrow.down.circle", @"~/Downloads"},
        {@"PlaceApplications", @"Applications", @"square.grid.2x2", @"/Applications"},
        {@"PlaceCloud", @"iCloud Drive", @"icloud", @"~/Library/Mobile Documents/com~apple~CloudDocs",
         bool([files()
             fileExistsAtPath:[@"~/Library/Mobile Documents/com~apple~CloudDocs" stringByExpandingTildeInPath]])},
        {@"PlaceLibrary", @"Library", @"books.vertical", @"~/Library", false},
        {@"PlacePictures", @"Pictures", @"photo", @"~/Pictures", false},
        {@"PlaceMovies", @"Movies", @"film", @"~/Movies", false},
        {@"PlaceMusic", @"Music", @"music.note", @"~/Music", false},
        {@"PlacePublic", @"Public", @"person.2", @"~/Public", false}};
    return locations;
}

inline BOOL showsLocation(const SidebarLocation &location) {
    NSNumber *preference = [prefs() objectForKey:location.key];
    return preference ? preference.boolValue : location.visible;
}
