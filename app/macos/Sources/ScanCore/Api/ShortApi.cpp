#include "Common.hpp"

#include <climits>
#include <cstring>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "scancore/raw.hpp"
#include "scancore/short.hpp"

namespace {

using namespace scancore;
using namespace scancore::api_detail;

JsonValue models_to_json(const std::vector<FlatModel>& models) {
    JsonValue arr;
    arr.kind = JsonValue::Kind::Array;
    for (const FlatModel& model : models) {
        JsonValue item;
        item.kind = JsonValue::Kind::Object;
        JsonValue coeffs;
        coeffs.kind = JsonValue::Kind::Array;
        for (double c : model.coeffs) coeffs.array.push_back(jv_double(c));
        item.object["coeffs"] = std::move(coeffs);
        item.object["degree"] = jv_int(model.degree);
        arr.array.push_back(std::move(item));
    }
    return arr;
}

RawGeometry to_geometry(const sc_short_geometry& g) {
    RawGeometry out;
    out.top_margin = g.top_margin;
    out.left_margin = g.left_margin;
    out.crop_left_margin = g.crop_left_margin;
    out.crop_top_margin = g.crop_top_margin;
    out.crop_width = g.crop_width;
    out.crop_height = g.crop_height;
    return out;
}

MergeSpec build_quad_spec(const uint16_t* const* images, const sc_short_geometry* geometries,
                          const sc_short_levels* levels) {
    MergeSpec spec;
    int h = 0, w = 0;
    std::ptrdiff_t strides[3] = {0, 0, 0};
    for (int i = 0; i < 3; ++i) {
        if (geometries[i].planes == 0) {
            spec.error = "not a stacked raw";
            return spec;
        }
        if (geometries[i].planes == 3) {
            spec.error = "three-plane stack";
            return spec;
        }
        if (!(geometries[i].planes == 4 && geometries[i].colours == 4)) {
            spec.error = "not a quad stack";
            return spec;
        }
        const std::ptrdiff_t min_stride =
            static_cast<std::ptrdiff_t>(geometries[i].width) * 8;  // 4 samples x 2 bytes
        std::ptrdiff_t stride = geometries[i].row_stride_bytes;
        if (stride == 0) stride = min_stride;
        if (stride < 0 || stride < min_stride) {
            spec.error = "unsupported raw layout";
            return spec;
        }
        strides[i] = stride;
        if (i == 0) {
            h = geometries[0].height;
            w = geometries[0].width;
        } else if (geometries[i].height != h || geometries[i].width != w) {
            spec.error = "captures differ in size";
            return spec;
        }
    }
    if (h <= 0 || w <= 0) {
        spec.error = "empty frame";
        return spec;
    }
    for (int i = 0; i < 3; ++i) {
        if (images[i] == nullptr) {
            spec.error = "unsupported raw layout";
            return spec;
        }
    }
    spec.height = h;
    spec.width = w;
    spec.step = 4;
    spec.r = images[0];
    spec.g1 = images[1] + 1;
    spec.g2 = images[1] + 3;
    spec.b = images[2] + 2;
    spec.r_stride = strides[0];
    spec.g_stride = strides[1];
    spec.b_stride = strides[2];
    spec.bl[0] = levels[0].bl[0];
    spec.bl[1] = levels[1].bl[1];
    spec.bl[2] = levels[1].bl[2];
    spec.bl[3] = levels[2].bl[3];
    spec.den[0] = levels[0].den[0];
    spec.den[1] = levels[1].den[1];
    spec.den[2] = levels[2].den[2];
    return spec;
}

MergeSpec build_bayer_spec(const uint16_t* const* images, const sc_short_geometry* geometries,
                           const sc_short_levels* levels) {
    MergeSpec spec;
    struct Site {
        int index = 0;
        int y = 0;
        int x = 0;
    };
    int size_h = 0, size_w = 0;
    for (int i = 0; i < 3; ++i) {
        const sc_short_geometry& g = geometries[i];
        if (g.planes != 0) {
            spec.error = "not a single-shot mosaic";
            return spec;
        }
        if (!g.has_pattern) {
            spec.error = "not a 2x2 Bayer pattern";
            return spec;
        }
        RawCapture raw;
        raw.image = images[i];
        raw.height = g.height;
        raw.width = g.width;
        raw.planes = 0;
        raw.colours = g.colours;
        raw.row_stride_bytes = g.row_stride_bytes;
        raw.has_pattern = true;
        for (int y = 0; y < 2; ++y) {
            for (int x = 0; x < 2; ++x) {
                raw.pattern[y][x] = g.pattern[y * 2 + x];
            }
        }
        raw.geometry = to_geometry(g);
        bool have_r = false, have_b = false;
        int ry = 0, rx = 0, by = 0, bx = 0;
        std::vector<Site> ones;
        std::vector<Site> threes;
        for (int y = 0; y < 2; ++y) {
            for (int x = 0; x < 2; ++x) {
                const int colour = raw.pattern[y][x];
                if (colour == 0 && !have_r) {
                    have_r = true;
                    ry = y;
                    rx = x;
                } else if (colour == 2 && !have_b) {
                    have_b = true;
                    by = y;
                    bx = x;
                } else if (colour == 1) {
                    ones.push_back({1, y, x});
                } else if (colour == 3) {
                    threes.push_back({3, y, x});
                }
            }
        }
        if (!have_r || !have_b || ones.size() + threes.size() != 2) {
            spec.error = "unexpected CFA pattern";
            return spec;
        }
        std::vector<Site> greens = ones;
        greens.insert(greens.end(), threes.begin(), threes.end());
        const MosaicView view = crop_view(raw);
        if (!view.error.empty()) {
            spec.error = view.error;
            return spec;
        }
        if (view.height < 2 || view.width < 2) {
            spec.error = "empty frame";
            return spec;
        }
        if (i == 0) {
            size_h = view.height / 2;
            size_w = view.width / 2;
        } else if (view.height / 2 != size_h || view.width / 2 != size_w) {
            spec.error = "captures differ in size";
            return spec;
        }
        if (view.base == nullptr) {
            spec.error = "unsupported raw layout";
            return spec;
        }
        const int yoff = view.y0 & 1;
        const int xoff = view.x0 & 1;
        auto site_offset = [&](int cy, int cx) -> std::ptrdiff_t {
            return static_cast<std::ptrdiff_t>((cy - yoff) & 1) * view.row_stride_bytes +
                   static_cast<std::ptrdiff_t>((cx - xoff) & 1) * 2;
        };
        auto at = [&](std::ptrdiff_t offset) -> const std::uint16_t* {
            return reinterpret_cast<const std::uint16_t*>(
                reinterpret_cast<const char*>(view.base) + offset);
        };
        if (i == 0) {
            spec.r = at(site_offset(ry, rx));
            spec.r_stride = static_cast<std::ptrdiff_t>(2) * view.row_stride_bytes;
        } else if (i == 1) {
            spec.g1 = at(site_offset(greens[0].y, greens[0].x));
            spec.g2 = at(site_offset(greens[1].y, greens[1].x));
            spec.g_stride = static_cast<std::ptrdiff_t>(2) * view.row_stride_bytes;
        } else {
            spec.b = at(site_offset(by, bx));
            spec.b_stride = static_cast<std::ptrdiff_t>(2) * view.row_stride_bytes;
        }
    }
    spec.height = size_h;
    spec.width = size_w;
    spec.step = 2;
    spec.bl[0] = levels[0].bl[0];
    spec.bl[1] = levels[1].bl[1];
    spec.bl[2] = levels[1].bl[2];
    spec.bl[3] = levels[2].bl[3];
    spec.den[0] = levels[0].den[0];
    spec.den[1] = levels[1].den[1];
    spec.den[2] = levels[2].den[2];
    return spec;
}

// The body shared by sc_merge_short and sc_merge_short_files once the three
// captures are decoded.
void merge_short_core(const JsonValue& request, const uint16_t* const* images,
                      const sc_short_geometry* geometries, const sc_short_levels* levels,
                      const float* flat_gains, const float* anchor_gains,
                      const sc_orientation* orientation, uint16_t** out_half,
                      int* out_height, int* out_width) {
    const std::string mode =
        need_string(need_member(request, "mode", "request_json"), "mode");
    bool rotate_180 = false;
    if (const JsonValue* r = request.find("rotate_180")) {
        rotate_180 = need_bool(*r, "rotate_180");
    }
    MergeSpec spec;
    if (mode == "pixelshift") {
        spec = build_quad_spec(images, geometries, levels);
    } else if (mode == "superpixel") {
        spec = build_bayer_spec(images, geometries, levels);
    } else {
        throw CodedError(SC_ERR_UNSUPPORTED, "unsupported mode");
    }
    if (!spec.error.empty()) {
        throw CodedError(SC_ERR_UNSUPPORTED, spec.error);
    }
    MergeOptions options;
    options.flat = flat_gains;
    options.anchor_gain = anchor_gains;
    options.rotate_180 = rotate_180;
    if (orientation != nullptr) {
        options.orientation.mirror = orientation->mirror != 0;
        options.orientation.turns = orientation->turns;
    } else {
        options.orientation.mirror = true;
        options.orientation.turns = 0;
    }
    int oh = 0, ow = 0;
    short_output_size(spec, options, oh, ow);
    if (oh <= 0 || ow <= 0) throw std::invalid_argument("empty output frame");
    const std::size_t count =
        static_cast<std::size_t>(oh) * static_cast<std::size_t>(ow) * 3;
    std::unique_ptr<uint16_t, decltype(&std::free)> buffer(alloc_array<uint16_t>(count),
                                                          &std::free);
    const int status = merge_short_half(spec, options, buffer.get());
    if (status == 2) throw CodedError(SC_ERR_UNSUPPORTED, "unsupported sample step");
    if (status == 1) throw CodedError(SC_ERR_RANGE, "half-float overflow");
    *out_half = buffer.release();
    *out_height = oh;
    *out_width = ow;
}

void raw_to_short(const raw::RawFields& f, const std::string& mode,
                  sc_short_geometry& geom, sc_short_levels& lv) {
    geom = sc_short_geometry{};
    lv = sc_short_levels{};
    geom.height = f.visible.height;
    geom.width = f.visible.width;
    geom.planes = f.visible.planes;
    geom.colours = f.num_colors;
    geom.top_margin = f.top_margin;
    geom.left_margin = f.left_margin;
    geom.crop_left_margin = f.crop_left_margin;
    geom.crop_top_margin = f.crop_top_margin;
    geom.crop_width = f.crop_width;
    geom.crop_height = f.crop_height;
    if (f.visible.row_stride_bytes > INT_MAX) {
        throw CodedError(SC_ERR_UNSUPPORTED, "unsupported raw layout");
    }
    geom.row_stride_bytes = static_cast<int>(f.visible.row_stride_bytes);
    if (f.pattern.present) {
        if (f.pattern.size != 2 || f.pattern.cells.size() != 4) {
            throw std::invalid_argument("pattern must be a 2x2 array");
        }
        geom.has_pattern = 1;
        for (int i = 0; i < 4; ++i) {
            geom.pattern[i] = f.pattern.cells[static_cast<std::size_t>(i)];
        }
    } else {
        geom.has_pattern = 0;
        const int fallback[4] = {0, 1, 1, 2};
        for (int i = 0; i < 4; ++i) geom.pattern[i] = fallback[i];
    }
    Levels levels;
    if (mode == "pixelshift") {
        levels = merge_levels(f.black, f.white_level, 0, 1, 3, 2);
    } else {
        if (!f.pattern.present || f.pattern.size != 2 || f.pattern.cells.size() != 4) {
            throw std::invalid_argument("not a 2x2 Bayer pattern");
        }
        bool have_r = false, have_b = false;
        int ones = 0, threes = 0;
        for (int i = 0; i < 4; ++i) {
            const int colour = f.pattern.cells[static_cast<std::size_t>(i)];
            if (colour == 0) have_r = true;
            else if (colour == 2) have_b = true;
            else if (colour == 1) ++ones;
            else if (colour == 3) ++threes;
        }
        if (!have_r || !have_b || ones + threes != 2) {
            throw CodedError(SC_ERR_UNSUPPORTED, "unexpected CFA pattern");
        }
        // channel_coords orders the green sites colour 1 before colour 3.
        const int g1i = ones > 0 ? 1 : 3;
        const int g2i = ones >= 2 ? 1 : 3;
        levels = merge_levels(f.black, f.white_level, 0, g1i, g2i, 2);
    }
    for (int i = 0; i < 4; ++i) lv.bl[i] = levels.bl[i];
    for (int i = 0; i < 3; ++i) lv.den[i] = levels.den[i];
}

}  // namespace

