#include "listing.hpp"
#include <algorithm>
#include <cassert>
#include <cstdlib>
#include <type_traits>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <fcntl.h>
#include <iostream>
#include <sys/stat.h>
#include <unistd.h>

namespace fs = std::filesystem;
using namespace spiral;
using namespace std::chrono_literals;

static_assert(!std::is_move_constructible_v<Directory>);
static_assert(!std::is_move_constructible_v<Scan>);

struct Fixture {
    fs::path path;
    Fixture() {
        auto pattern = (fs::temp_directory_path() / "spiral-tests.XXXXXX").string();
        auto root = mkdtemp(pattern.data());
        assert(root);
        path = fs::canonical(root);
    }
    ~Fixture() { fs::remove_all(path); }
};

void writeFile(fs::path file, size_t size = 10) {
    fs::create_directories(file.parent_path());
    std::ofstream out(file);
    out << std::string(size, 'x');
    assert(out);
}

uint64_t allocation(fs::path file) {
    struct stat st{};
    assert(lstat(file.c_str(), &st) == 0);
    return st.st_blocks * 512;
}

const Entry &named(const Directory &d, std::string_view name) {
    auto it = std::find_if(d.items.begin(), d.items.end(), [&](const Entry &e) { return d.name(e) == name; });
    assert(it != d.items.end());
    return *it;
}

uint64_t check(const Scan &s, const Directory &d) {
    uint64_t sum = 0, count = d.items.size(), previous = UINT64_MAX;
    for (const auto &e : d.items) {
        assert(stillMatches(s, d, e));
        assert(e.bytes <= previous);
        previous = e.bytes;
        if (e.folder) {
            assert(e.folder->parent == &d);
            assert(e.bytes == check(s, *e.folder));
            count += e.folder->descendants;
        }
        sum += e.bytes;
        assert(sum == e.end);
    }
    assert(count == d.descendants);
    assert(sum == d.bytes);
    return sum;
}

void waitFor(Listing &list) {
    while (list.busy() && !list.finish()) std::this_thread::sleep_for(1ms);
    assert(list.error().empty());
}

void scanner() {
    Fixture f;
    auto a = f.path / "a", b = f.path / "b";
    writeFile(a / "file.png", 16000);
    writeFile(a / "zero", 0);
    writeFile(b / "video.MOV", 65536);
    fs::create_directory_symlink(f.path, a / "recursive");
    fs::create_hard_link(a / "file.png", b / "copy.png");
    const auto total = allocation(a / "file.png") + allocation(b / "video.MOV") + allocation(a / "recursive");
    Progress progress;
    auto s = scan(f.path, progress, 4);
    assert(s->error.empty() && !progress.skipped && progress.entries == 7);
    assert(s->root.hasLinks);
    assert(check(*s, s->root) == total);
    auto &da = *named(s->root, "a").folder;
    auto &db = *named(s->root, "b").folder;
    assert(named(da, "file.png").bytes > 0 && !named(db, "copy.png").bytes);
    assert(!named(da, "recursive").folder);
    assert(pathOf(*s, da, &named(da, "file.png")) == a / "file.png");
    assert(overlayHint(db, named(db, "video.MOV"), Overlay::Kind, 0) == "Video");
    Listing list;
    list.begin(&s->root, Panel::Folder, "");
    assert(list.size() == 2 && list.at(0).entry->folder.get() == &db);
    list.begin(&s->root, Panel::Types, "");
    waitFor(list);
    assert(list.count() == 5 && list.size() == 3 && list.type(0)->suffix == "mov");
    assert(list.type(1)->count == 2);
    auto filtered = list.drill(*list.type(0));
    assert(filtered == "ext:mov");
    list.begin(&s->root, Panel::Types, ">8K");
    waitFor(list);
    auto *first = list.type(0);
    assert(first && list.matches(*first, db, named(db, "video.MOV")));
    assert(list.drill(*first) == ">8k ext:mov");
    ViewState state(*s, db, {&db, &named(db, "video.MOV")});
    assert(state.folder(*s) == &db && state.selection(*s).entry == &named(db, "video.MOV"));
    for (auto search : {"ext:Mov", ">8K ext:mov", "VIDeo", ">40K"}) {
        list.begin(&s->root, Panel::Largest, search);
        waitFor(list);
        assert(list.count() == 1 && list.at(0).entry == &named(db, "video.MOV"));
    }
    list.begin(&s->root, Panel::Folder, "zero");
    waitFor(list);
    assert(list.count() == 1 && !list.at(0).entry->bytes);
    list.clear();
    fs::rename(b / "video.MOV", b / "other");
    writeFile(b / "video.MOV");
    assert(!stillMatches(*s, db, named(db, "video.MOV")));
    fs::rename(a, f.path / "different");
    fs::create_directory_symlink(f.path / "different", a);
    assert(!stillMatches(*s, da, named(da, "zero")));
    Progress next;
    auto newScan = scan(f.path, next);
    assert(!state.selection(*newScan).entry && state.folder(*newScan)->parent == &newScan->root);
    ++state.inode;
    assert(state.folder(*newScan) == &newScan->root);

    Progress p;
    assert(!scan(b / "other", p)->error.empty());
    assert(!scan(f.path / "missing", p)->error.empty());
    p.cancel = true;
    scan(f.path, p);
}

