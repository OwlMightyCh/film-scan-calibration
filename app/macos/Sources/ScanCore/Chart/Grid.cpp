#include "Internal.hpp"

#include <limits>

#include "../parallel.hpp"

namespace scancore {

namespace {

// colorchecker_calibration_gui.py:200 grey_order_ok.
bool grey_decreasing_order(const std::array<double, 6>& d) {
    for (double v : d) {
        if (!std::isfinite(v)) return false;
    }
    for (int i = 0; i + 1 < 6; ++i) {
        if (!((d[static_cast<std::size_t>(i + 1)] - d[static_cast<std::size_t>(i)]) < 0.0)) {
            return false;
        }
    }
    return true;
}

}  // namespace

Grid::Grid(std::vector<Vec2> corners_in, const ChartImage& image, double window_in)
    : corners(std::move(corners_in)), window(window_in) {
    dens_height = (image.height + kDensStep - 1) / kDensStep;
    dens_width = (image.width + kDensStep - 1) / kDensStep;
    dens.resize(static_cast<std::size_t>(std::max(0, dens_height)) *
                static_cast<std::size_t>(std::max(0, dens_width)) * 3);
    if (dens_height > 0 && dens_width > 0) {
        parallel_for(static_cast<std::size_t>(dens_height), [&](std::size_t yi) {
            const int y = static_cast<int>(yi) * kDensStep;
            for (int xi = 0; xi < dens_width; ++xi) {
                const int x = xi * kDensStep;
                const std::size_t src =
                    (static_cast<std::size_t>(y) * static_cast<std::size_t>(image.width) +
                     static_cast<std::size_t>(x)) * 3;
                const std::size_t dst =
                    (static_cast<std::size_t>(yi) * static_cast<std::size_t>(dens_width) +
                     static_cast<std::size_t>(xi)) * 3;
                for (int ch = 0; ch < 3; ++ch) {
                    double v = static_cast<double>(image.rgb[src + static_cast<std::size_t>(ch)]);
                    if (std::isnan(v)) {
                        dens[dst + static_cast<std::size_t>(ch)] = std::numeric_limits<double>::quiet_NaN();
                    } else {
                        // maximum(x, 1e-6) then -log10.
                        if (!(v > 1e-6)) v = 1e-6;
                        dens[dst + static_cast<std::size_t>(ch)] = -std::log10(v);
                    }
                }
            }
        });
    }
    grey_medians.fill(std::numeric_limits<double>::quiet_NaN());
    update();
}

std::vector<Vec2> Grid::default_corners(int w, int h) {
    const double x0 = 0.35 * static_cast<double>(w);
    const double x1 = 0.65 * static_cast<double>(w);
    const double y0 = 0.35 * static_cast<double>(h);
    const double y1 = 0.65 * static_cast<double>(h);
    return {{x0, y0}, {x1, y0}, {x0, y1}, {x1, y1}};
}

double Grid::patch_median_g(const Rect& rect) const {
    // int(v // DENS_STEP), clamp the start at 0, Python
    // slice semantics for the stop (max with the clamped start, then clamp to
    // the array length).
    std::int64_t x0 = chart_detail::floor_div_step(rect.x0);
    std::int64_t y0 = chart_detail::floor_div_step(rect.y0);
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    std::int64_t x1 = chart_detail::floor_div_step(rect.x1);
    std::int64_t y1 = chart_detail::floor_div_step(rect.y1);
    if (x1 < x0) x1 = x0;
    if (y1 < y0) y1 = y0;
    const std::int64_t dw = dens_width, dh = dens_height;
    if (x0 > dw) x0 = dw;
    if (y0 > dh) y0 = dh;
    if (x1 > dw) x1 = dw;
    if (y1 > dh) y1 = dh;
    if (x1 <= x0 || y1 <= y0) return std::numeric_limits<double>::quiet_NaN();
    const std::size_t rows = static_cast<std::size_t>(y1 - y0);
    const std::size_t cols = static_cast<std::size_t>(x1 - x0);
    std::vector<double> vals;
    vals.reserve(rows * cols);
    for (std::int64_t y = y0; y < y1; ++y) {
        for (std::int64_t x = x0; x < x1; ++x) {
            const std::size_t idx =
                (static_cast<std::size_t>(y) * static_cast<std::size_t>(dens_width) +
                 static_cast<std::size_t>(x)) * 3 + 1;
            vals.push_back(dens[idx]);
        }
    }
    return chart_detail::median_inplace(vals);
}

void Grid::update() {
    degenerate = false;
    try {
        const Mat3 H = grid_homography(corners);
        const Mat3 Hinv = chart_detail::invert3(H);
        std::vector<Rect> new_rects;
        new_rects.reserve(24);
        std::array<bool, 24> new_inside{};
        std::array<double, 6> dg{};
        for (int p = 0; p < 24; ++p) {
            const int c = p % 6, r = p / 6;
            const Rect rc = window_rect(H, c, r, window);
            new_rects.push_back(rc);
            new_inside[static_cast<std::size_t>(p)] =
                chart_detail::window_inside_inv(Hinv, c, r, rc);
            if (p >= 18) {
                dg[static_cast<std::size_t>(p - 18)] = patch_median_g(rc);
            }
        }
        rects = new_rects;
        windows = new_rects;
        inside = new_inside;
        grey_medians = dg;
        grey_ok = grey_decreasing_order(dg);
        if (grey_ok) {
            status = "grey column order OK";
        } else {
            status = "grey column runs the wrong way: use Rotate or Flip";
        }
    } catch (const std::exception&) {
        degenerate = true;
        rects.clear();
        windows.clear();
        inside.fill(false);
        grey_ok = false;
        grey_medians.fill(std::numeric_limits<double>::quiet_NaN());
        status = "grid is degenerate: move the handles apart";
    }
}

void Grid::rotate() {
    if (corners.size() < 4) {
        throw ChartError(ChartError::Kind::ValueError, "list index out of range");
    }
    const std::vector<Vec2> c = corners;
    corners = {c[2], c[0], c[3], c[1]};
    update();
}

void Grid::flip() {
    if (corners.size() < 4) {
        throw ChartError(ChartError::Kind::ValueError, "list index out of range");
    }
    const std::vector<Vec2> c = corners;
    corners = {c[1], c[0], c[3], c[2]};
    update();
}

std::optional<std::string> Grid::blocker() const {
    if (degenerate) return std::string("grid is degenerate: move the handles apart");
    if (!grey_ok) return std::string("grey column order is wrong: use Rotate or Flip");
    if (!inside[static_cast<std::size_t>(kN5)]) {
        return std::string(
            "the window of patch 22 (Neutral 5) leaves its patch: move the handles");
    }
    return std::nullopt;
}

}  // namespace scancore