extern "C" {

int sc_flat_models(const float* const planes[3], int height, int width, int degree,
                   int subsample, int robust_iters, double clip_sigma, char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_json == nullptr) throw std::invalid_argument("out_json is null");
        if (planes == nullptr || planes[0] == nullptr || planes[1] == nullptr ||
            planes[2] == nullptr) {
            throw std::invalid_argument("null flat plane");
        }
        if (height <= 0 || width <= 0)
            throw std::invalid_argument("flat dimensions must be positive");
        const float* const channels[3] = {planes[0], planes[1], planes[2]};
        const std::vector<FlatModel> models =
            build_flat_models(channels, height, width, degree, subsample, robust_iters,
                              clip_sigma);
        set_out_string(out_json, dump_json(models_to_json(models)));
    });
}

int sc_flat_gain(const double* coeffs, int degree, int height, int width, double max_gain,
                 int chunk_rows, float** out_gain) {
    if (out_gain != nullptr) *out_gain = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_gain == nullptr) throw std::invalid_argument("out_gain is null");
        if (coeffs == nullptr) throw std::invalid_argument("coeffs is null");
        if (height <= 0 || width <= 0)
            throw std::invalid_argument("gain dimensions must be positive");
        if (degree < 0) throw std::invalid_argument("degree must be non-negative");
        const double gain = max_gain <= 0.0 ? 3.0 : max_gain;
        const int rows = chunk_rows <= 0 ? 256 : chunk_rows;
        std::unique_ptr<float, decltype(&std::free)> buffer(
            alloc_array<float>(static_cast<std::size_t>(height) * width), &std::free);
        eval_flat_gain(coeffs, degree, height, width, buffer.get(), gain, rows);
        *out_gain = buffer.release();
    });
}

