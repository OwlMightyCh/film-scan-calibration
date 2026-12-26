#include "scancore/film.hpp"

#include <algorithm>
#include <stdexcept>
#include <string>

namespace scancore {

bool Controls::contains(const std::string& name) const {
    for (const std::string& n : names) {
        if (n == name) return true;
    }
    return false;
}

const Control& Controls::at(const std::string& name) const {
    for (size_t i = 0; i < names.size(); ++i) {
        if (names[i] == name) return items[i];
    }
    throw std::runtime_error("unknown control: " + name);
}

void Curve::s_ext(double x, double out[3]) const {
    if (g.size() < 2 || r.size() != g.size() || b.size() != g.size()) {
        throw std::runtime_error("curve is empty");
    }
    double h = x;
    if (h < g.front()) h = g.front();
    if (h > g.back()) h = g.back();
    double hr, hb;
    if (h >= g.back()) {
        hr = r.back();
        hb = b.back();
    } else {
        // np.interp: upper_bound interval, slope * (h - left) + value.
        size_t hi = static_cast<size_t>(std::upper_bound(g.begin(), g.end(), h) - g.begin());
        size_t i = hi == 0 ? 0 : hi - 1;
        if (i > g.size() - 2) i = g.size() - 2;
        double dr = (r[i + 1] - r[i]) / (g[i + 1] - g[i]);
        double db = (b[i + 1] - b[i]) / (g[i + 1] - g[i]);
        hr = dr * (h - g[i]) + r[i];
        hb = db * (h - g[i]) + b[i];
    }
    out[0] = x + hr - h;
    out[1] = x;
    out[2] = x + hb - h;
}

}  // namespace scancore
