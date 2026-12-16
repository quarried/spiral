#include "spiral.hpp"
#include <algorithm>
#include <cstring>

namespace spiral {
CleanupGroup classify(std::string_view path, CleanupGroup inherited) {
    using Group = CleanupGroup;
    if (inherited == Group::Protected) return inherited;
    auto ends = [&](std::string_view suffix) {
        return path.size() >= suffix.size() && path.substr(path.size() - suffix.size()) == suffix;
    };
    auto name = path.substr(path.rfind('/') + 1);
    auto extension = name.substr(name.rfind('.') + 1);
    auto equal = [&](std::string_view target) {
        return extension.size() == target.size() &&
               std::equal(extension.begin(), extension.end(), target.begin(),
                          [](char a, char b) { return (a >= 'A' && a <= 'Z' ? a + 32 : a) == b; });
    };
    if (name.find('.') != name.npos && (equal("app") || equal("framework") || equal("bundle") ||
                                        (name.size() == 4 && (equal("git") || equal("svn")))))
        return Group::Protected;
    if (name == ".cache" || name == "__pycache__" || name == ".pytest_cache" || name == ".mypy_cache" ||
        name == ".ruff_cache" || ends("/Library/Caches") || ends("/.gradle/caches") || ends("/.npm/_cacache") ||
        ends("/.next/cache"))
        return Group::Cache;
    if (name == "node_modules") return Group::Dependencies;
    if (name == "CMakeFiles" || ends("/Library/Developer/Xcode/DerivedData")) return Group::Build;
    if (ends("/Library/Logs") || ends("/var/log")) return Group::Logs;
    return inherited;
}

CleanupGroup rootGroup(std::string_view path) {
    auto group = CleanupGroup::None;
    size_t start = 0;
    while (start < path.size()) {
        auto end = path.find('/', start);
        group = classify(path.substr(0, end), group);
        if (end == path.npos) break;
        start = end + 1;
    }
    return group;
}

namespace {
struct Tint {
    unsigned rgb;
    const char *label;
};
bool oneOf(std::string_view name, std::string_view words) {
    if (name.empty() || name.find(' ') != name.npos) return false;
    for (size_t i = words.find(name); i != words.npos; i = words.find(name, i + 1)) {
        size_t end = i + name.size();
        if ((!i || words[i - 1] == ' ') && (end == words.size() || words[end] == ' ')) return true;
    }
    return false;
}
std::string_view suffix(const Directory &dir, const Entry &e, char (&lower)[13]) {
    const char *dot = std::strrchr(dir.name(e), '.');
    if (dot && dot != dir.name(e) && std::strlen(dot + 1) <= 12) {
        for (int i = 0; dot[i + 1]; ++i) {
            char c = dot[i + 1];
            lower[i] = c >= 'A' && c <= 'Z' ? c + ('a' - 'A') : c;
        }
        return lower;
    }
    return {};
}
Tint kind(const Directory &dir, const Entry &e) {
    if (e.folder) return {0x344957, "Folder"};
    char lower[13]{};
    auto ext = suffix(dir, e, lower);
    if (!ext.empty()) {
        if (oneOf(ext, "png jpg jpeg gif webp heic heif avif tif tiff svg raw dng psd"))
            return {0x27796F, "Image"};
        if (oneOf(ext, "mp4 mov m4v mkv avi webm mpg mpeg")) return {0x795993, "Video"};
        if (oneOf(ext, "mp3 aac flac wav m4a ogg aif aiff")) return {0xA74D6A, "Audio"};
        if (oneOf(ext, "zip gz bz2 tgz xz zst 7z rar tar dmg iso pkg deb rpm"))
            return {0xA15B38, "Archive or installer"};
        if (oneOf(ext, "c h m mm cpp hpp cc rs py rb js ts tsx jsx go java swift html css sh sql"))
            return {0x316FA0, "Source code"};
        if (oneOf(ext, "pdf txt md rtf pages doc docx xls xlsx ppt pptx odt epub")) return {0x84672D, "Document"};
        if (oneOf(ext, "so a o dylib exe dll bin class wasm jar jmod")) return {0x565F9B, "Compiled code"};
        if (oneOf(ext, "db sqlite sqlite3 csv json parquet xml yaml yml")) return {0x577642, "Data"};
    }
    return {0x556E7A, "Other file"};
}
Tint age(const Entry &e, bool modified, int64_t now) {
    auto stamp = modified ? e.modified : e.accessed;
    if (!stamp) return {0x586168, modified ? "Modification time unavailable" : "Access time unavailable"};
    if (stamp > now) return {0x586168, "Timestamp in the future"};
    auto days = (now - stamp) / 86400;
    if (days < 7) return {0x28766F, modified ? "Modified within a week" : "Accessed within a week"};
    if (days < 30) return {0x4A7260, modified ? "Modified 7–29 days ago" : "Accessed 7–29 days ago"};
    if (days < 180) return {0x776C3E, modified ? "Modified 30–179 days ago" : "Accessed 30–179 days ago"};
    if (days < 365) return {0x926033, modified ? "Modified 180–364 days ago" : "Accessed 180–364 days ago"};
    return {0x994E46, modified ? "Modified at least a year ago" : "Accessed at least a year ago"};
}

Tint cleanup(const Directory &dir, const Entry &e, int64_t now) {
    constexpr Tint none{0x465C68, "No cleanup hint"};
    if (containsLinks(e) || (!e.folder && !e.regular) || (e.folder && e.folder->unread)) return none;
    auto group = e.folder ? e.folder->cleanup : dir.cleanup;
    if (group == CleanupGroup::Protected) return none;
    const auto idle = now - std::max(e.modified, e.accessed);
    if (!e.folder && e.modified && idle >= 7 * 86400) {
        char lower[13]{};
        auto ext = suffix(dir, e, lower);
        if (oneOf(ext, "part crdownload")) return {0x935542, "Partial file suffix · 7+ days"};
        if (oneOf(ext, "tmp temp")) return {0x946338, "Temporary file suffix · 7+ days"};
        if (ext == "log" && group == CleanupGroup::Logs && idle >= 30 * 86400)
            return {0x785D88, "Log file · 30+ days"};
    }
    switch (group) {
    case CleanupGroup::Cache:
        return {0x995538, e.folder ? "Cache folder" : "In a cache folder"};
    case CleanupGroup::Build:
        return {0x87672D, "Build output"};
    case CleanupGroup::Dependencies:
        return {0x506494, "Installed dependencies"};
    default:
        return none;
    }
}

Tint tint(const Directory &dir, const Entry &e, Overlay mode, int64_t now, const Directory *view) {
    switch (mode) {
    case Overlay::Kind:
        return kind(dir, e);
    case Overlay::LastUsed:
        return age(e, false, now);
    case Overlay::Modified:
        return age(e, true, now);
    case Overlay::Cleanup:
        return cleanup(dir, e, now);
    case Overlay::Size:
        if (e.bytes < 1000000) return {0x3D566C, "Under 1 MB"};
        if (e.bytes < 10000000) return {0x316D83, "1 to under 10 MB"};
        if (e.bytes < 100000000) return {0x27766D, "10 to under 100 MB"};
        if (e.bytes < 1000000000) return {0x82672F, "100 MB to under 1 GB"};
        if (e.bytes < 10000000000) return {0x995538, "1 to under 10 GB"};
        return {0x9E4156, "10 GB or more"};
    case Overlay::Folder: {
        constexpr unsigned bands[] = {0x26766E, 0x70598D, 0x9A563B, 0x336999, 0x984969, 0x58713D,
                                      0x4D5890, 0x876528, 0x316C80, 0x83537A, 0x486F5A, 0x995151};
        const Directory *branch = e.folder ? e.folder.get() : &dir;
        if (branch == view || !branch->parent) return {0x50626E, "File in this folder"};
        while (branch->parent != view && branch->parent->parent) branch = branch->parent;
        return {bands[branch->band % std::size(bands)], branch->parent->names.data() + branch->nameOffset};
    }
    }
    return kind(dir, e);
}

}

unsigned colorOf(const Directory &d, const Entry &e, Overlay mode, int64_t now, const Directory *view) {
    auto rgb = tint(d, e, mode, now, view).rgb;
    if (e.folder && mode != Overlay::Kind) return ((rgb & 0xFCFCFC) >> 2) * 3;
    return rgb;
}
std::string overlayHint(const Directory &d, const Entry &e, Overlay mode, int64_t now, const Directory *view) {
    return tint(d, e, mode, now, view).label;
}
}
