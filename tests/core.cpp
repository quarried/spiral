#include "listing.hpp"
#include "usage.hpp"
#include "viewport.hpp"
#include "local_io.hpp"
#include <sstream>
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
    const auto deadline = std::chrono::steady_clock::now() + 10s;
    while (list.busy() && !list.finish() && std::chrono::steady_clock::now() < deadline)
        std::this_thread::sleep_for(1ms);
    assert(!list.busy() && list.error().empty());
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
    assert(progress.completed == 3 && progress.total == 3 && progress.stage == Progress::Stage::Mapping);
    assert(s->root.hasLinks);
    assert(check(*s, s->root) == total);
    auto &da = *named(s->root, "a").folder;
    auto &db = *named(s->root, "b").folder;
    assert(named(da, "file.png").bytes > 0 && !named(db, "copy.png").bytes);
    assert(!named(da, "recursive").folder);
    Progress checking;
    assert(unchangedForCleanup(*s, s->root, named(s->root, "a"), &checking));
    assert(checking.entries == da.descendants + 1);
    checking.cancel = true;
    assert(!unchangedForCleanup(*s, s->root, named(s->root, "a"), &checking));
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
    writeFile(f.path / "file.form\ffeed");
    Progress progress;
    auto scanResult = scan(f.path, progress);
    auto &d = scanResult->root;
    Listing list;
    for (int i = 0; i < 64; ++i) list.begin(&d, Panel::Types, i % 2 ? "" : "image");
    waitFor(list);
    assert(list.size() == 4);
    for (auto suffix : {longSuffix, std::string("foo ext:bar"), std::string("form\ffeed"), std::string()}) {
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

void localOnly() {
    constexpr int kind = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES;
    auto policy = [] { return getiopolicy_np(kind, IOPOL_SCOPE_THREAD); };
    int initial = policy();
    {
        LocalIO guard;
        assert(policy() == IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
        {
            LocalIO nested;
            assert(policy() == IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
        }
        assert(policy() == IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
    }
    assert(policy() == initial);

    Fixture f;
    auto locked = f.path / "locked";
    auto visible = f.path / "visible";
    writeFile(locked / "hidden");
    writeFile(visible / "file");
    if (!geteuid()) return;
    assert(!chmod(locked.c_str(), 0));
    Progress p;
    std::shared_ptr<Scan> s = scan(f.path, p);
    assert(policy() == initial);
    assert(s->root.skipped == 1 && p.skipped == 1 && s->skipped == 1);
    assert(named(s->root, "locked").folder->unread);
    assert(!named(s->root, "visible").folder->skipped);
    assert(!unchangedForCleanup(*s, s->root, named(s->root, "locked")));
    Listing list;
    list.begin(&s->root, Panel::Folder, "kind:unread");
    waitFor(list);
    assert(list.count() == 1 && list.at(0).entry == &named(s->root, "locked"));
    list.clear();
    writeFile(visible / "new", 12000);
    Progress update;
    s = reindex(s, update, 2, {visible});
    assert(s->root.skipped == 1 && s->root.descendants == 4);
    assert(s->strategy == "incremental");
    assert(!chmod(locked.c_str(), 0700));
    Progress granted;
    s = reindex(s, granted, 2);
    assert(!s->skipped && !s->root.skipped && s->root.descendants == 5);
    assert(unchangedForCleanup(*s, s->root, named(s->root, "locked")));
    writeFile(locked / "new");
    assert(!unchangedForCleanup(*s, s->root, named(s->root, "locked")));
}

void cloudItems() {
    Fixture f;
    writeFile(f.path / "Caches" / "local", 80);
    writeFile(f.path / "Caches" / "remote", 0);
    Progress p;
    std::shared_ptr<Scan> s = scan(f.path, p);
    auto &cache = *named(s->root, "Caches").folder;
    auto &remote = named(cache, "remote");
    cache.extras = std::make_unique<Directory::Extras>();
    cache.extras->emplace(remote.inode, Directory::Metadata{1, true});
    changeMeasure(*s, Measure::Logical);
    assert(!s->root.hasLinks && !s->root.skipped && s->root.cloudOnly == 1);
    assert(cache.fullyLocal(named(cache, "local")));
    assert(!cache.fullyLocal(remote) && !s->root.fullyLocal(named(s->root, "Caches")));
    assert(!unchangedForCleanup(*s, cache, remote));
    assert(!unchangedForCleanup(*s, s->root, named(s->root, "Caches")));
    assert(overlayHint(cache, remote, Overlay::Cleanup, time(nullptr)) == "No cleanup hint");
    Listing list;
    list.begin(&s->root, Panel::Folder, "kind:cloud");
    waitFor(list);
    assert(list.count() == 1 && list.at(0).entry == &remote);
    list.begin(&s->root, Panel::Folder, "kind:empty");
    waitFor(list);
    assert(!list.count());
    list.clear();
    Progress update;
    s = reindex(s, update, 2, {f.path / "Caches"});
    assert(s->strategy == "incremental" && !s->root.cloudOnly);
    assert(unchangedForCleanup(*s, s->root, named(s->root, "Caches")));
}

void startupPaths() {
    Fixture f;
    auto path = f.path / "nested" / "a";
    writeFile(path, 100);
    fs::path mount = "/System/Volumes/Data" + f.path.string();
    if (!fs::exists(mount) || !fs::equivalent(mount, f.path)) return;
    Progress p;
    std::shared_ptr<Scan> s = scan(mount, p, 2, Measure::Logical);
    writeFile(path, 200);
    Progress update;
    s = reindex(s, update, 2, {path.parent_path()});
    assert(s->strategy == "incremental" && s->root.bytes == 200);
    writeFile(path, 300);
    Progress external;
    s = reindex(s, external, 2);
    assert(s->root.bytes == 300);
}

void searchRanking() {
    Fixture f;
    writeFile(f.path / "Report.txt", 10);
    writeFile(f.path / "Annual Report.txt", 1000);
    writeFile(f.path / "Reports" / "ReportDraft.txt", 30);
    writeFile(f.path / "Reports" / "Other.txt", 50);
    writeFile(f.path / "Résumé.pdf", 20);
    writeFile(f.path / "QuarterlyTaxReturn.pdf", 40);
    writeFile(f.path / "ext:txt", 70);
    Progress p;
    auto s = scan(f.path, p, 2, Measure::Logical);
    Listing list;
    auto search = [&](std::string term, Panel panel = Panel::Folder) {
        list.begin(&s->root, panel, term, s->path);
        waitFor(list);
        for (size_t i = 0; i < list.size(); ++i) {
            auto [dir, entry] = list.at(i);
            assert(list.matches(*dir, *entry));
        }
    };
    search("report");
    assert(list.ranked() && list.count() == 4 && list.bytes() == 1090);
    assert(list.at(0).entry == &named(s->root, "Report.txt"));
    auto &reports = *named(s->root, "Reports").folder;
    auto &other = named(reports, "Other.txt");
    assert(!list.matches(reports, other) && list.matchesTile(Tile{{}, &reports, &other, false}));
    search("report", Panel::Largest);
    assert(!list.ranked() && list.count() == 3 && list.bytes() == 1040);
    assert(list.at(0).entry == &named(s->root, "Annual Report.txt"));
    search("qtr ext:pdf");
    assert(list.count() == 1 && list.bytes() == 40);
    search("resume");
    assert(list.count() == 1 && list.bytes() == 20);
    search("\"resume\"");
    assert(list.count() == 1 && list.bytes() == 20);
    search("path:\"" + s->path + "/Reports\"");
    assert(list.count() == 3 && list.bytes() == 80);
    search("reprot ext:txt -draft <100");
    assert(list.count() == 1 && list.bytes() == 10);
    search("\"reprot\"");
    assert(!list.count());
    search("\"ext:txt\"");
    assert(list.count() == 1 && list.bytes() == 70);
    search("path:reports");
    assert(list.count() == 3 && list.bytes() == 80);
    list.begin(&s->root, Panel::Types, "ext:txt");
    waitFor(list);
    assert(list.count() == 4 && list.size() == 1 && list.bytes() == 1090);
    auto *type = list.type(0);
    const Tile group{{}, &s->root, nullptr, false, static_cast<uint32_t>(s->root.items.size()), 0};
    list.highlight(*type);
    const auto deadline = std::chrono::steady_clock::now() + 5s;
    while (list.indexingType() && !list.finishMap() && std::chrono::steady_clock::now() < deadline)
        std::this_thread::sleep_for(1ms);
    assert(!list.indexingType());
    assert(list.matchesTile(group, type));
    assert(list.matchesTile(Tile{{}, &reports, &other, false}, type));
    auto *resume = &named(s->root, "Résumé.pdf");
    assert(!list.matchesTile(Tile{{}, &s->root, resume, false}, type));
    auto index = static_cast<uint32_t>(resume - s->root.items.data());
    assert(!list.matchesTile(Tile{{}, &s->root, nullptr, false, 1, index}, type));
    list.begin(&s->root, Panel::Folder, "  \"\"   ");
    assert(!list.busy() && !list.filtered() && list.count() == s->root.items.size());

    assert(extension("test.ÉXT") == extension("test.éxt") && extension("test.ÉXT") != extension("test.ext"));
    writeFile(f.path / "one.ÉXT", 1);
    writeFile(f.path / "two.éxt", 2);
    writeFile(f.path / "three.ext", 3);
    list.clear();
    Progress expanded;
    s = scan(f.path, expanded, 2, Measure::Logical);
    search("ext:éXt", Panel::Largest);
    assert(list.count() == 2 && list.bytes() == 3);
}

void measurementsAndReports() {
    Fixture f;
    auto root = f.path / "scan";
    auto nested = root / "group";
    writeFile(nested / "a,\"quoted\"\nname.txt", 20);
    writeFile(nested / "removed", 10);
    writeFile(root / "stable", 50);
    writeFile(root / "sparse", 0);
    fs::resize_file(root / "sparse", 20 * 1024 * 1024);
    Progress p;
    auto s = scan(root, p);
    auto allocated = s->root.bytes;
    auto logical = s->root.otherBytes;
    assert(logical == 20 * 1024 * 1024 + 80);
    auto selection = ViewState(*s, s->root, {&s->root, &named(s->root, "sparse")});
    changeMeasure(*s, Measure::Logical);
    assert(check(*s, s->root) == logical && s->root.otherBytes == allocated);
    assert(selection.selection(*s).entry == &named(s->root, "sparse"));
    MapViewport camera;
    Rect view{0, 0, 900, 700};
    auto &group = *named(s->root, "group").folder;
    auto &tiny = named(group, "removed");
    assert(camera.reveal(s->root, view, group, tiny));
    auto tiles = layout(s->root, view, camera);
    assert(std::any_of(tiles.begin(), tiles.end(), [&](auto &t) { return t.entry == &tiny; }));
    assert(camera.zoom() > 1);
    camera.fit();
    assert(camera.fitted());
    std::stringstream csv;
    Progress save;
    writeUsage(csv, *s, s->root, save);
    assert(save.entries == s->root.descendants);
    changeMeasure(*s, Measure::Allocated);
    assert(check(*s, s->root) == allocated);
    std::istringstream unchanged(csv.str());
    Progress verify;
    auto unchangedReport = compareUsage(unchanged, *s, s->root, verify);
    assert(!unchangedReport.files.total && !unchangedReport.folders.total);
    fs::remove(nested / "removed");
    writeFile(nested / "a,\"quoted\"\nname.txt", 500);
    writeFile(root / "new", 100);
    Progress refresh;
    s = scan(root, refresh, 2, Measure::Logical);
    Progress comparison;
    auto report = compareUsage(csv, *s, s->root, comparison);
    assert(report.files.total == 3 && report.folders.total == 1);
    assert(report.before == logical && report.after == logical + 570);
    assert(report.files.largest[0].kind == ChangeKind::Grew && report.files.largest[0].difference() == 480);
    assert(report.files.largest[1].kind == ChangeKind::Added);
    assert(report.files.largest[2].kind == ChangeKind::Removed && !report.files.largest[2].inode);
    assert(report.folders.largest[0].difference() == 470);
    std::istringstream incomplete(csv.str().substr(0, csv.str().size() - 1));
    try {
        compareUsage(incomplete, *s, s->root, comparison);
        assert(false);
    } catch (const std::runtime_error &) {
    }

    Fixture partial;
    auto unread = partial.path / "locked";
    auto readable = partial.path / "visible";
    writeFile(unread / "hidden.txt", 20);
    writeFile(readable / "ordinary.txt", 10);
    writeFile(partial.path / "replacement", 1);
    Progress initial;
    auto clear = scan(partial.path, initial, 2, Measure::Logical);
    std::stringstream clearCSV;
    Progress exportClear;
    writeUsage(clearCSV, *clear, clear->root, exportClear);
    auto orphaned = clearCSV.str();
    auto child = orphaned.find("/locked/hidden.txt");
    assert(child != std::string::npos);
    orphaned.insert(child + 7, "-missing");
    std::istringstream edited(orphaned);
    try {
        Progress reading;
        compareUsage(edited, *clear, clear->root, reading);
        assert(false);
    } catch (const std::runtime_error &) {
    }
    if (geteuid()) {
        assert(!chmod(unread.c_str(), 0));
        fs::remove(partial.path / "replacement");
        fs::create_symlink("x", partial.path / "replacement");
        writeFile(readable / "new.txt", 30);
        Progress scanPartial;
        auto restricted = scan(partial.path, scanPartial, 2, Measure::Logical);
        assert(!chmod(unread.c_str(), 0700));
        Progress compareRestricted;
        auto changed = compareUsage(clearCSV, *restricted, restricted->root, compareRestricted);
        assert(changed.partial && changed.files.total == 3 && changed.folders.total == 1);
        assert(compareRestricted.entries > restricted->root.descendants);
        std::stringstream limited;
        Progress exportLimited;
        writeUsage(limited, *restricted, restricted->root, exportLimited);
        Progress compareClear;
        auto regained = compareUsage(limited, *clear, clear->root, compareClear);
        assert(regained.partial && regained.files.total == 3 && regained.folders.total == 1);

        // Older reports have the aggregate Unread field only.
        auto legacy = limited.str();
        legacy.erase(legacy.find(",Direct Unread"), std::strlen(",Direct Unread"));
        for (size_t end = legacy.find("\r\n") + 2; (end = legacy.find("\r\n", end)) != std::string::npos;)
            legacy.erase(end - 2, 2);
        std::istringstream oldFormat(legacy);
        Progress compareLegacy;
        auto old = compareUsage(oldFormat, *clear, clear->root, compareLegacy);
        assert(old.partial && old.files.total == 3 && old.folders.total == 1);
    }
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
        if (s->strategy == "incremental") assert(p.total && p.completed == p.total);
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

void deepFolder() {
    Fixture f;
    const std::string name(180, 'a');
    auto deepest = f.path;
    std::vector<int> parents{open(f.path.c_str(), O_RDONLY | O_DIRECTORY)};
    assert(parents.back() >= 0);
    for (int i = 0; i < 8; ++i) {
        assert(mkdirat(parents.back(), name.c_str(), 0700) == 0);
        parents.push_back(openat(parents.back(), name.c_str(), O_RDONLY | O_DIRECTORY));
        assert(parents.back() >= 0);
        deepest /= name;
    }
    int fd = openat(parents.back(), "leaf", O_CREAT | O_WRONLY, 0600);
    assert(fd >= 0 && write(fd, "hello", 5) == 5);
    close(fd);
    Progress p;
    auto scanned = scan(f.path, p, 2, Measure::Logical);
    Progress inner;
    auto selected = scan(deepest, inner, 2, Measure::Logical);
    const bool live =
        !selected->root.items.empty() && stillMatches(*selected, selected->root, selected->root.items.front());
    assert(unlinkat(parents.back(), "leaf", 0) == 0);
    for (size_t i = parents.size() - 1; i > 0; --i) {
        close(parents[i]);
        assert(unlinkat(parents[i - 1], name.c_str(), AT_REMOVEDIR) == 0);
    }
    close(parents.front());
    assert(scanned->error.empty() && scanned->skipped == 0 && scanned->root.bytes == 5);
    assert(p.entries == 9 && scanned->root.descendants == 9);
    assert(selected->error.empty() && !selected->skipped && selected->root.bytes == 5 && inner.entries == 1);
    assert(live && selected->volume.capacity && selected->volume.capacity == scanned->volume.capacity);
}

void changedDirectory() {
    Fixture f;
    auto dir = f.path / "locked";
    writeFile(dir / "leaf");
    Progress first;
    std::shared_ptr<Scan> scanned = scan(f.path, first);
    assert(scanned->error.empty() && scanned->root.descendants == 2);
    if (geteuid() != 0) {
        assert(chmod(dir.c_str(), 0) == 0);
        auto deadline = std::chrono::steady_clock::now() + 3s;
        while (!scanned->skipped && std::chrono::steady_clock::now() < deadline) {
            Progress changed;
            scanned = reindex(std::move(scanned), changed);
        }
        bool sawDenied = scanned->skipped == 1 && scanned->root.descendants == 1;
        assert(chmod(dir.c_str(), 0700) == 0);
        assert(sawDenied);
        Progress restored;
        scanned = reindex(std::move(scanned), restored);
        assert(!scanned->skipped && scanned->root.descendants == 2);
    }
    Progress duplicate;
    scanned = reindex(std::move(scanned), duplicate, 2, {dir, dir.string() + "/"});
    assert(scanned->error.empty() && scanned->root.descendants == 2);

    auto newFolder = f.path / "new" / "child";
    writeFile(newFolder / "leaf");
    Progress changed;
    scanned = reindex(std::move(scanned), changed, 2, {newFolder});
    assert(scanned->error.empty() && scanned->root.descendants == 5);

    Progress canceled;
    assert(canceled.requestCancel() && canceled.cancel && !canceled.beginCommit());
    Progress committing;
    assert(committing.beginCommit() && committing.committed());
    assert(!committing.requestCancel() && !committing.cancel);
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
    localOnly();
    cloudItems();
    startupPaths();
    searchRanking();
    measurementsAndReports();
    hitEdges();
    refresh();
    flatFolder();
    deepFolder();
    changedDirectory();
    many(argc > 1 ? 1000000 : 100000);
    logging();
    std::cout << "Core tests passed\n";
}
