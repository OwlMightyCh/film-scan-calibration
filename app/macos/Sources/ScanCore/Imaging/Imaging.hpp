#pragma once

#include <cstdint>
#include <vector>

namespace scancore {
namespace imaging {

// Density limits. dens is height x width x channels
// float64 with at least three channels; only the first three are read.
void density_limits(const double* dens, int height, int width, int channels,
                    double lo[3], double hi[3]);

std::vector<std::uint8_t> density_preview(const double* dens, int height, int width,
                                          int channels, const double lo[3],
                                          const double hi[3]);

// Reversal preview on height x width x 3 float32
// pixels sampled with step (positive).
std::vector<std::uint8_t> reversal_preview(const float* rgb, int height, int width,
                                           int step, int& out_height, int& out_width);

// Negative preview on height x width x 3 float32
// pixels sampled with step (positive); lo and hi receive density_limits.
std::vector<std::uint8_t> negative_preview(const float* rgb, int height, int width,
                                           int step, double lo[3], double hi[3],
                                           int& out_height, int& out_width);

// Decode-crop mapping on already cropped float32
// pixels (height x width x 3): reversal_preview(sub, 1) or
// density_preview(-log10(max(sub, 1e-6)), lo, hi).
std::vector<std::uint8_t> crop_preview(const float* rgb, int height, int width,
                                       bool reversal, bool has_limits,
                                       const double* lo, const double* hi,
                                       double out_lo[3], double out_hi[3]);

// Pillow Image.resize(..., Resampling.LANCZOS) on height x width x channels
// uint8 samples (channels 1 or 3), exact fixed-point two-pass resampling.
std::vector<std::uint8_t> resize_lanczos(const std::uint8_t* src, int height,
                                         int width, int channels, int out_height,
                                         int out_width);

// colorchecker_calibration.py:805 write_chart_check crop geometry.
struct ChartCheckGeometry {
    int x0 = 0;
    int y0 = 0;
    int x1 = 0;
    int y1 = 0;
    int step = 1;
};
ChartCheckGeometry chart_check_geometry(const double H[9], int width, int height);

}  // namespace imaging
}  // namespace scancore