int sc_merge_short(const char* request_json, const uint16_t* const* images,
                   const sc_short_geometry* geometries, const sc_short_levels* levels,
                   const float* flat_gains, const float* anchor_gains,
                   const sc_orientation* orientation, uint16_t** out_half,
                   int* out_height, int* out_width) {
    if (out_half != nullptr) *out_half = nullptr;
    if (out_height != nullptr) *out_height = 0;
    if (out_width != nullptr) *out_width = 0;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_half == nullptr || out_height == nullptr || out_width == nullptr)
            throw std::invalid_argument("null output pointer");
        if (request_json == nullptr || images == nullptr || geometries == nullptr ||
            levels == nullptr) {
            throw std::invalid_argument("null merge argument");
        }
        const JsonValue request = parse_json_string(request_json, "request_json");
        merge_short_core(request, images, geometries, levels, flat_gains, anchor_gains,
                         orientation, out_half, out_height, out_width);
    });
}

int sc_merge_short_files(const char* request_json, const char* const* paths,
                         const float* flat_gains, const float* anchor_gains,
                         const char* orientation_json, int threads, uint16_t** out_half,
                         int* out_height, int* out_width) {
    if (out_half != nullptr) *out_half = nullptr;
    if (out_height != nullptr) *out_height = 0;
    if (out_width != nullptr) *out_width = 0;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_half == nullptr || out_height == nullptr || out_width == nullptr)
            throw std::invalid_argument("null output pointer");
        if (request_json == nullptr || paths == nullptr)
            throw std::invalid_argument("null merge argument");
        for (int i = 0; i < 3; ++i) {
            if (paths[i] == nullptr) throw std::invalid_argument("null merge path");
        }
        const JsonValue request = parse_json_string(request_json, "request_json");
        const std::string mode =
            need_string(need_member(request, "mode", "request_json"), "mode");
        if (mode != "pixelshift" && mode != "superpixel") {
            throw CodedError(SC_ERR_UNSUPPORTED, "unsupported mode");
        }
        sc_orientation orient_value{1, 0};
        const sc_orientation* orient_ptr = nullptr;
        if (orientation_json != nullptr) {
            const JsonValue orient = parse_json_string(orientation_json, "orientation_json");
            if (orient.kind != JsonValue::Kind::Object) {
                throw std::invalid_argument("orientation_json: expected an object");
            }
            if (const JsonValue* m = orient.find("mirror")) {
                orient_value.mirror = need_bool(*m, "mirror") ? 1 : 0;
            }
            if (const JsonValue* t = orient.find("turns")) {
                orient_value.turns = static_cast<int>(need_int(*t, "turns"));
            }
            orient_ptr = &orient_value;
        }
        std::vector<std::unique_ptr<raw::Decoder>> decoders;
        try {
            decoders = raw::decode_concurrent(
                {std::string(paths[0]), std::string(paths[1]), std::string(paths[2])},
                threads);
        } catch (const raw::RawError& e) {
            throw CodedError(e.status(), e.what());
        }
        sc_short_geometry geometries[3];
        sc_short_levels levels[3];
        const uint16_t* images[3] = {nullptr, nullptr, nullptr};
        for (int i = 0; i < 3; ++i) {
            raw::RawFields fields;
            try {
                fields = decoders[static_cast<std::size_t>(i)]->fields();
            } catch (const raw::RawError& e) {
                throw CodedError(e.status(), e.what());
            }
            raw_to_short(fields, mode, geometries[i], levels[i]);
            images[i] = fields.visible.pointer;
        }
        merge_short_core(request, images, geometries, levels, flat_gains, anchor_gains,
                         orient_ptr, out_half, out_height, out_width);
    });
}

}  // extern "C"
