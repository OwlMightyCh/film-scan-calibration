#include "Imaging.hpp"

#include <cmath>
#include <cstdint>
#include <stdexcept>
#include <vector>

namespace scancore {
namespace imaging {
namespace {

// Pillow Resample.c: PRECISION_BITS = 32 - 8 - 2.
constexpr int kPrecisionBits = 22;
constexpr double kScale = 1048576.0 * 4.0;  // 1 << 22
constexpr std::int64_t kHalf = 1 << (kPrecisionBits - 1);
constexpr std::int64_t kClipHigh = 1 << (kPrecisionBits + 8);

double sinc_filter(double x) {
    if (x == 0.0) return 1.0;
    x = x * 3.14159265358979323846;
    return std::sin(x) / x;
}

double lanczos_filter(double x) {
    if (-3.0 <= x && x < 3.0) {
        return sinc_filter(x) * sinc_filter(x / 3.0);
    }
    return 0.0;
}

std::uint8_t clip8(std::int64_t value) {
    if (value >= kClipHigh) return 255;
    if (value <= 0) return 0;
    return static_cast<std::uint8_t>(value >> kPrecisionBits);
}

struct AxisWeights {
    std::vector<int> starts;
    std::vector<int> counts;
    std::vector<int> offsets;
    std::vector<std::int32_t> weights;
};

// Pillow Resample.c precompute_coeffs with the LANCZOS filter (support 3).
AxisWeights precompute_coeffs(int in_size, int out_size) {
    AxisWeights out;
    const double scale = static_cast<double>(in_size) / static_cast<double>(out_size);
    const double filterscale = scale < 1.0 ? 1.0 : scale;
    const double support = 3.0 * filterscale;
    const double ss = 1.0 / filterscale;
    out.starts.assign(static_cast<std::size_t>(out_size), 0);
    out.counts.assign(static_cast<std::size_t>(out_size), 0);
    out.offsets.assign(static_cast<std::size_t>(out_size) + 1, 0);
    out.weights.reserve(static_cast<std::size_t>(out_size) * 4);
    std::vector<double> k;
    for (int xx = 0; xx < out_size; ++xx) {
        const double center = (static_cast<double>(xx) + 0.5) * scale;
        int xmin = static_cast<int>(center - support + 0.5);
        if (xmin < 0) xmin = 0;
        int xmax = static_cast<int>(center + support + 0.5);
        if (xmax > in_size) xmax = in_size;
        const int n = xmax > xmin ? xmax - xmin : 0;
        k.assign(static_cast<std::size_t>(n), 0.0);
        double ww = 0.0;
        for (int i = 0; i < n; ++i) {
            const double w =
                lanczos_filter((static_cast<double>(xmin + i) - center + 0.5) * ss);
            k[static_cast<std::size_t>(i)] = w;
            ww += w;
        }
        if (ww != 0.0) {
            for (int i = 0; i < n; ++i) k[static_cast<std::size_t>(i)] /= ww;
        }
        out.starts[static_cast<std::size_t>(xx)] = xmin;
        out.counts[static_cast<std::size_t>(xx)] = n;
        out.offsets[static_cast<std::size_t>(xx)] =
            static_cast<int>(out.weights.size());
        for (int i = 0; i < n; ++i) {
            const double value = k[static_cast<std::size_t>(i)];
            const double scaled = value * kScale;
            std::int32_t fixed;
            if (value < 0.0) {
                fixed = static_cast<std::int32_t>(scaled - 0.5);
            } else {
                fixed = static_cast<std::int32_t>(scaled + 0.5);
            }
            out.weights.push_back(fixed);
        }
        out.offsets[static_cast<std::size_t>(xx) + 1] =
            static_cast<int>(out.weights.size());
    }
    return out;
}

std::vector<std::uint8_t> resample_horizontal(const std::uint8_t* src, int height,
                                              int width, int channels, int out_width) {
    const AxisWeights axis = precompute_coeffs(width, out_width);
    std::vector<std::uint8_t> out(
        static_cast<std::size_t>(height) * static_cast<std::size_t>(out_width) *
        static_cast<std::size_t>(channels));
    std::int64_t acc[4];
    for (int y = 0; y < height; ++y) {
        const std::uint8_t* row =
            src + static_cast<std::size_t>(y) * static_cast<std::size_t>(width) *
                      static_cast<std::size_t>(channels);
        for (int ox = 0; ox < out_width; ++ox) {
            const std::size_t s = static_cast<std::size_t>(ox);
            const int xmin = axis.starts[s];
            const int begin = axis.offsets[s];
            const int end = axis.offsets[s + 1];
            for (int c = 0; c < channels; ++c) acc[c] = kHalf;
            for (int i = begin; i < end; ++i) {
                const std::int64_t k = axis.weights[static_cast<std::size_t>(i)];
                const std::uint8_t* p =
                    row + static_cast<std::size_t>(xmin + (i - begin)) *
                              static_cast<std::size_t>(channels);
                for (int c = 0; c < channels; ++c) {
                    acc[c] += static_cast<std::int64_t>(p[c]) * k;
                }
            }
            std::uint8_t* dst =
                out.data() + (static_cast<std::size_t>(y) *
                                  static_cast<std::size_t>(out_width) +
                              s) *
                                 static_cast<std::size_t>(channels);
            for (int c = 0; c < channels; ++c) dst[c] = clip8(acc[c]);
        }
    }
    return out;
}

std::vector<std::uint8_t> resample_vertical(const std::uint8_t* src, int height,
                                            int width, int channels, int out_height) {
    const AxisWeights axis = precompute_coeffs(height, out_height);
    const std::size_t row_size =
        static_cast<std::size_t>(width) * static_cast<std::size_t>(channels);
    std::vector<std::uint8_t> out(
        static_cast<std::size_t>(out_height) * row_size);
    std::int64_t acc[4];
    for (int oy = 0; oy < out_height; ++oy) {
        const std::size_t s = static_cast<std::size_t>(oy);
        const int ymin = axis.starts[s];
        const int begin = axis.offsets[s];
        const int end = axis.offsets[s + 1];
        for (int x = 0; x < width; ++x) {
            for (int c = 0; c < channels; ++c) acc[c] = kHalf;
            for (int i = begin; i < end; ++i) {
                const std::int64_t k = axis.weights[static_cast<std::size_t>(i)];
                const std::uint8_t* p =
                    src + static_cast<std::size_t>(ymin + (i - begin)) * row_size +
                    static_cast<std::size_t>(x) * static_cast<std::size_t>(channels);
                for (int c = 0; c < channels; ++c) {
                    acc[c] += static_cast<std::int64_t>(p[c]) * k;
                }
            }
            std::uint8_t* dst =
                out.data() + s * row_size +
                static_cast<std::size_t>(x) * static_cast<std::size_t>(channels);
            for (int c = 0; c < channels; ++c) dst[c] = clip8(acc[c]);
        }
    }
    return out;
}

}  // namespace

std::vector<std::uint8_t> resize_lanczos(const std::uint8_t* src, int height,
                                         int width, int channels, int out_height,
                                         int out_width) {
    if (height <= 0 || width <= 0 || out_height <= 0 || out_width <= 0 ||
        (channels != 1 && channels != 3)) {
        throw std::invalid_argument("invalid image dimensions or channels");
    }
    const std::size_t count = static_cast<std::size_t>(height) *
                              static_cast<std::size_t>(width) *
                              static_cast<std::size_t>(channels);
    const bool horizontal = out_width != width;
    const bool vertical = out_height != height;
    if (!horizontal && !vertical) {
        return std::vector<std::uint8_t>(src, src + count);
    }
    // Pillow 13 ImagingResample pass order: horizontal first unless the
    // height is reduced by more than twice the width reduction.
    const int xdiff = width - out_width;
    const int ydiff = height - out_height;
    const bool horizontal_first = (ydiff < 1) || (ydiff <= 2 * xdiff);
    if (horizontal_first) {
        std::vector<std::uint8_t> current;
        const std::uint8_t* data = src;
        if (horizontal) {
            current = resample_horizontal(src, height, width, channels, out_width);
            data = current.data();
        }
        if (vertical) {
            return resample_vertical(data, height, horizontal ? out_width : width,
                                     channels, out_height);
        }
        return current;
    }
    std::vector<std::uint8_t> current =
        vertical ? resample_vertical(src, height, width, channels, out_height)
                 : std::vector<std::uint8_t>(src, src + count);
    const int cur_height = vertical ? out_height : height;
    if (horizontal) {
        return resample_horizontal(current.data(), cur_height, width, channels, out_width);
    }
    return current;
}

}  // namespace imaging
}  // namespace scancore
