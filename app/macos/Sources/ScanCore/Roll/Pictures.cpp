#include "scancore/roll.hpp"

#include "scancore/io.hpp"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <map>
#include <stdexcept>
#include <vector>

namespace scancore {
namespace pictures {

namespace {

int sampled_count(int size, int step) {
    if (size <= 0) return 0;
    return (size - 1) / step + 1;
}

int black_at(const std::vector<int>& levels, int index) {
    return index >= 0 && static_cast<std::size_t>(index) < levels.size()
               ? levels[static_cast<std::size_t>(index)]
               : 0;
}

float clamp_low(float value) {
    // np.clip(value, 0.0, None)
    return value < 0.0f ? 0.0f : value;
}

}  // namespace

int stride(int height, int width, int max_side) {
    if (max_side <= 0) return 1;
    const int longest = std::max(std::max(height, width), 1);
    const int step =
        static_cast<int>(std::ceil(static_cast<double>(longest) / static_cast<double>(max_side)));
    return std::max(1, step);
}

std::vector<float> srgb_to_linear(const float* values, std::size_t count) {
    // NumPy keeps float32 and casts each Python scalar to
    // float32 before the operation.
    std::vector<float> out(count);
    const float kDiv = static_cast<float>(12.92);
    const float kAdd = static_cast<float>(0.055);
    const float kScale = static_cast<float>(1.055);
    const float kThreshold = static_cast<float>(0.04045);
    const float kGamma = static_cast<float>(2.4);
    for (std::size_t i = 0; i < count; ++i) {
        const float v = values[i];
        const float low = v / kDiv;
        const float high = std::pow((v + kAdd) / kScale, kGamma);
        out[i] = v <= kThreshold ? low : high;
    }
    return out;
}

std::vector<std::uint8_t> display(const float* rgb, int height, int width) {
    if (height < 0 || width < 0) {
        throw std::invalid_argument("preview needs an H x W x 3 array");
    }
    const std::size_t pixels = static_cast<std::size_t>(height) * width;
    if (pixels == 0) return {};
    std::vector<float> values(pixels * 3);
    std::vector<float> largest(pixels);
    for (std::size_t i = 0; i < pixels; ++i) {
        float r = rgb[i * 3 + 0];
        float g = rgb[i * 3 + 1];
        float b = rgb[i * 3 + 2];
        if (!std::isfinite(r)) r = 0.0f;
        if (!std::isfinite(g)) g = 0.0f;
        if (!std::isfinite(b)) b = 0.0f;
        values[i * 3 + 0] = r;
        values[i * 3 + 1] = g;
        values[i * 3 + 2] = b;
        largest[i] = std::max(r, std::max(g, b));
    }
    std::vector<float> sorted = largest;
    std::sort(sorted.begin(), sorted.end());
    const double index = static_cast<double>(pixels - 1) * 0.997;
    const std::size_t lo = static_cast<std::size_t>(std::floor(index));
    const std::size_t hi = std::min(sorted.size() - 1,
                                    static_cast<std::size_t>(std::ceil(index)));
    const double t = index - static_cast<double>(lo);
    const double a = sorted[lo];
    const double b = sorted[hi];
    const double interp = (t >= 0.5) ? b - (b - a) * (1.0 - t) : a + (b - a) * t;
    const double high = static_cast<double>(static_cast<float>(interp));
    const double gain = high > 0.0 ? 1.0 / high : 1.0;
    const float gain_f = static_cast<float>(gain);
    const float gamma = static_cast<float>(1.0 / 2.2);
    std::vector<std::uint8_t> out(pixels * 3);
    for (std::size_t i = 0; i < pixels * 3; ++i) {
        const float product = values[i] * gain_f;
        float scaled = product;
        if (scaled < 0.0f) scaled = 0.0f;
        if (scaled > 1.0f) scaled = 1.0f;
        const float encoded = std::pow(scaled, gamma);
        const float rounded = std::nearbyint(encoded * 255.0f);
        if (!(rounded > 0.0f)) {
            out[i] = 0;
        } else if (rounded >= 255.0f) {
            out[i] = 255;
        } else {
            out[i] = static_cast<std::uint8_t>(rounded);
        }
    }
    return out;
}

ChannelCoords channel_coords(const int pattern[2][2]) {
    std::map<int, std::vector<std::pair<int, int>>> coords;
    for (int y = 0; y < 2; ++y) {
        for (int x = 0; x < 2; ++x) {
            coords[pattern[y][x]].emplace_back(y, x);
        }
    }
    if (coords.find(0) == coords.end() || coords.find(2) == coords.end()) {
        throw std::invalid_argument("unexpected CFA pattern");
    }
    struct Green {
        int index;
        int y;
        int x;
    };
    std::vector<Green> greens;
    if (coords.count(1)) {
        for (const auto& site : coords[1]) greens.push_back({1, site.first, site.second});
    }
    if (coords.count(3)) {
        for (const auto& site : coords[3]) greens.push_back({3, site.first, site.second});
    }
    if (greens.size() != 2) {
        throw std::invalid_argument("unexpected green sites in CFA pattern");
    }
    ChannelCoords out;
    out.ri = 0;
    out.ry = coords[0][0].first;
    out.rx = coords[0][0].second;
    out.g1i = greens[0].index;
    out.g1y = greens[0].y;
    out.g1x = greens[0].x;
    out.g2i = greens[1].index;
    out.g2y = greens[1].y;
    out.g2x = greens[1].x;
    out.bi = 2;
    out.by = coords[2][0].first;
    out.bx = coords[2][0].second;
    return out;
}

SampledChannel pixelshift_channel(const PixelShiftInput& input, int index,
                                  int max_side) {
    const int planes = input.planes;
    const int colours = input.num_colors < 0 ? planes : input.num_colors;
    bool quad = false;
    if (planes == 4 && colours == 4) {
        quad = true;
    } else if (planes == 3) {
        quad = false;
    } else {
        throw std::invalid_argument("unsupported raw layout");
    }
    const int height = input.height;
    const int width = input.width;
    SampledChannel out;
    out.full_width = width;
    out.full_height = height;
    const int step = stride(height, width, max_side);
    const int rows = sampled_count(height, step);
    const int cols = sampled_count(width, step);
    out.height = rows;
    out.width = cols;
    out.data.resize(static_cast<std::size_t>(rows) * cols);
    const int bl0 = black_at(input.black_levels, 0);
    const int bl1 = black_at(input.black_levels, 1);
    const int bl2 = black_at(input.black_levels, 2);
    const int bl3 = black_at(input.black_levels, 3);
    const int white = input.white_level;
    const float den0 = static_cast<float>(std::max<std::int64_t>(
        1, static_cast<std::int64_t>(white) - bl0));
    const float den2 = static_cast<float>(std::max<std::int64_t>(
        1, static_cast<std::int64_t>(white) - bl2));
    const double g_black = (static_cast<double>(bl1) + static_cast<double>(bl3)) / 2.0;
    const double den_g_double =
        std::max(1.0, static_cast<double>(white) - g_black);
    const float den_g = static_cast<float>(den_g_double);
    const float den1_float = static_cast<float>(std::max<std::int64_t>(
        1, static_cast<std::int64_t>(white) - bl1));
    const std::size_t pitch =
        input.row_values != 0 ? input.row_values : static_cast<std::size_t>(width) * planes;
    for (int sy = 0; sy < rows; ++sy) {
        const int y = sy * step;
        for (int sx = 0; sx < cols; ++sx) {
            const int x = sx * step;
            const std::uint16_t* pixel =
                input.pixels + y * pitch + static_cast<std::size_t>(x) * planes;
            float result = 0.0f;
            if (quad) {
                if (index == 0) {
                    const float arr = static_cast<float>(pixel[0]) - static_cast<float>(bl0);
                    result = arr / den0;
                } else if (index == 1) {
                    const float first =
                        (static_cast<float>(pixel[1]) - static_cast<float>(bl1)) / 2.0f;
                    const float second =
                        (static_cast<float>(pixel[3]) - static_cast<float>(bl3)) / 2.0f;
                    const float arr = first + second;
                    result = arr / den_g;
                } else {
                    const float arr = static_cast<float>(pixel[2]) - static_cast<float>(bl2);
                    result = arr / den2;
                }
            } else {
                const int channel = index;
                if (channel < 0 || channel >= planes) {
                    throw std::invalid_argument("unsupported raw layout");
                }
                const int bl = black_at(input.black_levels, channel);
                const float arr =
                    static_cast<float>(pixel[channel]) - static_cast<float>(bl);
                if (index == 1) {
                    result = arr / den1_float;
                } else {
                    const float den = static_cast<float>(std::max<std::int64_t>(
                        1, static_cast<std::int64_t>(white) - bl));
                    result = arr / den;
                }
            }
            out.data[static_cast<std::size_t>(sy) * cols + sx] = clamp_low(result);
        }
    }
    return out;
}

SampledChannel superpixel_channel(const SuperpixelInput& input, int index,
                                  int max_side) {
    const RawSizes& sizes = input.sizes;
    int y0 = sizes.top_margin;
    int x0 = sizes.left_margin;
    int row0 = 0;
    int row1 = input.height;
    int col0 = 0;
    int col1 = input.width;
    if (sizes.crop_width > 0 && sizes.crop_height > 0) {
        auto clamp = [](int v, int lo, int hi) {
            return v < lo ? lo : (v > hi ? hi : v);
        };
        row0 = clamp(sizes.crop_top_margin, 0, input.height);
        row1 = clamp(sizes.crop_top_margin + sizes.crop_height, 0, input.height);
        col0 = clamp(sizes.crop_left_margin, 0, input.width);
        col1 = clamp(sizes.crop_left_margin + sizes.crop_width, 0, input.width);
        y0 += sizes.crop_top_margin;
        x0 += sizes.crop_left_margin;
    }
    int mh = std::max(0, row1 - row0);
    int mw = std::max(0, col1 - col0);
    mh -= mh % 2;
    mw -= mw % 2;
    const int out_h = mh / 2;
    const int out_w = mw / 2;
    if (out_h <= 0 || out_w <= 0) {
        throw std::invalid_argument("empty frame");
    }
    SampledChannel out;
    out.full_width = out_w;
    out.full_height = out_h;
    const int step = stride(out_h, out_w, max_side);
    const int stride2 = 2 * step;
    const int yoff = y0 & 1;
    const int xoff = x0 & 1;
    const ChannelCoords coords = channel_coords(input.pattern);
    const int rows = sampled_count(out_h, step);
    const int cols = sampled_count(out_w, step);
    out.height = rows;
    out.width = cols;
    out.data.resize(static_cast<std::size_t>(rows) * cols);

    auto plane_value = [&](int cy, int cx, int sy, int sx) -> std::uint16_t {
        const int row_start = (cy - yoff) & 1;
        const int col_start = (cx - xoff) & 1;
        const int row = row0 + row_start + sy * stride2;
        const int col = col0 + col_start + sx * stride2;
        return input.mosaic[static_cast<std::size_t>(row) *
                                (input.row_values != 0 ? input.row_values : input.width) + col];
    };
    const int white = input.white_level;
    const int bl_ri = black_at(input.black_levels, coords.ri);
    const int bl_g1 = black_at(input.black_levels, coords.g1i);
    const int bl_g2 = black_at(input.black_levels, coords.g2i);
    const int bl_bi = black_at(input.black_levels, coords.bi);
    const float den_r = static_cast<float>(std::max<std::int64_t>(
        1, static_cast<std::int64_t>(white) - bl_ri));
    const float den_b = static_cast<float>(std::max<std::int64_t>(
        1, static_cast<std::int64_t>(white) - bl_bi));
    const double bl_g =
        (static_cast<double>(bl_g1) + static_cast<double>(bl_g2)) / 2.0;
    const float den_g = static_cast<float>(
        std::max(1.0, static_cast<double>(white) - bl_g));
    for (int sy = 0; sy < rows; ++sy) {
        for (int sx = 0; sx < cols; ++sx) {
            float result = 0.0f;
            if (index == 0) {
                const float arr =
                    static_cast<float>(plane_value(coords.ry, coords.rx, sy, sx)) -
                    static_cast<float>(bl_ri);
                result = arr / den_r;
            } else if (index == 1) {
                const float first =
                    (static_cast<float>(plane_value(coords.g1y, coords.g1x, sy, sx)) -
                     static_cast<float>(bl_g1)) /
                    2.0f;
                const float second =
                    (static_cast<float>(plane_value(coords.g2y, coords.g2x, sy, sx)) -
                     static_cast<float>(bl_g2)) /
                    2.0f;
                const float arr = first + second;
                result = arr / den_g;
            } else {
                const float arr =
                    static_cast<float>(plane_value(coords.by, coords.bx, sy, sx)) -
                    static_cast<float>(bl_bi);
                result = arr / den_b;
            }
            out.data[static_cast<std::size_t>(sy) * cols + sx] = clamp_low(result);
        }
    }
    return out;
}

SampledChannel tiff_channel(const std::string& path, int index, int max_side) {
    // Channel read through scancore::read_tiff_u16.
    const TiffImage image = read_tiff_u16(path);
    if (index < 0 || index >= 3) {
        throw std::invalid_argument("expected RGB TIFF");
    }
    SampledChannel out;
    out.full_width = image.width;
    out.full_height = image.height;
    const int step = stride(image.height, image.width, max_side);
    const int rows = sampled_count(image.height, step);
    const int cols = sampled_count(image.width, step);
    out.height = rows;
    out.width = cols;
    out.data.resize(static_cast<std::size_t>(rows) * cols);
    for (int sy = 0; sy < rows; ++sy) {
        const int y = sy * step;
        for (int sx = 0; sx < cols; ++sx) {
            const int x = sx * step;
            const std::size_t offset =
                (static_cast<std::size_t>(y) * image.width + x) * 3;
            const std::uint16_t value = image.rgb[offset + static_cast<std::size_t>(index)];
            out.data[static_cast<std::size_t>(sy) * cols + sx] =
                static_cast<float>(value) / 65535.0f;
        }
    }
    return out;
}

std::vector<std::uint8_t> mirror_horizontal(const std::vector<std::uint8_t>& rgb,
                                            int height, int width) {
    std::vector<std::uint8_t> out(rgb.size());
    for (int y = 0; y < height; ++y) {
        for (int x = 0; x < width; ++x) {
            for (int c = 0; c < 3; ++c) {
                const std::size_t src =
                    (static_cast<std::size_t>(y) * width + x) * 3 + c;
                const std::size_t dst =
                    (static_cast<std::size_t>(y) * width + (width - 1 - x)) * 3 + c;
                out[dst] = rgb[src];
            }
        }
    }
    return out;
}

std::vector<std::uint8_t> true_picture(const std::vector<float>& r,
                                       const std::vector<float>& g,
                                       const std::vector<float>& b, int height,
                                       int width) {
    const std::size_t count = static_cast<std::size_t>(height) * width;
    if (r.size() != count || g.size() != count || b.size() != count) {
        throw std::invalid_argument("captures differ in size");
    }
    std::vector<float> rgb(count * 3);
    for (std::size_t i = 0; i < count; ++i) {
        rgb[i * 3 + 0] = r[i];
        rgb[i * 3 + 1] = g[i];
        rgb[i * 3 + 2] = b[i];
    }
    const std::vector<std::uint8_t> shown = display(rgb.data(), height, width);
    return mirror_horizontal(shown, height, width);
}

}  // namespace pictures
}  // namespace scancore
