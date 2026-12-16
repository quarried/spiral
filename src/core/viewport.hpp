#pragma once
#include "spiral.hpp"

namespace spiral {
struct MapPoint {
    double x, y;
};

// Center coordinates are fractions of the map, so resizing preserves the region in view.
class MapViewport {
    double scale = 1;
    MapPoint center{.5, .5};
    void constrain();

  public:
    static constexpr double maximum = 65536;
    double zoom() const { return scale; }
    bool fitted() const { return scale == 1; }
    void fit() { *this = {}; }
    Rect canvas(Rect view) const;
    bool pan(Rect view, MapPoint delta);
    bool magnify(const Directory &root, Rect view, MapPoint anchor, double factor);
    bool focus(const Directory &root, Rect view, Rect target);
    bool reveal(const Directory &root, Rect view, const Directory &owner, const Entry &item);
};

std::vector<Tile> layout(const Directory &dir, Rect view, const MapViewport &viewport);
}
