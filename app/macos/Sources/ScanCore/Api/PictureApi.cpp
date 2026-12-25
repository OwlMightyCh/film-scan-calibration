#include "Common.hpp"

#include <algorithm>
#include <atomic>
#include <cctype>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <memory>
#include <stdexcept>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "scancore_pictures.h"
#include "scancore/raw.hpp"

namespace {

using namespace scancore;
using namespace scancore::api_detail;

// pathlib.PurePath.name for a POSIX path.
std::string path_name(const std::string& path) {
    if (path.empty()) return "";
    std::size_t end = path.size();
    while (end > 1 && path[end - 1] == '/') --end;
    const std::size_t slash = path.rfind('/', end - 1);
    if (slash == std::string::npos) return path.substr(0, end);
    return path.substr(slash + 1, end - slash - 1);
}

// pathlib.PurePath.suffix, lowercased.
std::string suffix_lower(const std::string& path) {
    const std::string name = path_name(path);
    const std::size_t dot = name.rfind('.');
    if (dot == std::string::npos || dot == 0) return "";
    std::string suffix = name.substr(dot);
    for (char& c : suffix) {
        c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    }
    return suffix;
}

bool is_tiff_path(const std::string& path) {
    const std::string suffix = suffix_lower(path);
    return suffix == ".tif" || suffix == ".tiff";
}

// rawpy raises LibRawError subclasses whose message is Python's repr of the
// LibRaw message bytes, e.g. b'Unsupported file format or not RAW file'.
std::string rawpy_message(const std::string& message) {
    return "b'" + message + "'";
}

template <typename Fn>
void translate_raw(Fn&& fn) {
    try {
        fn();
    } catch (const raw::RawError& e) {
        throw CodedError(e.status(), rawpy_message(e.what()));
    }
}

struct CaptureResult {
    std::vector<float> data;
    int height = 0;
    int width = 0;
    int full_width = 0;
    int full_height = 0;
};

CaptureResult from_channel(pictures::SampledChannel&& channel) {
    CaptureResult out;
    out.data = std::move(channel.data);
    out.height = channel.height;
    out.width = channel.width;
    out.full_width = channel.full_width;
    out.full_height = channel.full_height;
    return out;
}

// A packed C-order copy of the visible samples when the decoder stores a row
// stride different from width * samples * 2 (crop margins, padded raws).
// Samples from one visible row to the next.
std::size_t visible_row_values(const raw::VisibleView& vis) {
    if (vis.pointer == nullptr) throw CodedError(SC_ERR_UNSUPPORTED, "unsupported raw data");
    return static_cast<std::size_t>(vis.row_stride_bytes / 2);
}

CaptureResult decode_capture(const std::string& path, const std::string& mode, int index,
                             int max_side) {
    if (is_tiff_path(path)) {
        if (mode != "pixelshift") {
            throw std::invalid_argument(path_name(path) +
                                        ": TIFF input belongs to pixelshift mode.");
        }
        return from_channel(pictures::tiff_channel(path, index, max_side));
    }
    std::unique_ptr<raw::Decoder> decoder;
    raw::RawFields fields;
    translate_raw([&]() {
        decoder = std::make_unique<raw::Decoder>(path);
        fields = decoder->fields();
    });
    const raw::VisibleView& vis = fields.visible;
    std::vector<int> black(fields.black, fields.black + 4);
    if (mode == "pixelshift") {
        // A 2-D mosaic is not a pixel-shift composite.
        if (vis.planes == 0) {
            throw std::invalid_argument("not a pixel-shift composite");
        }
        pictures::PixelShiftInput input;
        input.row_values = visible_row_values(vis);
        input.pixels = vis.pointer;
        input.height = vis.height;
        input.width = vis.width;
        input.planes = vis.planes;
        input.num_colors = fields.num_colors;
        input.black_levels = std::move(black);
        input.white_level = fields.white_level;
        return from_channel(pictures::pixelshift_channel(input, index, max_side));
    }
    // An interleaved composite is not a single-shot mosaic.
    if (vis.planes != 0) {
        throw std::invalid_argument("not a single-shot mosaic");
    }
    if (!fields.pattern.present || fields.pattern.size != 2 ||
        fields.pattern.cells.size() != 4) {
        throw std::invalid_argument("no 2x2 CFA pattern: not a Bayer mosaic");
    }
    pictures::SuperpixelInput input;
    input.row_values = visible_row_values(vis);
    input.mosaic = vis.pointer;
    input.height = vis.height;
    input.width = vis.width;
    input.sizes.top_margin = fields.top_margin;
    input.sizes.left_margin = fields.left_margin;
    input.sizes.crop_left_margin = fields.crop_left_margin;
    input.sizes.crop_top_margin = fields.crop_top_margin;
    input.sizes.crop_width = fields.crop_width;
    input.sizes.crop_height = fields.crop_height;
    for (int y = 0; y < 2; ++y) {
        for (int x = 0; x < 2; ++x) {
            input.pattern[y][x] =
                fields.pattern.cells[static_cast<std::size_t>(y) * 2 + x];
        }
    }
    input.black_levels = std::move(black);
    input.white_level = fields.white_level;
    return from_channel(pictures::superpixel_channel(input, index, max_side));
}

std::string tuple_text(int a, int b) {
    return "(" + std::to_string(a) + ", " + std::to_string(b) + ")";
}

// ------------------------------------------------- quick JPEG reduction
// PIL's draft("RGB", (max_side, max_side)) picks a DCT
// scale in {8, 4, 2, 1} from min(width // max_side, height // max_side) and
// reports a ceil(width / s) by ceil(height / s) picture; thumbnail then
// preserves the aspect ratio and resizes with BILINEAR and reducing_gap 2.0.

struct RGBImage {
    std::vector<std::uint8_t> pixels;
    int width = 0;
    int height = 0;
};

RGBImage box_draft(const RGBImage& image, int scale) {
    if (scale <= 1) return image;
    const int width = image.width;
    const int height = image.height;
    const int dw = (width + scale - 1) / scale;
    const int dh = (height + scale - 1) / scale;
    std::vector<int> cols(static_cast<std::size_t>(dw) * scale);
    for (int dx = 0; dx < dw; ++dx) {
        for (int sx = 0; sx < scale; ++sx) {
            cols[static_cast<std::size_t>(dx) * scale + sx] =
                std::min(dx * scale + sx, width - 1);
        }
    }
    std::vector<int> rows(static_cast<std::size_t>(dh) * scale);
    for (int dy = 0; dy < dh; ++dy) {
        for (int sy = 0; sy < scale; ++sy) {
            rows[static_cast<std::size_t>(dy) * scale + sy] =
                std::min(dy * scale + sy, height - 1);
        }
    }
    RGBImage out;
    out.width = dw;
    out.height = dh;
    out.pixels.assign(static_cast<std::size_t>(dw) * dh * 3, 0);
    std::vector<int> sums(static_cast<std::size_t>(dw) * 3);
    const double divisor = static_cast<double>(scale * scale);
    const std::uint8_t* src = image.pixels.data();
    std::uint8_t* dst = out.pixels.data();
    const int width3 = dw * 3;
    for (int dy = 0; dy < dh; ++dy) {
        std::fill(sums.begin(), sums.end(), 0);
        const int row_base = dy * scale;
        for (int sy = 0; sy < scale; ++sy) {
            const int row_start =
                rows[static_cast<std::size_t>(row_base + sy)] * width;
            for (int dx = 0; dx < dw; ++dx) {
                const int col_base = dx * scale;
                int r = 0, g = 0, b = 0;
                for (int sx = 0; sx < scale; ++sx) {
                    const std::size_t p = static_cast<std::size_t>(
                        row_start + cols[static_cast<std::size_t>(col_base + sx)]) * 3;
                    r += src[p];
                    g += src[p + 1];
                    b += src[p + 2];
                }
                sums[static_cast<std::size_t>(dx) * 3] += r;
                sums[static_cast<std::size_t>(dx) * 3 + 1] += g;
                sums[static_cast<std::size_t>(dx) * 3 + 2] += b;
            }
        }
        const std::size_t dst_base = static_cast<std::size_t>(dy) * width3;
        for (int i = 0; i < width3; ++i) {
            const double mean =
                static_cast<double>(sums[static_cast<std::size_t>(i)]) / divisor;
            const int rounded = static_cast<int>(std::floor(mean + 0.5));
            dst[dst_base + static_cast<std::size_t>(i)] =
                static_cast<std::uint8_t>(std::max(0, std::min(255, rounded)));
        }
    }
    return out;
}

std::optional<std::pair<int, int>> preserve_aspect(int width, int height, int max_side) {
    const int x = max_side;
    const int y = max_side;
    if (x >= width && y >= height) return std::nullopt;
    const double aspect = static_cast<double>(width) / static_cast<double>(height);
    auto round_aspect = [](double number, auto&& key) {
        const int lo = static_cast<int>(std::floor(number));
        const int hi = static_cast<int>(std::ceil(number));
        const int chosen = key(lo) <= key(hi) ? lo : hi;
        return std::max(chosen, 1);
    };
    if (static_cast<double>(x) / static_cast<double>(y) >= aspect) {
        const int nx = round_aspect(static_cast<double>(y) * aspect,
                                    [&](int n) {
                                        return std::abs(aspect -
                                                        static_cast<double>(n) / y);
                                    });
        return std::make_pair(nx, y);
    }
    const int ny = round_aspect(static_cast<double>(x) / aspect,
                                [&](int n) {
                                    return n == 0 ? 0.0
                                                  : std::abs(aspect -
                                                             static_cast<double>(x) / n);
                                });
    return std::make_pair(x, ny);
}

// Pillow Image.reduce: average fx x fy blocks, edge blocks only over the
// pixels they contain, rounding half up.
RGBImage reduce_box(const RGBImage& image, int fx, int fy) {
    if (fx == 1 && fy == 1) return image;
    const int width = image.width;
    const int height = image.height;
    const int rw = (width + fx - 1) / fx;
    const int rh = (height + fy - 1) / fy;
    RGBImage out;
    out.width = rw;
    out.height = rh;
    out.pixels.assign(static_cast<std::size_t>(rw) * rh * 3, 0);
    const std::uint8_t* src = image.pixels.data();
    std::uint8_t* dst = out.pixels.data();
    for (int ry = 0; ry < rh; ++ry) {
        const int y0 = ry * fy;
        const int y1 = std::min(y0 + fy, height);
        for (int rx = 0; rx < rw; ++rx) {
            const int x0 = rx * fx;
            const int x1 = std::min(x0 + fx, width);
            int r = 0, g = 0, b = 0;
            for (int y = y0; y < y1; ++y) {
                std::size_t p = (static_cast<std::size_t>(y) * width + x0) * 3;
                const std::size_t end =
                    (static_cast<std::size_t>(y) * width + x1) * 3;
                while (p < end) {
                    r += src[p];
                    g += src[p + 1];
                    b += src[p + 2];
                    p += 3;
                }
            }
            const double count = static_cast<double>((y1 - y0) * (x1 - x0));
            const std::size_t o = (static_cast<std::size_t>(ry) * rw + rx) * 3;
            dst[o] = static_cast<std::uint8_t>(std::max(
                0, std::min(255, static_cast<int>(std::floor(r / count + 0.5)))));
            dst[o + 1] = static_cast<std::uint8_t>(std::max(
                0, std::min(255, static_cast<int>(std::floor(g / count + 0.5)))));
            dst[o + 2] = static_cast<std::uint8_t>(std::max(
                0, std::min(255, static_cast<int>(std::floor(b / count + 0.5)))));
        }
    }
    return out;
}

struct AxisCoeffs {
    std::vector<int> starts;
    std::vector<int> offsets;
    std::vector<double> weights;
};

// Pillow Resample.c precompute_coeffs with the BILINEAR filter.
AxisCoeffs axis_coeffs(int in_size, int out_size, double lo, double hi) {
    const double scale = (hi - lo) / static_cast<double>(out_size);
    const double filterscale = std::max(scale, 1.0);
    const double support = filterscale;
    const double ss = 1.0 / filterscale;
    AxisCoeffs out;
    out.starts.assign(static_cast<std::size_t>(out_size), 0);
    out.offsets.assign(static_cast<std::size_t>(out_size) + 1, 0);
    out.weights.reserve(static_cast<std::size_t>(out_size) * 2);
    for (int xx = 0; xx < out_size; ++xx) {
        const double center = lo + (static_cast<double>(xx) + 0.5) * scale;
        int xmin = static_cast<int>(center - support + 0.5);
        if (xmin < 0) xmin = 0;
        int xmax = static_cast<int>(center + support + 0.5);
        if (xmax > in_size) xmax = in_size;
        out.starts[static_cast<std::size_t>(xx)] = xmin;
        out.offsets[static_cast<std::size_t>(xx)] =
            static_cast<int>(out.weights.size());
        double total = 0.0;
        if (xmax > xmin) {
            for (int x = xmin; x < xmax; ++x) {
                double w =
                    1.0 - std::abs((static_cast<double>(x) + 0.5 - center) * ss);
                if (w < 0.0) w = 0.0;
                out.weights.push_back(w);
                total += w;
            }
        }
        if (total > 0.0) {
            const std::size_t first = static_cast<std::size_t>(
                out.offsets[static_cast<std::size_t>(xx)]);
            for (std::size_t i = first; i < out.weights.size(); ++i) {
                out.weights[i] /= total;
            }
        }
        out.offsets[static_cast<std::size_t>(xx) + 1] =
            static_cast<int>(out.weights.size());
    }
    return out;
}

std::uint8_t clamp8(double value) {
    const int rounded = static_cast<int>(std::floor(value + 0.5));
    if (rounded <= 0) return 0;
    if (rounded >= 255) return 255;
    return static_cast<std::uint8_t>(rounded);
}

RGBImage bilinear_resize(const RGBImage& image, int out_width, int out_height,
                         double box_x0, double box_y0, double box_x1,
                         double box_y1) {
    const int width = image.width;
    const int height = image.height;
    const AxisCoeffs xc = axis_coeffs(width, out_width, box_x0, box_x1);
    const AxisCoeffs yc = axis_coeffs(height, out_height, box_y0, box_y1);
    std::vector<double> tmp(static_cast<std::size_t>(height) * out_width * 3, 0.0);
    const std::uint8_t* src = image.pixels.data();
    double* mid = tmp.data();
    for (int y = 0; y < height; ++y) {
        const std::size_t row_base = static_cast<std::size_t>(y) * width * 3;
        const std::size_t mid_base = static_cast<std::size_t>(y) * out_width * 3;
        for (int ox = 0; ox < out_width; ++ox) {
            const std::size_t s = static_cast<std::size_t>(ox);
            std::size_t p =
                row_base + static_cast<std::size_t>(xc.starts[s]) * 3;
            double r = 0.0, g = 0.0, b = 0.0;
            for (int k = xc.offsets[s]; k < xc.offsets[s + 1]; ++k) {
                const double w = xc.weights[static_cast<std::size_t>(k)];
                r += static_cast<double>(src[p]) * w;
                g += static_cast<double>(src[p + 1]) * w;
                b += static_cast<double>(src[p + 2]) * w;
                p += 3;
            }
            const std::size_t o = mid_base + s * 3;
            mid[o] = r;
            mid[o + 1] = g;
            mid[o + 2] = b;
        }
    }
    RGBImage out;
    out.width = out_width;
    out.height = out_height;
    out.pixels.assign(static_cast<std::size_t>(out_width) * out_height * 3, 0);
    std::uint8_t* dst = out.pixels.data();
    const std::size_t row_stride = static_cast<std::size_t>(out_width) * 3;
    for (int oy = 0; oy < out_height; ++oy) {
        const std::size_t s = static_cast<std::size_t>(oy);
        const std::size_t dst_base = s * row_stride;
        const std::size_t first_row =
            static_cast<std::size_t>(yc.starts[s]) * row_stride;
        for (int ox = 0; ox < out_width; ++ox) {
            std::size_t p = first_row + static_cast<std::size_t>(ox) * 3;
            double r = 0.0, g = 0.0, b = 0.0;
            for (int k = yc.offsets[s]; k < yc.offsets[s + 1]; ++k) {
                const double w = yc.weights[static_cast<std::size_t>(k)];
                r += mid[p] * w;
                g += mid[p + 1] * w;
                b += mid[p + 2] * w;
                p += row_stride;
            }
            const std::size_t o = dst_base + static_cast<std::size_t>(ox) * 3;
            dst[o] = clamp8(r);
            dst[o + 1] = clamp8(g);
            dst[o + 2] = clamp8(b);
        }
    }
    return out;
}

RGBImage thumbnail(const RGBImage& draft, int max_side) {
    const auto final = preserve_aspect(draft.width, draft.height, max_side);
    if (!final) return draft;
    const int fw = final->first;
    const int fh = final->second;
    if (draft.width == fw && draft.height == fh) return draft;
    RGBImage source = draft;
    double box_width = static_cast<double>(draft.width);
    double box_height = static_cast<double>(draft.height);
    const int raw_fx =
        static_cast<int>(box_width / static_cast<double>(fw) / 2.0);
    const int raw_fy =
        static_cast<int>(box_height / static_cast<double>(fh) / 2.0);
    const int fx = raw_fx == 0 ? 1 : raw_fx;
    const int fy = raw_fy == 0 ? 1 : raw_fy;
    if (fx > 1 || fy > 1) {
        source = reduce_box(draft, fx, fy);
        box_width = static_cast<double>(draft.width) / static_cast<double>(fx);
        box_height = static_cast<double>(draft.height) / static_cast<double>(fy);
    }
    return bilinear_resize(source, fw, fh, 0.0, 0.0, box_width, box_height);
}

RGBImage quick_resize_image(const RGBImage& image, int max_side) {
    if (max_side <= 0) return image;
    const int scale = std::min(image.width / max_side, image.height / max_side);
    int draft_scale = 1;
    for (int candidate : {8, 4, 2, 1}) {
        if (scale >= candidate) {
            draft_scale = candidate;
            break;
        }
    }
    RGBImage current = box_draft(image, draft_scale);
    if (std::max(current.width, current.height) > max_side) {
        current = thumbnail(current, max_side);
    }
    return current;
}

}  // namespace

