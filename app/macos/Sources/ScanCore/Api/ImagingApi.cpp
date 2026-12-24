#include "Common.hpp"

#include <algorithm>
#include <cstdint>
#include <cmath>
#include <cstring>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

#include "scancore/io.hpp"
#include "scancore_imaging.h"
#include "../Imaging/Imaging.hpp"

namespace {

using namespace scancore;
using namespace scancore::api_detail;

constexpr int kChartPreviewWidth = 1600;

template <typename T>
void copy_to_malloc(const std::vector<T>& values, T** out) {
    if (values.empty()) {
        *out = nullptr;
        return;
    }
    std::unique_ptr<T, decltype(&std::free)> buffer(
        alloc_array<T>(values.size()), &std::free);
    std::memcpy(buffer.get(), values.data(), values.size() * sizeof(T));
    *out = buffer.release();
}

std::vector<float> read_exr_floats(const std::string& path, int* height, int* width) {
    const ExrImage image = read_exr_f32(path);
    *height = image.height;
    *width = image.width;
    return image.rgb;
}

}  // namespace

extern "C" {

int sc_imaging_preview(const float* rgb, int height, int width, int step, int reversal,
                       uint8_t** out_rgb, int* out_height, int* out_width,
                       double lo[3], double hi[3], int* out_has_limits) {
    if (out_rgb != nullptr) *out_rgb = nullptr;
    if (out_height != nullptr) *out_height = 0;
    if (out_width != nullptr) *out_width = 0;
    if (out_has_limits != nullptr) *out_has_limits = 0;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_rgb == nullptr || out_height == nullptr || out_width == nullptr ||
            out_has_limits == nullptr) {
            throw std::invalid_argument("null output pointer");
        }
        if (step <= 0) throw std::invalid_argument("step must be positive");
        if (height < 0 || width < 0) {
            throw std::invalid_argument("image dimensions must be non-negative");
        }
        if (height > 0 && width > 0 && rgb == nullptr) {
            throw std::invalid_argument("null pixel buffer");
        }
        int h = 0;
        int w = 0;
        std::vector<std::uint8_t> preview;
        if (reversal != 0) {
            preview = imaging::reversal_preview(rgb, height, width, step, h, w);
            *out_has_limits = 0;
        } else {
            if (lo == nullptr || hi == nullptr) {
                throw std::invalid_argument("null density limits");
            }
            preview = imaging::negative_preview(rgb, height, width, step, lo, hi, h, w);
            *out_has_limits = 1;
        }
        copy_to_malloc(preview, out_rgb);
        *out_height = h;
        *out_width = w;
    });
}

int sc_imaging_density_limits(const double* dens, int height, int width, int channels,
                              double lo[3], double hi[3]) {
    return guard(SC_ERR_INVALID, [&]() {
        if (lo == nullptr || hi == nullptr) {
            throw std::invalid_argument("null density limits");
        }
        if (channels < 3) {
            throw std::invalid_argument("density array must have three channels");
        }
        if (height < 0 || width < 0) {
            throw std::invalid_argument("image dimensions must be non-negative");
        }
        if (height > 0 && width > 0 && dens == nullptr) {
            throw std::invalid_argument("null density buffer");
        }
        imaging::density_limits(dens, height, width, channels, lo, hi);
    });
}

int sc_imaging_density_preview(const double* dens, int height, int width, int channels,
                               const double lo[3], const double hi[3],
                               uint8_t** out_rgb) {
    if (out_rgb != nullptr) *out_rgb = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_rgb == nullptr) throw std::invalid_argument("null output pointer");
        if (lo == nullptr || hi == nullptr) {
            throw std::invalid_argument("null density limits");
        }
        if (channels < 3) {
            throw std::invalid_argument("density array must have three channels");
        }
        if (height < 0 || width < 0) {
            throw std::invalid_argument("image dimensions must be non-negative");
        }
        if (height > 0 && width > 0 && dens == nullptr) {
            throw std::invalid_argument("null density buffer");
        }
        const std::vector<std::uint8_t> preview =
            imaging::density_preview(dens, height, width, channels, lo, hi);
        copy_to_malloc(preview, out_rgb);
    });
}

int sc_imaging_decode_chart(const char* path, int reversal,
                            float** out_pixels, int* out_height, int* out_width,
                            uint8_t** out_preview, int* out_preview_height,
                            int* out_preview_width, int* out_step,
                            double lo[3], double hi[3], int* out_has_limits) {
    if (out_pixels != nullptr) *out_pixels = nullptr;
    if (out_height != nullptr) *out_height = 0;
    if (out_width != nullptr) *out_width = 0;
    if (out_preview != nullptr) *out_preview = nullptr;
    if (out_preview_height != nullptr) *out_preview_height = 0;
    if (out_preview_width != nullptr) *out_preview_width = 0;
    if (out_step != nullptr) *out_step = 0;
    if (out_has_limits != nullptr) *out_has_limits = 0;
    return guard(SC_ERR_IO, [&]() {
        if (path == nullptr || out_pixels == nullptr || out_height == nullptr ||
            out_width == nullptr || out_preview == nullptr ||
            out_preview_height == nullptr || out_preview_width == nullptr ||
            out_step == nullptr || out_has_limits == nullptr) {
            throw std::invalid_argument("null argument");
        }
        int height = 0;
        int width = 0;
        std::vector<float> pixels = read_exr_floats(path, &height, &width);
        const int step = std::max(
            1, static_cast<int>(std::ceil(static_cast<double>(width) /
                                          static_cast<double>(kChartPreviewWidth))));
        int ph = 0;
        int pw = 0;
        std::vector<std::uint8_t> preview;
        if (reversal != 0) {
            preview = imaging::reversal_preview(pixels.data(), height, width, step, ph, pw);
            *out_has_limits = 0;
        } else {
            if (lo == nullptr || hi == nullptr) {
                throw std::invalid_argument("null density limits");
            }
            preview = imaging::negative_preview(pixels.data(), height, width, step, lo, hi,
                                                ph, pw);
            *out_has_limits = 1;
        }
        copy_to_malloc(pixels, out_pixels);
        copy_to_malloc(preview, out_preview);
        *out_height = height;
        *out_width = width;
        *out_preview_height = ph;
        *out_preview_width = pw;
        *out_step = step;
    });
}

