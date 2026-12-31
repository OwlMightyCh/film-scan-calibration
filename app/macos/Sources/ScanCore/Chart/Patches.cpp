#include "Internal.hpp"

#include <limits>

#include "../parallel.hpp"

namespace scancore {

namespace chart_detail {

double median_inplace(std::vector<double>& vals) {
    // np.median propagates NaN.
    for (double v : vals) {
        if (std::isnan(v)) return std::numeric_limits<double>::quiet_NaN();
    }
    const std::size_t n = vals.size();
    const std::size_t k = n / 2;
    std::nth_element(vals.begin(), vals.begin() + static_cast<std::ptrdiff_t>(k), vals.end());
    const double upper = vals[k];
    if (n % 2 == 1) return upper;
    double lower = vals[0];
    for (std::size_t i = 1; i < k; ++i) {
        if (vals[i] > lower) lower = vals[i];
    }
    return (lower + upper) / 2.0;
}

MedDensity med_density_rect(const ChartImage& img, int x0, int y0, int x1, int y1) {
    const int rows = y1 - y0;
    const int cols = x1 - x0;
    const std::size_t samples = static_cast<std::size_t>(rows) * static_cast<std::size_t>(cols);
    std::vector<double> vals[3];
    for (int ch = 0; ch < 3; ++ch) vals[ch].reserve(samples);
    int bad = 0;
    for (int y = y0; y < y1; ++y) {
        const std::size_t row = static_cast<std::size_t>(y) * static_cast<std::size_t>(img.width);
        for (int x = x0; x < x1; ++x) {
            const std::size_t idx = (row + static_cast<std::size_t>(x)) * 3;
            for (int ch = 0; ch < 3; ++ch) {
                const double v = static_cast<double>(img.rgb[idx + static_cast<std::size_t>(ch)]);
                if (v > 0.0) {
                    vals[ch].push_back(-std::log10(v));
                } else {
                    ++bad;
                }
            }
        }
    }
    MedDensity out;
    for (int ch = 0; ch < 3; ++ch) {
        if (vals[ch].empty()) {
            out.med[static_cast<std::size_t>(ch)] = std::numeric_limits<double>::quiet_NaN();
        } else {
            out.med[static_cast<std::size_t>(ch)] = median_inplace(vals[ch]);
        }
    }
    out.bad = bad;
    return out;
}

}  // namespace chart_detail

N5Result n5_admissible(const std::vector<std::string>& flags) {
    // colorchecker_calibration.py:111 N5_BLOCKERS.
    static const char* const kBlockers[5] = {"EXCLUDED", "CLIPPED", "NO_DATA",
                                             "NONPOSITIVE", "WINDOW_OUTSIDE"};
    std::vector<std::string> bad;
    for (const std::string& f : flags) {
        for (const char* b : kBlockers) {
            if (f == b) {
                bad.push_back(f);
                break;
            }
        }
    }
    if (!bad.empty()) {
        std::string joined;
        for (std::size_t i = 0; i < bad.size(); ++i) {
            if (i) joined += ", ";
            joined += bad[i];
        }
        return {false,
                "Neutral 5 (patch 22) is the required anchor of every target and is flagged " +
                    joined + "; re-mark the corners or re-shoot the chart"};
    }
    return {true, ""};
}

PatchExtraction extract_patches(const ChartImage& img, const Mat3& H, double window) {
    PatchExtraction out;
    // Geometry in patch order, as the Python loop does: window_rect, then
    // window_inside (which inverts H at the first patch), then the bounds fail.
    Mat3 Hinv{};
    bool inv_ready = false;
    for (int p = 0; p < 24; ++p) {
        const int c = p % 6, r = p / 6;
        const Rect rc = window_rect(H, c, r, window);
        if (!inv_ready) {
            Hinv = chart_detail::invert3(H);
            inv_ready = true;
        }
        out.outside[static_cast<std::size_t>(p)] =
            !chart_detail::window_inside_inv(Hinv, c, r, rc);
        const bool bad_window =
            rc.x0 < 0 || rc.y0 < 0 || rc.x1 > img.width || rc.y1 > img.height ||
            (static_cast<__int128>(rc.x1) - static_cast<__int128>(rc.x0)) < 2 ||
            (static_cast<__int128>(rc.y1) - static_cast<__int128>(rc.y0)) < 2;
        if (bad_window) {
            throw ChartError(ChartError::Kind::Fail,
                             "ABORT: window of patch " + std::to_string(p + 1) +
                                 " lies outside the image (x " + std::to_string(rc.x0) + "-" +
                                 std::to_string(rc.x1) + ", y " + std::to_string(rc.y0) + "-" +
                                 std::to_string(rc.y1) + ")");
        }
        out.rects[static_cast<std::size_t>(p)] = rc;
    }
    parallel_for(24, [&](std::size_t idx) {
        const Rect rc = out.rects[idx];
        const int x0 = static_cast<int>(rc.x0), y0 = static_cast<int>(rc.y0);
        const int x1 = static_cast<int>(rc.x1), y1 = static_cast<int>(rc.y1);
        const chart_detail::MedDensity whole =
            chart_detail::med_density_rect(img, x0, y0, x1, y1);
        out.D[idx] = whole.med;
        out.nonpos[idx] = whole.bad;
        const int ym = (y1 - y0) / 2;
        const int xm = (x1 - x0) / 2;
        const int ys[4][2] = {{0, ym}, {0, ym}, {ym, y1 - y0}, {ym, y1 - y0}};
        const int xs[4][2] = {{0, xm}, {xm, x1 - x0}, {0, xm}, {xm, x1 - x0}};
        Vec3 qmed[4];
        for (int q = 0; q < 4; ++q) {
            qmed[q] = chart_detail::med_density_rect(img, x0 + xs[q][0], y0 + ys[q][0],
                                                     x0 + xs[q][1], y0 + ys[q][1])
                          .med;
        }
        Vec3 spread{};
        for (int ch = 0; ch < 3; ++ch) {
            bool nan = false;
            double lo = std::numeric_limits<double>::infinity();
            double hi = -std::numeric_limits<double>::infinity();
            for (int q = 0; q < 4; ++q) {
                const double v = qmed[q][static_cast<std::size_t>(ch)];
                if (std::isnan(v)) {
                    nan = true;
                } else {
                    if (v < lo) lo = v;
                    if (v > hi) hi = v;
                }
            }
            spread[static_cast<std::size_t>(ch)] =
                nan ? std::numeric_limits<double>::quiet_NaN() : hi - lo;
        }
        out.Q[idx] = spread;
    });
    return out;
}

}  // namespace scancore