void searchAndRestore() {
    Fixture f;
    auto longSuffix = std::string(33, 'x');
    writeFile(f.path / ("image." + longSuffix));
    writeFile(f.path / "plain");
    writeFile(f.path / "file.foo ext:bar");
    Progress progress;
    auto scanResult = scan(f.path, progress);
    auto &d = scanResult->root;
    Listing list;
    for (int i = 0; i < 64; ++i) list.begin(&d, Panel::Types, i % 2 ? "" : "image");
    waitFor(list);
    assert(list.size() == 3);
    for (auto suffix : {longSuffix, std::string("foo ext:bar"), std::string()}) {
        list.begin(&d, Panel::Types, "");
        waitFor(list);
        size_t index = 0;
        while (index < list.size() && list.type(index)->suffix != suffix) ++index;
        assert(index < list.size());
        auto filter = list.drill(*list.type(index));
        list.begin(&d, Panel::Largest, filter);
        waitFor(list);
        assert(list.size() == 1 && extension(d.name(*list.at(0).entry)) == suffix);
    }
    auto &file = d.items.front();
    ViewState state(*scanResult, d, {&d, &file});
    file.regular = false;
    assert(!state.selection(*scanResult).entry && !stillMatches(*scanResult, d, file));
}

void externalLinks() {
    Fixture f;
    auto inside = f.path / "Tree";
    writeFile(inside / "original");
    fs::create_hard_link(inside / "original", f.path / "elsewhere");
    Progress start;
    std::shared_ptr<Scan> old = scan(inside, start);
    assert(old->needsFullScan);
    writeFile(f.path / "elsewhere", 256 * 1024);
    Progress update;
    auto refreshed = reindex(std::move(old), update);
    assert(refreshed->root.bytes == allocation(inside / "original"));
    Progress stop;
    stop.cancel = true;
    auto partial = reindex(std::move(refreshed), stop);
    assert(partial->needsFullScan);
    Progress retry;
    auto complete = reindex(std::move(partial), retry);
    assert(complete->root.descendants == 1 && complete->root.bytes == allocation(inside / "original"));
}

void hitEdges() {
    Directory d;
    auto &large = d.items.emplace_back();
    large.bytes = large.end = uint64_t(1) << 54;
    auto &tiny = d.items.emplace_back();
    tiny.bytes = 1;
    tiny.end = d.bytes = d.items.front().bytes + 1;
    auto tiles = layout(d, {0, 0, 500, 400});
    uint64_t sum = 0;
    for (const auto &t : tiles) sum += t.bytes();
    assert(sum == d.bytes);
    HitIndex index;
    Rect rect{0, -48, 48, 48};
    tiles = layout(d, rect);
    index.build(tiles, rect);
    assert(index.at(tiles, 1, -1e-16));
    assert(!index.at(tiles, 1, 0));
    index.build({}, {0, 0, 16384, 16384});
    assert(!index.at(tiles, 1, 1));
}

void logging() {
    Fixture f;
    setenv("HOME", f.path.c_str(), 1);
    setenv("XDG_STATE_HOME", f.path.c_str(), 1);
    const auto path = logPath();
    assert(path.find(f.path.string()) == 0);
    logEvent(false, "scan", "");
    assert(!fs::exists(path));
    writeFile(path, 1024 * 1024);
    fs::create_directory(path + ".1");
    logEvent(true, "scan", "");
    assert(fs::file_size(path) == 1024 * 1024);
    fs::remove(path + ".1");
    logEvent(true, "scan", "full");
    assert(fs::file_size(path + ".1") == 1024 * 1024);
    auto size = fs::file_size(path);
    assert(size > 0 && size < 1024);
    logEvent(false, "ignored", "");
    assert(fs::file_size(path) == size);
}