extern "C" {

int sc_picture_true(const char* const paths[3], const char* mode, int max_side,
                    int threads, uint8_t** out_pixels, int* out_h, int* out_w,
                    int* out_full_w, int* out_full_h) {
    if (out_pixels != nullptr) *out_pixels = nullptr;
    if (out_h != nullptr) *out_h = 0;
    if (out_w != nullptr) *out_w = 0;
    if (out_full_w != nullptr) *out_full_w = 0;
    if (out_full_h != nullptr) *out_full_h = 0;
    return guard(SC_ERR_IO, [&]() {
        if (out_pixels == nullptr || out_h == nullptr || out_w == nullptr ||
            out_full_w == nullptr || out_full_h == nullptr) {
            throw std::invalid_argument("null output pointer");
        }
        if (paths == nullptr || paths[0] == nullptr || paths[1] == nullptr ||
            paths[2] == nullptr) {
            throw std::invalid_argument("true needs three capture files (R, G, B)");
        }
        const std::string scan_mode = mode != nullptr ? mode : "";
        if (scan_mode != "pixelshift" && scan_mode != "superpixel") {
            throw std::invalid_argument("unknown scan mode: " + scan_mode);
        }
        const std::string files[3] = {paths[0], paths[1], paths[2]};
        std::vector<CaptureResult> results(3);
        std::vector<std::exception_ptr> errors(3);
        const int workers = threads > 1 ? std::min(3, threads) : 1;
        if (workers <= 1) {
            for (int index = 0; index < 3; ++index) {
                try {
                    results[static_cast<std::size_t>(index)] =
                        decode_capture(files[index], scan_mode, index, max_side);
                } catch (...) {
                    errors[static_cast<std::size_t>(index)] = std::current_exception();
                }
            }
        } else {
            std::atomic<int> next{0};
            std::vector<std::thread> pool;
            pool.reserve(static_cast<std::size_t>(workers));
            for (int w = 0; w < workers; ++w) {
                pool.emplace_back([&]() {
                    for (;;) {
                        const int index = next.fetch_add(1, std::memory_order_relaxed);
                        if (index >= 3) break;
                        try {
                            results[static_cast<std::size_t>(index)] =
                                decode_capture(files[index], scan_mode, index, max_side);
                        } catch (...) {
                            errors[static_cast<std::size_t>(index)] =
                                std::current_exception();
                        }
                    }
                });
            }
            for (std::thread& thread : pool) thread.join();
        }
        int shape_h = 0;
        int shape_w = 0;
        int full_w = 0;
        int full_h = 0;
        std::vector<float> channels[3];
        for (int index = 0; index < 3; ++index) {
            const std::size_t slot = static_cast<std::size_t>(index);
            if (errors[slot]) std::rethrow_exception(errors[slot]);
            const CaptureResult& capture = results[slot];
            if (index == 0) {
                shape_h = capture.height;
                shape_w = capture.width;
            } else if (capture.height != shape_h || capture.width != shape_w) {
                throw std::invalid_argument("captures differ in size: " +
                                            tuple_text(shape_h, shape_w) + " vs " +
                                            tuple_text(capture.height, capture.width));
            }
            channels[index] = capture.data;
            full_w = capture.full_width;
            full_h = capture.full_height;
        }
        const std::vector<std::uint8_t> shown = pictures::true_picture(
            channels[0], channels[1], channels[2], shape_h, shape_w);
        if (!shown.empty()) {
            std::unique_ptr<std::uint8_t, decltype(&std::free)> buffer(
                alloc_array<std::uint8_t>(shown.size()), &std::free);
            std::memcpy(buffer.get(), shown.data(), shown.size());
            *out_pixels = buffer.release();
        }
        *out_h = shape_h;
        *out_w = shape_w;
        *out_full_w = full_w;
        *out_full_h = full_h;
    });
}

int sc_picture_srgb_to_linear(const float* values, size_t count, float** out) {
    if (out != nullptr) *out = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out == nullptr) throw std::invalid_argument("null output pointer");
        if (count > 0 && values == nullptr) {
            throw std::invalid_argument("null pixel buffer");
        }
        const std::vector<float> linear = pictures::srgb_to_linear(values, count);
        if (linear.empty()) return;
        std::unique_ptr<float, decltype(&std::free)> buffer(
            alloc_array<float>(linear.size()), &std::free);
        std::memcpy(buffer.get(), linear.data(), linear.size() * sizeof(float));
        *out = buffer.release();
    });
}

