#include "viewport.hpp"
#include <algorithm>
#include <cmath>

namespace spiral {
namespace {
using Items = std::vector<Entry>;
uint64_t prefix(const Items &a, size_t i) {
    return i ? a[i - 1].end : 0;
}

size_t endOf(const Directory &d) {
    return std::partition_point(d.items.begin(), d.items.end(), [](const Entry &e) { return e.bytes != 0; }) -
           d.items.begin();
}

bool contains(Rect r, MapPoint p) {
    return p.x >= r.x && p.y >= r.y && p.x < r.x + r.w && p.y < r.y + r.h;
}

bool intersects(Rect r, Rect clip) {
    return r.w > 0 && r.h > 0 && r.x < clip.x + clip.w && r.y < clip.y + clip.h && r.x + r.w > clip.x &&
           r.y + r.h > clip.y;
}

bool aggregate(Rect r) {
    return r.w * r.h < 72 || r.w < 3 || r.h < 3;
}

struct Split {
    size_t index;
    double fraction;
    bool valid() const { return fraction > 0 && fraction < 1; }
};

Split bisect(const Items &items, size_t lo, size_t hi) {
    uint64_t start = prefix(items, lo), total = prefix(items, hi) - start;
    auto mid = std::lower_bound(items.begin() + lo, items.begin() + hi, start + total / 2,
                                [](const Entry &e, uint64_t target) { return e.end < target; });
    size_t split = mid - items.begin() + 1;
    auto distance = [&](size_t i) { return std::abs(double(prefix(items, i) - start) - double(total) / 2); };
    if (split > lo + 1 && (split == hi || distance(split - 1) < distance(split))) --split;
    return {split, double(prefix(items, split) - start) / double(total)};
}

// Keep the split axis independent of screen-sized gutters and labels. A folder
// gaining a header during a pinch must not flip the orientation of its children.
struct Region {
    Rect box;
    double aspect;

    Region part(double fraction, bool second) const {
        double size = second ? 1 - fraction : fraction;
        if (aspect >= 1)
            return {{box.x + (second ? box.w * fraction : 0), box.y, box.w * size, box.h}, aspect * size};
        return {{box.x, box.y + (second ? box.h * fraction : 0), box.w, box.h * size}, aspect / size};
    }

    double inset() const { return std::clamp(std::min(box.w, box.h) / 18, 1., 2.5); }
    double top() const { return std::max(inset(), std::min({19., (box.w - 55) * .55, (box.h - 28) * .72})); }

    bool opens(const Entry &e, unsigned depth) const {
        return e.folder && e.folder->bytes && box.w > 10 && box.h > 10 && depth < 128;
    }

