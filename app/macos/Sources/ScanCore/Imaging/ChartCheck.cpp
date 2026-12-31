#include "Imaging.hpp"

#include <algorithm>
#include <cmath>
#include <vector>

#include "scancore/chart.hpp"
#include "scancore/colour.hpp"

namespace scancore {
namespace imaging {

ChartCheckGeometry chart_check_geometry(const double H[9], int width, int height) {
    // colorchecker_calibration.py:97 CHECK_WIDTH.
    constexpr double kCheckWidth = 1400.0;
    Mat3 matrix{};
    for (int i = 0; i < 3; ++i) {
        for (int j = 0; j < 3; ++j) matrix[i][j] = H[i * 3 + j];
    }
    // colorchecker_calibration.py:807 apply_h over the chart outline corners.
    const std::vector<Vec2> pts = apply_h(
        matrix, {{-0.5, -0.5}, {5.5, -0.5}, {-0.5, 3.5}, {5.5, 3.5}});
    double min_x = pts[0][0];
    double max_x = pts[0][0];
    double min_y = pts[0][1];
    double max_y = pts[0][1];
    for (const Vec2& p : pts) {
        min_x = std::min(min_x, p[0]);
        max_x = std::max(max_x, p[0]);
        min_y = std::min(min_y, p[1]);
        max_y = std::max(max_y, p[1]);
    }
    auto trunc_int = [](double value) { return static_cast<int>(value); };
    ChartCheckGeometry out;
    out.x0 = std::max(0, trunc_int(min_x));
    out.x1 = std::min(width, trunc_int(max_x) + 1);
    out.y0 = std::max(0, trunc_int(min_y));
    out.y1 = std::min(height, trunc_int(max_y) + 1);
    out.step = std::max(1, static_cast<int>(std::ceil(
                               static_cast<double>(out.x1 - out.x0) / kCheckWidth)));
    return out;
}

}  // namespace imaging
}  // namespace scancore
