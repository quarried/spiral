#include "spiral.hpp"
#include <algorithm>
#include <cmath>

namespace spiral {
namespace {
using Items = std::vector<Entry>;
uint64_t prefix(const Items &a, size_t i) {
    return i ? a[i - 1].end : 0;
}

void divide(std::vector<Tile> &tiles, const Directory &d, size_t lo, size_t hi, Rect r, unsigned depth) {
    if (lo >= hi || r.w <= 0 || r.h <= 0) return;
    const auto &items = d.items;
    if (hi - lo == 1) {
        const auto &e = items[lo];
        const bool branch = e.folder && e.folder->bytes && r.w > 10 && r.h > 10 && depth < 64;
        const bool header = branch && r.w > 90 && r.h > 55;
        tiles.push_back({r, &d, &e, header});
        if (branch) {
            double pad = r.w > 40 && r.h > 40 ? 2.5 : 1;
            double top = header ? 19 : pad;
            const auto &a = e.folder->items;
            auto end = std::partition_point(a.begin(), a.end(), [](const Entry &x) { return x.bytes != 0; });
            divide(tiles, *e.folder, 0, end - a.begin(), {r.x + pad, r.y + top, r.w - 2 * pad, r.h - top - pad},
                   depth + 1);
        }
        return;
    }
    if (r.w * r.h < 72 || r.w < 3 || r.h < 3) {
        tiles.push_back({r, &d, nullptr, false, static_cast<uint32_t>(hi - lo), static_cast<uint32_t>(lo)});
        return;
    }
    uint64_t start = prefix(items, lo), total = prefix(items, hi) - start;
    auto mid = std::lower_bound(items.begin() + lo, items.begin() + hi, start + total / 2,
                                [](const Entry &e, uint64_t target) { return e.end < target; });
    size_t split = mid - items.begin() + 1;
    if (split > lo + 1 && (split == hi || std::abs(double(prefix(items, split - 1) - start) - double(total) / 2) <
                                              std::abs(double(prefix(items, split) - start) - double(total) / 2)))
        --split;
    double fraction = double(prefix(items, split) - start) / double(total);
    if (fraction <= 0 || fraction >= 1) {
        tiles.push_back({r, &d, nullptr, false, static_cast<uint32_t>(hi - lo), static_cast<uint32_t>(lo)});
        return;
    }
    Rect a = r, b = r;
    if (r.w >= r.h) {
        a.w = r.w * fraction;
        b.x += a.w;
        b.w -= a.w;
    } else {
        a.h = r.h * fraction;
        b.y += a.h;
        b.h -= a.h;
    }
    divide(tiles, d, lo, split, a, depth);
    divide(tiles, d, split, hi, b, depth);
}
}

uint64_t Tile::bytes() const {
    if (entry) return entry->bytes;
    return prefix(owner->items, first + count) - prefix(owner->items, first);
}

std::vector<Tile> layout(const Directory &d, Rect bounds) {
    std::vector<Tile> tiles;
    auto end = std::partition_point(d.items.begin(), d.items.end(), [](const Entry &e) { return e.bytes != 0; });
    divide(tiles, d, 0, end - d.items.begin(), bounds, 0);
    return tiles;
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
        auto x0 = column(r.x), x1 = column(r.x + r.w);
        auto y0 = row(r.y), y1 = row(r.y + r.h);
        for (size_t y = y0; y <= y1; ++y)
            for (size_t x = x0; x <= x1; ++x) bins[y * columns + x].push_back(i);
    }
}
const Tile *HitIndex::at(const std::vector<Tile> &tiles, double x, double y) const {
    if (tiles.empty() || bins.empty() || x < bounds.x || y < bounds.y || x >= bounds.x + bounds.w ||
        y >= bounds.y + bounds.h)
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