void refresh() {
    Fixture f;
    auto root = f.path;
    writeFile(root / "a" / "a");
    writeFile(root / "b" / "b");
    Progress start;
    std::shared_ptr<Scan> s = scan(root, start, 2);
    auto rescan = [&] {
        std::this_thread::sleep_for(230ms);
        Progress p;
        s = reindex(std::move(s), p, 2);
        std::cout << "Updated " << p.entries << " entries (" << s->strategy << ")\n";
        assert(s->error.empty() && !p.skipped);
        check(*s, s->root);
        Progress verify;
        auto other = scan(root, verify, 1);
        assert(other->root.descendants == s->root.descendants);
        assert(other->root.bytes == s->root.bytes);
        assert(other->root.lastModified == s->root.lastModified);
    };
    rescan();
    writeFile(root / "a" / "a", 100000);
    writeFile(root / "c" / "d" / "leaf");
    rescan();
    fs::rename(root / "c", root / "e");
    fs::remove(root / "b" / "b");
    rescan();
    fs::create_hard_link(root / "a" / "a", root / "e" / "duplicate");
    rescan();
    assert(s->root.hasLinks);
    writeFile(root / "b" / "x");
    rescan();
    fs::remove(root / "a" / "a");
    rescan();
    auto &d = *named(s->root, "e").folder;
    removeEntry(d, &named(d, "duplicate"));
    assert(!s->root.hasLinks && s->root.descendants == 6);
    check(*s, s->root);
}

void palettesTest() {
    Fixture f;
    constexpr int64_t now = 1800000000, day = 86400;
    auto file = [&](const char *name, time_t modified, time_t accessed) {
        auto path = f.path / name;
        writeFile(path);
        timespec times[] = {{accessed, 0}, {modified, 0}};
        assert(utimensat(AT_FDCWD, path.c_str(), times, 0) == 0);
    };
    for (auto name : {"Library/Caches/app/cache.db", "Library/Logs/app.LOG", ".gradle/gradle.properties",
                      ".gradle/caches/data", "node_modules/pkg/index.js", "tool.app/Contents/node_modules/pkg",
                      "project/Caches/work.db", "Caches", "notes.log", "data.TMP", "file.crdownload", ".tmp",
                      "mixed.APP/.cache/binary", "shared.tmp", "CMakeFiles/config", ".git/lost.tmp",
                      "project/__pycache__/test.pyc"})
        file(name, now - 31 * day, now - 30 * day);
    file("active.tmp", now - 10 * day, now - 1);
    file("new.part", now - day, now - 20 * day);
    file("limit.part", now - 7 * day, now - 7 * day);
    file("project/lib/main.jar", now - day, now - 200 * day);
    fs::create_hard_link(f.path / "shared.tmp", f.path / "copy");
    fs::create_symlink("notes.log", f.path / "link.tmp");
    Progress p;
    auto s = scan(f.path, p, 2);
    assert(s->error.empty() && !p.skipped);
    auto &root = s->root;
    auto hint = [&](fs::path path) {
        auto *dir = &root;
        for (auto part : path.parent_path()) dir = named(*dir, part.string()).folder.get();
        return overlayHint(*dir, named(*dir, path.filename().string()), Overlay::Cleanup, now);
    };
    for (auto name : {"active.tmp", "new.part", "Caches", ".gradle", ".gradle/gradle.properties",
                      "tool.app/Contents/node_modules/pkg", "project/Caches/work.db", "shared.tmp", "link.tmp",
                      "mixed.APP/.cache/binary", "notes.log", ".tmp", ".git/lost.tmp"})
        assert(hint(name) == "No cleanup hint");
    assert(hint(".gradle/caches/data") == "In a cache folder");
    assert(hint("project/__pycache__/test.pyc") == "In a cache folder");
    assert(hint("node_modules/pkg/index.js") == "Installed dependencies");
    assert(hint("Library/Caches") == "Cache folder");
    assert(hint("Library/Logs/app.LOG") == "Log file · 30+ days");
    assert(hint("CMakeFiles/config") == "Build output");
    assert(hint("data.TMP") == "Temporary file suffix · 7+ days");
    assert(hint("file.crdownload") == hint("limit.part") && hint("limit.part") != "No cleanup hint");
    Progress nested;
    auto inside = scan(f.path / "Library/Caches/app", nested);
    assert(inside->root.cleanup == CleanupGroup::Cache);

    auto &project = named(root, "project");
    auto &lib = *named(*project.folder, "lib").folder;
    auto &jar = named(lib, "main.jar");
    assert(project.modified == now - day && jar.modified == project.modified && jar.accessed == now - 200 * day);
    assert(overlayHint(lib, jar, Overlay::Kind, now) == "Compiled code");
    assert(overlayHint(lib, jar, Overlay::Modified, now) == "Modified within a week");
    assert(overlayHint(lib, jar, Overlay::LastUsed, now) == "Accessed 180–364 days ago");
    assert(overlayHint(lib, jar, Overlay::Folder, now, &root) == "project");
    assert(overlayHint(lib, jar, Overlay::Folder, now, project.folder.get()) == "lib");
    assert(overlayHint(lib, jar, Overlay::Folder, now, &lib) == "File in this folder");
    auto &cache = *named(*project.folder, "__pycache__").folder;
    auto &compiled = named(cache, "test.pyc");
    for (const auto *view : {&root, project.folder.get()})
        assert((colorOf(lib, jar, Overlay::Folder, now, view) ==
                colorOf(cache, compiled, Overlay::Folder, now, view)) == (view == &root));
    Entry e;
    assert(overlayHint(root, e, Overlay::Modified, now) == "Modification time unavailable");
    e.modified = now + day;
    assert(overlayHint(root, e, Overlay::Modified, now) == "Timestamp in the future");
    for (uint64_t limit = 1000000; limit <= 10000000000; limit *= 10) {
        e.bytes = limit - 1;
        auto before = colorOf(root, e, Overlay::Size, now);
        e.bytes++;
        assert(before != colorOf(root, e, Overlay::Size, now));
    }
    removeEntry(lib, &jar);
    assert(named(root, "project").modified == now - 31 * day);
}

