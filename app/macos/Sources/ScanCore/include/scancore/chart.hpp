#pragma once

#include <array>
#include <cstdint>
#include <optional>
#include <stdexcept>
#include <string>
#include <vector>

#include "scancore/colour.hpp"

namespace scancore {

// colorchecker_calibration_gui.py:33 DENS_STEP.
inline constexpr int kDensStep = 4;
// colorchecker_calibration.py:103 WINDOW_HALF_MAX.
inline constexpr double kWindowHalfMax = 0.40;
// chart_model.py:59 N5 (colorchecker_calibration.py:89); 0-based neutral 5.
inline constexpr int kN5 = 21;
// Grid window default.
inline constexpr double kGridWindow = 0.45;

// Error convention: messages match str(exception). Fail carries the SystemExit
// text ("ABORT: ...") raised by colorchecker_calibration.py:130 fail().
class ChartError : public std::runtime_error {
public:
    enum class Kind { Fail, ValueError, OverflowError, LinAlgError };
    ChartError(Kind kind, const std::string& message);
    Kind kind() const { return kind_; }

private:
    Kind kind_;
};

// height x width x 3 float32, RGB interleaved, row-major (the frame cache's
// float image). Not owned; must outlive the call (Grid copies what it needs).
struct ChartImage {
    int height = 0;
    int width = 0;
    const float* rgb = nullptr;
};

// Pixel window (x0, y0, x1, y1).
struct Rect {
    std::int64_t x0 = 0;
    std::int64_t y0 = 0;
    std::int64_t x1 = 0;
    std::int64_t y1 = 0;
};

// chart_model.py:351 apply_h.
std::vector<Vec2> apply_h(const Mat3& H, const std::vector<Vec2>& pts);

// chart_model.py:363 dlt_homography (with _normalise:357).
Mat3 dlt_homography(const std::vector<Vec2>& src, const std::vector<Vec2>& dst);

// colorchecker_calibration.py:485-518.
Mat3 grid_homography(const std::vector<Vec2>& corners);
std::vector<Vec2> patch_centres(const Mat3& H);
double patch_pitch(const Mat3& H, int c, int r);
Rect window_rect(const Mat3& H, int c, int r, double window);
bool window_inside(const Mat3& H, int c, int r, const Rect& rect);

// colorchecker_calibration.py:521 n5_admissible.
struct N5Result {
    bool ok = false;
    std::string message;
};
N5Result n5_admissible(const std::vector<std::string>& flags);

// colorchecker_calibration.py:542 extract_patches (using _med_density:530).
struct PatchExtraction {
    std::array<Vec3, 24> D{};
    std::array<Vec3, 24> Q{};
    std::array<int, 24> nonpos{};
    std::array<Rect, 24> rects{};
    std::array<bool, 24> outside{};
};
PatchExtraction extract_patches(const ChartImage& img, const Mat3& H, double window);

// Grid: the geometry the grid editor computes,
// without the matplotlib window.
class Grid {
public:
    Grid(std::vector<Vec2> corners, const ChartImage& image,
         double window = kGridWindow);

    static std::vector<Vec2> default_corners(int w, int h);

    double patch_median_g(const Rect& rect) const;

    void update();
    void rotate();
    void flip();

    bool grey_order_ok() const { return grey_ok; }
    std::optional<std::string> blocker() const;

    std::vector<Vec2> corners;
    double window = kGridWindow;
    int dens_height = 0;
    int dens_width = 0;
    std::vector<double> dens;  // dens_height x dens_width x 3 float64
    std::vector<Rect> rects;
    std::vector<Rect> windows;
    std::array<bool, 24> inside{};
    // Local dg of update(): densities of the G channel of patches 19..24.
    std::array<double, 6> grey_medians{};
    bool grey_ok = false;
    bool degenerate = false;
    std::string status;
};

}  // namespace scancore