int sc_picture_display(const float* rgb, int height, int width,
                       uint8_t** out_pixels) {
    if (out_pixels != nullptr) *out_pixels = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_pixels == nullptr) throw std::invalid_argument("null output pointer");
        if (height < 0 || width < 0) {
            throw std::invalid_argument("preview needs an H x W x 3 array");
        }
        if (height > 0 && width > 0 && rgb == nullptr) {
            throw std::invalid_argument("null pixel buffer");
        }
        const std::vector<std::uint8_t> shown = pictures::display(rgb, height, width);
        const std::vector<std::uint8_t> mirrored =
            pictures::mirror_horizontal(shown, height, width);
        if (mirrored.empty()) return;
        std::unique_ptr<std::uint8_t, decltype(&std::free)> buffer(
            alloc_array<std::uint8_t>(mirrored.size()), &std::free);
        std::memcpy(buffer.get(), mirrored.data(), mirrored.size());
        *out_pixels = buffer.release();
    });
}

int sc_picture_quick_resize(const uint8_t* rgb, int height, int width,
                            int max_side, uint8_t** out_rgb, int* out_h,
                            int* out_w) {
    if (out_rgb != nullptr) *out_rgb = nullptr;
    if (out_h != nullptr) *out_h = 0;
    if (out_w != nullptr) *out_w = 0;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_rgb == nullptr || out_h == nullptr || out_w == nullptr) {
            throw std::invalid_argument("null output pointer");
        }
        if (height < 0 || width < 0) {
            throw std::invalid_argument("image dimensions must be non-negative");
        }
        if (height > 0 && width > 0 && rgb == nullptr) {
            throw std::invalid_argument("null pixel buffer");
        }
        RGBImage image;
        image.width = width;
        image.height = height;
        if (width > 0 && height > 0) {
            const std::size_t count = static_cast<std::size_t>(width) * height * 3;
            image.pixels.assign(rgb, rgb + count);
        }
        const RGBImage resized = quick_resize_image(image, max_side);
        if (!resized.pixels.empty()) {
            std::unique_ptr<std::uint8_t, decltype(&std::free)> buffer(
                alloc_array<std::uint8_t>(resized.pixels.size()), &std::free);
            std::memcpy(buffer.get(), resized.pixels.data(), resized.pixels.size());
            *out_rgb = buffer.release();
        }
        *out_h = resized.height;
        *out_w = resized.width;
    });
}