void flatFolder() {
    Fixture f;
    for (int i = 0; i < 4100; ++i) writeFile(f.path / ("file-" + std::to_string(i)), 0);
    Progress p;
    auto s = scan(f.path, p, 4);
    assert(p.entries == 4100 && s->root.descendants == 4100 && !p.skipped);
    Progress canceled;
    canceled.cancel = true;
    auto partial = scan(f.path, canceled, 2);
    assert(partial->root.items.empty());
}

void many(size_t n) {
    auto storage = std::make_unique<Directory>();
    auto &d = *storage;
    d.items.reserve(n);
    for (size_t i = 0; i < n; ++i) {
        auto &e = d.items.emplace_back();
        auto name = "file-" + std::to_string(i) + (i % 2 ? ".jpg" : ".cpp");
        e.nameOffset = d.names.size();
        d.names.insert(d.names.end(), name.data(), name.data() + name.size() + 1);
        e.bytes = n - i;
        e.end = (d.bytes += e.bytes);
    }
    d.descendants = n;
    using Clock = std::chrono::steady_clock;
    auto elapsed = [](auto start) {
        return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
    };
    Listing list;
    list.begin(&d, Panel::Types, "");
    list.begin(&d, Panel::Largest, "");
    waitFor(list);
    assert(list.count() == n && list.size() == resultLimit && list.at(999).entry == &d.items[999]);
    auto t = Clock::now();
    list.begin(&d, Panel::Largest, "ext:jpg");
    waitFor(list);
    assert(list.count() == n / 2 && list.at(0).entry == &d.items[1]);
    auto search = elapsed(t);
    t = Clock::now();
    Rect bounds{4, 4, 1280, 800};
    auto tiles = layout(d, bounds);
    HitIndex index;
    index.build(tiles, bounds);
    auto map = elapsed(t);
    assert(tiles.size() < 50000 && !index.at(tiles, 3, 3));
    size_t count = 0;
    uint64_t mapped = 0;
    for (auto &tile : tiles) {
        mapped += tile.bytes();
        count += tile.count;
        auto r = tile.rect;
        assert(index.at(tiles, r.x + r.w / 2, r.y + r.h / 2) == &tile);
    }
    assert(count == n && mapped == d.bytes);
    t = Clock::now();
    for (int i = 0; i < 100000; ++i) assert(index.at(tiles, 4 + (i * 719) % 1280, 4 + (i * 719 / 1280) % 800));
    std::cout << n << " entries, " << sizeof(Entry) << " bytes per entry, " << tiles.size()
              << " tiles, map + index " << map << " ms, 100k hits " << elapsed(t) << " ms, extension search "
              << search << " ms\n";
    Directory nested;
    auto &folder = nested.items.emplace_back();
    folder.folder = std::move(storage);
    folder.end = folder.bytes = nested.bytes = folder.folder->bytes;
    tiles = layout(nested, bounds);
    index.build(tiles, bounds);
    for (auto &tile : tiles)
        if (!tile.entry) {
            auto r = tile.rect;
            assert(index.at(tiles, r.x + r.w / 2, r.y + r.h / 2) == &tile);
        }
}

int main(int argc, char **) {
    scanner();
    palettesTest();
    searchAndRestore();
    externalLinks();
    hitEdges();
    refresh();
    flatFolder();
    many(argc > 1 ? 1000000 : 100000);
    logging();
    std::cout << "Core tests passed\n";
}