int sc_imaging_decode_crop(const char* path, int reversal, int x0, int y0, int x1, int y1,
                           const double* lo, const double* hi,
                           uint8_t** out_rgb, int* out_height, int* out_width,
                           int* out_x0, int* out_y0, int* out_x1, int* out_y1) {
    if (out_rgb != nullptr) *out_rgb = nullptr;
    if (out_height != nullptr) *out_height = 0;
    if (out_width != nullptr) *out_width = 0;
    if (out_x0 != nullptr) *out_x0 = 0;
    if (out_y0 != nullptr) *out_y0 = 0;
    if (out_x1 != nullptr) *out_x1 = 0;
    if (out_y1 != nullptr) *out_y1 = 0;
    return guard(SC_ERR_IO, [&]() {
        if (path == nullptr || out_rgb == nullptr || out_height == nullptr ||
            out_width == nullptr || out_x0 == nullptr || out_y0 == nullptr ||
            out_x1 == nullptr || out_y1 == nullptr) {
            throw std::invalid_argument("null argument");
        }
        int height = 0;
        int width = 0;
        const std::vector<float> pixels = read_exr_floats(path, &height, &width);
        const int cx0 = std::max(0, std::min(x0, width - 1));
        const int cy0 = std::max(0, std::min(y0, height - 1));
        const int cx1 = std::max(cx0 + 1, std::min(x1, width));
        const int cy1 = std::max(cy0 + 1, std::min(y1, height));
        const int ch = cy1 - cy0;
        const int cw = cx1 - cx0;
        std::vector<float> sub(static_cast<std::size_t>(ch) * static_cast<std::size_t>(cw) * 3);
        for (int y = 0; y < ch; ++y) {
            const std::size_t src =
                (static_cast<std::size_t>(cy0 + y) * static_cast<std::size_t>(width) +
                 static_cast<std::size_t>(cx0)) * 3;
            std::memcpy(sub.data() + static_cast<std::size_t>(y) * static_cast<std::size_t>(cw) * 3,
                        pixels.data() + src,
                        static_cast<std::size_t>(cw) * 3 * sizeof(float));
        }
        double computed_lo[3] = {0.0, 0.0, 0.0};
        double computed_hi[3] = {1.0, 1.0, 1.0};
        const bool has_limits = lo != nullptr && hi != nullptr;
        const std::vector<std::uint8_t> rgb =
            imaging::crop_preview(sub.data(), ch, cw, reversal != 0, has_limits, lo, hi,
                                  computed_lo, computed_hi);
        copy_to_malloc(rgb, out_rgb);
        *out_height = ch;
        *out_width = cw;
        *out_x0 = cx0;
        *out_y0 = cy0;
        *out_x1 = cx1;
        *out_y1 = cy1;
    });
}

int sc_imaging_resize_lanczos(const uint8_t* src, int height, int width, int channels,
                              int out_height, int out_width, uint8_t** out_rgb) {
    if (out_rgb != nullptr) *out_rgb = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_rgb == nullptr) throw std::invalid_argument("null output pointer");
        if (height <= 0 || width <= 0 || out_height <= 0 || out_width <= 0) {
            throw std::invalid_argument("image dimensions must be positive");
        }
        if (channels != 1 && channels != 3) {
            throw std::invalid_argument("channels must be 1 or 3");
        }
        if (src == nullptr) throw std::invalid_argument("null pixel buffer");
        const std::vector<std::uint8_t> resized =
            imaging::resize_lanczos(src, height, width, channels, out_height, out_width);
        copy_to_malloc(resized, out_rgb);
    });
}

int sc_imaging_chart_check_geometry(const double H[9], int width, int height,
                                    int* out_x0, int* out_y0, int* out_x1, int* out_y1,
                                    int* out_step) {
    if (out_x0 != nullptr) *out_x0 = 0;
    if (out_y0 != nullptr) *out_y0 = 0;
    if (out_x1 != nullptr) *out_x1 = 0;
    if (out_y1 != nullptr) *out_y1 = 0;
    if (out_step != nullptr) *out_step = 0;
    return guard(SC_ERR_INVALID, [&]() {
        if (H == nullptr || out_x0 == nullptr || out_y0 == nullptr ||
            out_x1 == nullptr || out_y1 == nullptr || out_step == nullptr) {
            throw std::invalid_argument("null argument");
        }
        if (width <= 0 || height <= 0) {
            throw std::invalid_argument("image dimensions must be positive");
        }
        const imaging::ChartCheckGeometry rect =
            imaging::chart_check_geometry(H, width, height);
        *out_x0 = rect.x0;
        *out_y0 = rect.y0;
        *out_x1 = rect.x1;
        *out_y1 = rect.y1;
        *out_step = rect.step;
    });
}

}  // extern "C"