int sc_picture_quick_channel(const uint8_t* rgb, size_t pixels, int channel,
                             float* dst, int dst_stride) {
    return guard(SC_ERR_INVALID, [&]() {
        if (channel < 0 || channel > 2 || dst_stride <= 0) {
            throw std::invalid_argument("invalid channel or stride");
        }
        if (pixels == 0) return;
        if (rgb == nullptr || dst == nullptr) {
            throw std::invalid_argument("null pixel buffer");
        }
        std::vector<float> values(pixels);
        for (std::size_t i = 0; i < pixels; ++i) {
            values[i] =
                static_cast<float>(rgb[i * 3 + static_cast<std::size_t>(channel)]) / 255.0f;
        }
        const std::vector<float> linear = pictures::srgb_to_linear(values.data(), pixels);
        for (std::size_t i = 0; i < pixels; ++i) {
            dst[i * static_cast<std::size_t>(dst_stride)] = linear[i];
        }
    });
}

int sc_picture_pack_rgb(const uint8_t* src, int height, int width, int src_stride,
                        int src_bpp, int channel_offset, int gray,
                        uint8_t** out_rgb) {
    if (out_rgb != nullptr) *out_rgb = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_rgb == nullptr) throw std::invalid_argument("null output pointer");
        if (height < 0 || width < 0) {
            throw std::invalid_argument("image dimensions must be non-negative");
        }
        if (height == 0 || width == 0) return;
        if (src == nullptr) throw std::invalid_argument("null pixel buffer");
        const int needed = gray ? 1 : 3;
        if (src_bpp <= 0 || src_stride < width * src_bpp || channel_offset < 0 ||
            channel_offset + needed > src_bpp) {
            throw std::invalid_argument("invalid source layout");
        }
        const std::size_t count = static_cast<std::size_t>(height) * width * 3;
        std::unique_ptr<std::uint8_t, decltype(&std::free)> buffer(
            alloc_array<std::uint8_t>(count), &std::free);
        std::uint8_t* dst = buffer.get();
        for (int y = 0; y < height; ++y) {
            const std::uint8_t* row =
                src + static_cast<std::size_t>(y) * src_stride;
            std::size_t o = static_cast<std::size_t>(y) * width * 3;
            if (gray) {
                for (int x = 0; x < width; ++x) {
                    const std::uint8_t value = row[static_cast<std::size_t>(x) * src_bpp +
                                                   channel_offset];
                    dst[o] = value;
                    dst[o + 1] = value;
                    dst[o + 2] = value;
                    o += 3;
                }
            } else {
                for (int x = 0; x < width; ++x) {
                    const std::uint8_t* p = row +
                        static_cast<std::size_t>(x) * src_bpp + channel_offset;
                    dst[o] = p[0];
                    dst[o + 1] = p[1];
                    dst[o + 2] = p[2];
                    o += 3;
                }
            }
        }
        *out_rgb = buffer.release();
    });
}

}  // extern "C"