    Region contents() const {
        double pad = inset(), title = top();
        return {{box.x + pad, box.y + title, box.w - 2 * pad, box.h - title - pad}, aspect};
    }
};

void divide(std::vector<Tile> &tiles, const Directory &d, size_t lo, size_t hi, Region area, Rect clip,
            unsigned depth) {
    if (lo >= hi || !intersects(area.box, clip)) return;
    if (hi - lo == 1) {
        const auto &e = d.items[lo];
        bool branch = area.opens(e, depth);
        tiles.push_back({area.box, &d, &e, branch && area.top() == 19});
        if (branch) divide(tiles, *e.folder, 0, endOf(*e.folder), area.contents(), clip, depth + 1);
        return;
    }
    Split split = aggregate(area.box) ? Split{} : bisect(d.items, lo, hi);
    if (!split.valid()) {
        tiles.push_back({area.box, &d, nullptr, false, static_cast<uint32_t>(hi - lo), static_cast<uint32_t>(lo)});
        return;
    }
    divide(tiles, d, lo, split.index, area.part(split.fraction, false), clip, depth);
    divide(tiles, d, split.index, hi, area.part(split.fraction, true), clip, depth);
}

// Trace just the branch under the pointer. Gutters stay in screen points, so
// scaling the root alone would gradually push the target away from the finger.
MapPoint projectAnchor(const Directory &root, Region before, Region after, MapPoint point) {
    const Directory *dir = &root;
    size_t lo = 0, hi = endOf(root);
    unsigned depth = 0;
    while (lo < hi) {
        if (hi - lo == 1) {
            const Entry &entry = dir->items[lo];
            if (!before.opens(entry, depth) || !after.opens(entry, depth)) break;
            Region content = before.contents();
            if (!contains(content.box, point)) {
                if (point.y < content.box.y) {
                    before.box.h = before.top();
                    after.box.h = after.top();
                }
                break;
            }
            before = content;
            after = after.contents();
            dir = entry.folder.get();
            lo = 0;
            hi = endOf(*dir);
            ++depth;
        } else {
            if (aggregate(before.box) || aggregate(after.box)) break;
            Split split = bisect(dir->items, lo, hi);
            if (!split.valid()) break;
            bool second = !contains(before.part(split.fraction, false).box, point);
            before = before.part(split.fraction, second);
            after = after.part(split.fraction, second);
            if (second)
                lo = split.index;
            else
                hi = split.index;
        }
    }
    const Rect a = before.box, b = after.box;
    return {b.x + (point.x - a.x) * b.w / a.w, b.y + (point.y - a.y) * b.h / a.h};
}
}

uint64_t Tile::bytes() const {
    if (entry) return entry->bytes;
    return prefix(owner->items, first + count) - prefix(owner->items, first);
}

Rect MapViewport::canvas(Rect view) const {
    return {view.x + view.w * (.5 - scale * center.x), view.y + view.h * (.5 - scale * center.y), view.w * scale,
            view.h * scale};
}

void MapViewport::constrain() {
    double edge = .5 / scale;
    center.x = std::clamp(center.x, edge, 1 - edge);
    center.y = std::clamp(center.y, edge, 1 - edge);
}

bool MapViewport::pan(Rect view, MapPoint delta) {
    if (fitted() || view.w <= 0 || view.h <= 0 || !std::isfinite(delta.x) || !std::isfinite(delta.y)) return false;
    auto old = center;
    center.x -= delta.x / (view.w * scale);
    center.y -= delta.y / (view.h * scale);
    constrain();
    return old.x != center.x || old.y != center.y;
}

bool MapViewport::magnify(const Directory &root, Rect view, MapPoint anchor, double factor) {
    if (view.w <= 0 || view.h <= 0 || !std::isfinite(factor) || factor <= 0 || !std::isfinite(anchor.x) ||
        !std::isfinite(anchor.y))
        return false;
    double target = std::clamp(scale * factor, 1., maximum);
    if (target == scale) return false;
    if (target <= 1.000001) {
        fit();
        return true;
    }
    Rect previous = canvas(view);
    scale = target;
    anchor.x = std::clamp(anchor.x, view.x, view.x + view.w);
    anchor.y = std::clamp(anchor.y, view.y, view.y + view.h);
    double aspect = view.w / view.h;
    auto next = projectAnchor(root, {previous, aspect}, {canvas(view), aspect}, anchor);
    pan(view, {anchor.x - next.x, anchor.y - next.y});
    return true;
}

bool MapViewport::focus(const Directory &root, Rect view, Rect target) {
    if (target.w <= 0 || target.h <= 0 || view.w <= 0 || view.h <= 0) return false;
    double factor = std::min(view.w / target.w, view.h / target.h) * .88;
    MapPoint anchor{target.x + target.w / 2, target.y + target.h / 2};
    if (factor < 1.1 || !contains(view, anchor)) {
        if (!contains(view, anchor)) anchor = {view.x + view.w / 2, view.y + view.h / 2};
        factor = 2;
    }
    bool changed = magnify(root, view, anchor, factor);
    return pan(view, {view.x + view.w / 2 - anchor.x, view.y + view.h / 2 - anchor.y}) || changed;
}

bool MapViewport::reveal(const Directory &root, Rect view, const Directory &owner, const Entry &item) {
    if (!item.bytes || view.w <= 0 || view.h <= 0) return false;
    // Follow only the selected branch, including items hidden in a group of small files.
    std::vector<size_t> path;
    const Directory *child = nullptr;
    for (auto dir = &owner; dir; child = dir, dir = dir->parent) {
        auto found = std::find_if(dir->items.begin(), dir->items.end(),
                                  [&](const Entry &e) { return child ? e.folder.get() == child : &e == &item; });
        if (found == dir->items.end()) return false;
        path.push_back(found - dir->items.begin());
        if (dir == &root) break;
        if (!dir->parent || path.size() > 128) return false;
    }
    auto target = [&](const MapViewport &camera) -> Rect {
        auto *dir = &root;
        Region area{camera.canvas(view), view.w / view.h};
        unsigned depth = 0;
        for (auto it = path.rbegin(); it != path.rend(); ++it) {
            size_t lo = 0, hi = endOf(*dir);
            if (*it >= hi) return {};
            while (hi - lo > 1) {
                if (aggregate(area.box)) return {};
                auto split = bisect(dir->items, lo, hi);
                if (!split.valid()) return {};
                bool second = *it >= split.index;
                area = area.part(split.fraction, second);
                if (second)
                    lo = split.index;
                else
                    hi = split.index;
            }
            if (it + 1 == path.rend()) return area.box;
            const auto &entry = dir->items[*it];
            if (!area.opens(entry, depth++)) return {};
            dir = entry.folder.get();
            area = area.contents();
        }
        return {};
    };
    MapViewport camera;
    camera.scale = maximum;
    Rect full = target(camera);
    if (full.w < 2 || full.h < 2) return false;
    double factor = std::min(view.w / full.w, view.h / full.h);
    // Full-height or full-width tiles still need a visible response to Zoom to Selection.
    camera.scale = std::clamp(maximum * factor * .77, 1.35, maximum);
    Rect box = target(camera);
    while ((box.w < 6 || box.h < 6) && camera.scale < maximum) {
        camera.scale = std::min(maximum, camera.scale * 2);
        box = target(camera);
    }
    camera.pan(view, {view.x + (view.w - box.w) / 2 - box.x, view.y + (view.h - box.h) / 2 - box.y});
    *this = camera;
    return true;
}

std::vector<Tile> layout(const Directory &d, Rect view, const MapViewport &viewport) {
    std::vector<Tile> tiles;
    if (view.w > 0 && view.h > 0) divide(tiles, d, 0, endOf(d), {viewport.canvas(view), view.w / view.h}, view, 0);
    return tiles;
}

std::vector<Tile> layout(const Directory &d, Rect bounds) {
    return layout(d, bounds, {});
}

size_t HitIndex::column(double x) const {
    return std::min(columns - 1, size_t(std::max(0., x - bounds.x) / cell));
}
size_t HitIndex::row(double y) const {
    return std::min(rows - 1, size_t(std::max(0., y - bounds.y) / cell));
}
void HitIndex::build(const std::vector<Tile> &tiles, Rect rect) {
    bounds = rect;
    bins.clear();
    if (tiles.empty() || rect.w <= 0 || rect.h <= 0) return;
    cell = std::max({48., rect.w / 256, rect.h / 256});
    columns = std::ceil(rect.w / cell);
    rows = std::ceil(rect.h / cell);
    bins.resize(columns * rows);
    for (unsigned i = 0; i < tiles.size(); ++i) {
        const auto r = tiles[i].rect;
        if (!intersects(r, rect)) continue;
        auto x0 = column(r.x), x1 = column(r.x + r.w);
        auto y0 = row(r.y), y1 = row(r.y + r.h);
        for (size_t y = y0; y <= y1; ++y)
            for (size_t x = x0; x <= x1; ++x) bins[y * columns + x].push_back(i);
    }
}
const Tile *HitIndex::at(const std::vector<Tile> &tiles, double x, double y) const {
    if (!std::isfinite(x) || !std::isfinite(y) || tiles.empty() || bins.empty() || x < bounds.x || y < bounds.y ||
        x >= bounds.x + bounds.w || y >= bounds.y + bounds.h)
        return nullptr;
    auto &bin = bins[row(y) * columns + column(x)];
    for (auto it = bin.rbegin(); it != bin.rend(); ++it) {
        const auto &t = tiles[*it];
        auto r = t.rect;
        if (x >= r.x && y >= r.y && x < r.x + r.w && y < r.y + r.h) return &t;
    }
    return nullptr;
}
}
