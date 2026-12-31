#include "Common.hpp"

#include <dlfcn.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

#include "scancore_convert.h"
#include "scancore/anchor.hpp"
#include "scancore/frame_cache.hpp"
#include "scancore/long.hpp"
#include "scancore/raw.hpp"
#include "scancore/short.hpp"
#include "../Roll/Util.hpp"

namespace {

using namespace scancore;
using namespace scancore::api_detail;

bool native_raw_message(const std::string& message) {
    return message == raw::kUnsupportedCompressionMessage ||
           message == raw::kUnreadableMessage;
}

std::string read_failure_message(const std::string& path, const raw::RawError& error) {
    // raw_to_exr_personal.py:316-323 make_reader wrapper over the rawpy
    // exception text. rawpy reports a LibRaw failure as the bytes repr of
    // the C++ message; the SC_ERR_IO failures carry LibRaw's message. The
    // native support probe's wording is shown as is.
    std::string detail = error.what();
    if (error.status() == SC_ERR_IO && !native_raw_message(detail)) {
        detail = "b'" + detail + "'";
    }
    const std::string name = rollutil::base_name(path);
    return "Failed to read " + name + ": " + detail +
           "\n(Common causes: a macOS '._' sidecar from an SD card, an "
           "iCloud-offloaded placeholder, or a truncated copy.)";
}

bool is_tiff_path(const std::string& path) {
    const std::string suffix = rollutil::lower_ascii(rollutil::suffix_of_path(path));
    return suffix == ".tif" || suffix == ".tiff";
}

std::string tiff_refusal(const std::string& path) {
    return rollutil::base_name(path) +
           ": TIFF captures are not supported by the native converter; use raw captures.";
}

void poll_cancel(sc_convert_cancel_fn cancel, void* context) {
    if (cancel != nullptr && cancel(context) != 0) {
        throw CodedError(SC_ERR_CALIB_CANCELLED, "cancelled");
    }
}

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

std::vector<FlatModel> parse_flat_models(const std::string& text) {
    const JsonValue root = parse_json_string(text, "flat_models_json");
    if (!root.is_array()) throw std::invalid_argument("flat_models_json must be an array");
    std::vector<FlatModel> models;
    for (const JsonValue& item : root.array) {
        if (!item.is_object()) {
            throw std::invalid_argument("flat_models_json: model must be an object");
        }
        FlatModel model;
        const JsonValue& coeffs = need_member(item, "coeffs", "flat_models_json");
        if (!coeffs.is_array()) {
            throw std::invalid_argument("flat_models_json: coeffs must be an array");
        }
        model.coeffs.reserve(coeffs.array.size());
        for (const JsonValue& value : coeffs.array) {
            model.coeffs.push_back(need_number(value, "coeffs"));
        }
        const JsonValue& degree = need_member(item, "degree", "flat_models_json");
        model.degree = static_cast<int>(need_int(degree, "degree"));
        models.push_back(std::move(model));
    }
    if (models.size() != 3) {
        throw std::invalid_argument("flat_models_json must hold three models");
    }
    return models;
}

std::string format_4g(double value) {
    if (std::isnan(value)) return "nan";
    if (std::isinf(value)) return value > 0 ? "inf" : "-inf";
    char buf[64];
    std::snprintf(buf, sizeof buf, "%.4g", value);
    return buf;
}

}  // namespace

extern "C" {

const char* sc_convert_library_path(void) {
    static const std::string path = [] {
        Dl_info info{};
        if (dladdr(reinterpret_cast<void*>(&sc_version), &info) != 0 &&
            info.dli_fname != nullptr) {
            return std::string(info.dli_fname);
        }
        return std::string();
    }();
    return path.c_str();
}

int sc_convert_raw_support(const char* path, int* out_status) {
    if (out_status != nullptr) *out_status = static_cast<int>(raw::Support::Unreadable);
    return guard(SC_ERR_INVALID, [&]() {
        if (path == nullptr) throw std::invalid_argument("path is null");
        if (out_status == nullptr) throw std::invalid_argument("out_status is null");
        const raw::Support support = raw::probe_support(std::string(path));
        *out_status = static_cast<int>(support);
    });
}

int sc_convert_flat_models(const char* const* flat_paths, int count, const char* mode,
                           sc_convert_cancel_fn cancel, void* cancel_context,
                           char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_json == nullptr) throw std::invalid_argument("out_json is null");
        if (mode == nullptr) throw std::invalid_argument("mode is null");
        if (count != 3) {
            throw CodedError(SC_ERR_INVALID,
                             "Need exactly 3 flat frames (R, G, B); got " +
                                 std::to_string(count) + ".");
        }
        if (flat_paths == nullptr) throw std::invalid_argument("flat_paths is null");
        for (int i = 0; i < 3; ++i) {
            if (flat_paths[i] == nullptr) throw std::invalid_argument("null flat path");
        }
        // raw_to_exr_personal.py:402-420 build_flat_models.
        std::string paths[3];
        const char channels[3] = {'R', 'G', 'B'};
        for (int i = 0; i < 3; ++i) {
            paths[i] = rollutil::expanded_path(std::string(flat_paths[i]));
            if (!rollutil::is_file_path(paths[i])) {
                throw CodedError(SC_ERR_INVALID, std::string(1, channels[i]) +
                                                     " flat frame is not a file: " + paths[i]);
            }
            if (is_tiff_path(paths[i])) throw CodedError(SC_ERR_INVALID, tiff_refusal(paths[i]));
        }
        std::vector<FlatModel> models;
        models.reserve(3);
        for (int idx = 0; idx < 3; ++idx) {
            poll_cancel(cancel, cancel_context);
            float* rgb = nullptr;
            int height = 0, width = 0;
            try {
                raw::read_rgb01(paths[idx], mode, 0, &rgb, &height, &width);
            } catch (const raw::RawError& e) {
                throw CodedError(SC_ERR_INVALID, read_failure_message(paths[idx], e));
            }
            if (rgb == nullptr || height <= 0 || width <= 0) {
                std::free(rgb);
                throw CodedError(SC_ERR_INTERNAL, "flat capture produced an empty image");
            }
            if (cancel != nullptr && cancel(cancel_context) != 0) {
                std::free(rgb);
                throw CodedError(SC_ERR_CALIB_CANCELLED, "cancelled");
            }
            const std::size_t count_px = static_cast<std::size_t>(height) * width;
            std::vector<double> plane(count_px);
            const int channel = idx;
            for (std::size_t i = 0; i < count_px; ++i) {
                plane[i] = static_cast<double>(rgb[i * 3 + static_cast<std::size_t>(channel)]);
            }
            std::free(rgb);
            models.push_back(fit_flat_model(plane.data(), height, width, 4, 4, 1, 3.0));
            poll_cancel(cancel, cancel_context);
        }
        set_out_string(out_json, dump_json(models_to_json(models)));
    });
}

int sc_convert_flat_gains(const char* models_json, int height, int width, float** out_rgb) {
    if (out_rgb != nullptr) *out_rgb = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_rgb == nullptr) throw std::invalid_argument("out_rgb is null");
        if (models_json == nullptr) throw std::invalid_argument("models_json is null");
        if (height <= 0 || width <= 0) throw std::invalid_argument("gain dimensions must be positive");
        const std::vector<FlatModel> models = parse_flat_models(models_json);
        const std::size_t count = static_cast<std::size_t>(height) * width * 3;
        std::unique_ptr<float, decltype(&std::free)> buffer(alloc_array<float>(count),
                                                           &std::free);
        try {
            eval_flat_gain_rgb(models.data(), height, width, buffer.get(), 3.0, 256);
        } catch (const std::exception& e) {
            throw CodedError(SC_ERR_INTERNAL, e.what());
        }
        *out_rgb = buffer.release();
    });
}

int sc_convert_merged_shape(const char* path, const char* mode, int* out_height,
                            int* out_width) {
    if (out_height != nullptr) *out_height = 0;
    if (out_width != nullptr) *out_width = 0;
    return guard(SC_ERR_INVALID, [&]() {
        if (path == nullptr || mode == nullptr) throw std::invalid_argument("null argument");
        if (out_height == nullptr || out_width == nullptr) {
            throw std::invalid_argument("null output pointer");
        }
        raw::RawFields fields;
        try {
            raw::Decoder decoder(path);
            fields = decoder.fields();
        } catch (const raw::RawError& e) {
            throw CodedError(SC_ERR_INVALID, read_failure_message(path, e));
        }
        // Merged shape and crop view.
        if (std::string(mode) == "pixelshift") {
            *out_height = fields.visible.height;
            *out_width = fields.visible.width;
            return;
        }
        auto slice_len = [](int start, int stop, int length) {
            if (start < 0) start += length;
            if (start < 0) start = 0;
            if (start > length) start = length;
            if (stop < 0) stop += length;
            if (stop < 0) stop = 0;
            if (stop > length) stop = length;
            return stop > start ? stop - start : 0;
        };
        int vh = fields.visible.height;
        int vw = fields.visible.width;
        if (fields.crop_width > 0 && fields.crop_height > 0) {
            vh = slice_len(fields.crop_top_margin,
                           fields.crop_top_margin + fields.crop_height, vh);
            vw = slice_len(fields.crop_left_margin,
                           fields.crop_left_margin + fields.crop_width, vw);
        }
        vh -= vh % 2;
        vw -= vw % 2;
        *out_height = vh / 2;
        *out_width = vw / 2;
    });
}

int sc_convert_first_read_error(const char* const* paths, int count, const char* mode,
                                char** out_message) {
    if (out_message != nullptr) *out_message = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_message == nullptr) throw std::invalid_argument("out_message is null");
        if (mode == nullptr) throw std::invalid_argument("mode is null");
        if (count < 0 || (count > 0 && paths == nullptr)) {
            throw std::invalid_argument("paths is null");
        }
        for (int i = 0; i < count; ++i) {
            if (paths[i] == nullptr) throw std::invalid_argument("null path");
            float* rgb = nullptr;
            int height = 0, width = 0;
            try {
                raw::read_rgb01(paths[i], mode, 0, &rgb, &height, &width);
            } catch (const raw::RawError& e) {
                set_out_string(out_message, read_failure_message(paths[i], e));
                return;
            }
            std::free(rgb);
        }
    });
}

int sc_convert_frame_dimensions(const char* path, int* out_height, int* out_width) {
    if (out_height != nullptr) *out_height = 0;
    if (out_width != nullptr) *out_width = 0;
    return guard(SC_ERR_IO, [&]() {
        if (path == nullptr) throw std::invalid_argument("path is null");
        if (out_height == nullptr || out_width == nullptr) {
            throw std::invalid_argument("null output pointer");
        }
        const std::string text(path);
        if (rollutil::lower_ascii(rollutil::suffix_of_path(text)) == ".frame") {
            const FrameCacheHeader header = read_frame_cache_header(text);
            *out_height = header.height;
            *out_width = header.width;
            return;
        }
        const MergedArrays arrays = read_merged_arrays(text);
        *out_height = arrays.image.height;
        *out_width = arrays.image.width;
    });
}

int sc_convert_long_frame(const char* const* paths, const char* mode,
                          const char* flat_models_json, const float* anchor_gains,
                          const sc_orientation* orientation, int rotate_180,
                          const char* label, sc_convert_cancel_fn cancel,
                          void* cancel_context, uint16_t** out_half,
                          int* out_height, int* out_width, char** out_info_json) {
    if (out_half != nullptr) *out_half = nullptr;
    if (out_height != nullptr) *out_height = 0;
    if (out_width != nullptr) *out_width = 0;
    if (out_info_json != nullptr) *out_info_json = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_half == nullptr || out_height == nullptr || out_width == nullptr ||
            out_info_json == nullptr) {
            throw std::invalid_argument("null output pointer");
        }
        if (paths == nullptr || mode == nullptr) throw std::invalid_argument("null argument");
        for (int i = 0; i < 6; ++i) {
            if (paths[i] == nullptr) throw std::invalid_argument("null capture path");
            if (is_tiff_path(paths[i])) throw CodedError(SC_ERR_INVALID, tiff_refusal(paths[i]));
        }
        struct Plane {
            std::vector<float> data;
            int height = 0;
            int width = 0;
        };
        struct Shape {
            std::string name;
            int height = 0;
            int width = 0;
        };
        auto read_channel = [&](const std::string& path, int channel) -> Plane {
            poll_cancel(cancel, cancel_context);
            float* rgb = nullptr;
            int height = 0, width = 0;
            try {
                raw::read_rgb01(path, mode, 0, &rgb, &height, &width);
            } catch (const raw::RawError& e) {
                throw CodedError(SC_ERR_INVALID, read_failure_message(path, e));
            }
            if (cancel != nullptr && cancel(cancel_context) != 0) {
                std::free(rgb);
                throw CodedError(SC_ERR_CALIB_CANCELLED, "cancelled");
            }
            Plane plane;
            plane.height = height;
            plane.width = width;
            if (rgb != nullptr && height > 0 && width > 0) {
                const std::size_t count_px = static_cast<std::size_t>(height) * width;
                plane.data.resize(count_px);
                for (std::size_t i = 0; i < count_px; ++i) {
                    plane.data[i] = rgb[i * 3 + static_cast<std::size_t>(channel)];
                }
            }
            std::free(rgb);
            return plane;
        };
        auto same_size_error = [](const std::vector<Shape>& shapes) {
            std::string detail;
            for (std::size_t i = 0; i < shapes.size(); ++i) {
                if (i > 0) detail += ", ";
                detail += shapes[i].name + " " + std::to_string(shapes[i].width) + "x" +
                          std::to_string(shapes[i].height);
            }
            return "Captures in one triplet differ in size (" + detail +
                   "): a mixed capture, mode or crop. Not merged; every frame of a "
                   "roll must come from one body in one mode.";
        };

        std::vector<FlatModel> models;
        if (flat_models_json != nullptr && flat_models_json[0] != '\0') {
            models = parse_flat_models(std::string(flat_models_json));
        }

        std::vector<Plane> planes(3);
        std::vector<Shape> normal_shapes;
        std::vector<Shape> long_shapes;
        normal_shapes.reserve(3);
        long_shapes.reserve(3);
        std::vector<std::string> infos;
        infos.reserve(3);
        for (int i = 0; i < 3; ++i) {
            const std::string normal_path(paths[i]);
            const std::string long_path(paths[3 + i]);
            Plane normal = read_channel(normal_path, i);
            Plane longer = read_channel(long_path, i);
            // require_same_size for one pair (raw_to_exr_personal.py:274).
            std::vector<Shape> pair;
            auto add_shape = [&](const Shape& s) {
                for (Shape& existing : pair) {
                    if (existing.name == s.name) {
                        existing.height = s.height;
                        existing.width = s.width;
                        return;
                    }
                }
                pair.push_back(s);
            };
            const Shape ns{rollutil::base_name(normal_path), normal.height, normal.width};
            const Shape ls{rollutil::base_name(long_path), longer.height, longer.width};
            add_shape(ns);
            add_shape(ls);
            bool differ = false;
            for (const Shape& s : pair) {
                if (s.height != pair[0].height || s.width != pair[0].width) differ = true;
            }
            if (differ) throw CodedError(SC_ERR_INVALID, same_size_error(pair));
            normal_shapes.push_back(ns);
            long_shapes.push_back(ls);
            poll_cancel(cancel, cancel_context);
            if (normal.data.empty() || longer.data.empty()) {
                throw CodedError(SC_ERR_INVALID, "empty capture frame");
            }
            LongMergeResult merged;
            try {
                merged = merge_long_channel(normal.data, longer.data, normal.height,
                                            normal.width);
            } catch (const std::exception& e) {
                throw CodedError(SC_ERR_INTERNAL, e.what());
            }
            if (merged.merged.size() !=
                static_cast<std::size_t>(normal.height) * normal.width) {
                throw CodedError(SC_ERR_INTERNAL, "merge_long_channel returned a wrong shape");
            }
            planes[static_cast<std::size_t>(i)].data = std::move(merged.merged);
            planes[static_cast<std::size_t>(i)].height = normal.height;
            planes[static_cast<std::size_t>(i)].width = normal.width;
            infos.push_back(long_merge_info_json(merged.info));
            poll_cancel(cancel, cancel_context);
        }
        {
            // The long-set merge falls back to the engine on the
            // fast path's error; the engine's message lists the normal
            // captures then the long captures (raw_to_exr_personal.py:1747).
            std::vector<Shape> shapes = normal_shapes;
            shapes.insert(shapes.end(), long_shapes.begin(), long_shapes.end());
            bool differ = false;
            for (const Shape& s : shapes) {
                if (s.height != shapes[0].height || s.width != shapes[0].width) differ = true;
            }
            if (differ) throw CodedError(SC_ERR_INVALID, same_size_error(shapes));
        }
        const int height = planes[0].height;
        const int width = planes[0].width;
        if (height <= 0 || width <= 0) {
            throw CodedError(SC_ERR_INVALID, "empty capture frame");
        }
        const std::size_t pixel_count = static_cast<std::size_t>(height) * width;

        std::vector<float> gain;
        for (int c = 0; c < 3; ++c) {
            poll_cancel(cancel, cancel_context);
            float* plane = planes[static_cast<std::size_t>(c)].data.data();
            if (!models.empty()) {
                gain.resize(pixel_count);
                try {
                    eval_flat_gain(models[static_cast<std::size_t>(c)], height, width,
                                   gain.data(), 3.0, 256);
                } catch (const std::exception& e) {
                    throw CodedError(SC_ERR_INTERNAL, e.what());
                }
                for (std::size_t i = 0; i < pixel_count; ++i) {
                    plane[i] = plane[i] * gain[i];
                }
            }
            if (anchor_gains != nullptr) {
                const float g = anchor_gains[static_cast<std::size_t>(c)];
                for (std::size_t i = 0; i < pixel_count; ++i) {
                    plane[i] = plane[i] * g;
                }
            }
            poll_cancel(cancel, cancel_context);
        }

        // Orientation of the merged frame: horizontal flip (always), optional
        // 180 degree rotation, then the orientation's relative transform.
        MergeOrientation orient;
        if (orientation != nullptr) {
            orient.mirror = orientation->mirror != 0;
            orient.turns = orientation->turns;
        } else {
            orient.mirror = true;
            orient.turns = 0;
        }
        const bool rot180 = rotate_180 != 0;
        const bool turn = needs_turn(orient, rot180);
        const bool relative_mirror = !orient.mirror;
        int turns_k = 0;
        if (turn) {
            const int rel = ((orient.turns % 4) + 4) % 4;
            turns_k = ((-rel) % 4 + 4) % 4;
        }
        const int result_height = (turns_k % 2 == 1) ? width : height;
        const int result_width = (turns_k % 2 == 1) ? height : width;
        auto map_point = [&](int y, int x) -> std::pair<int, int> {
            int cy = y, cx = x;
            int ch = height, cw = width;
            cx = cw - 1 - cx;
            if (rot180) {
                cy = ch - 1 - cy;
                cx = cw - 1 - cx;
            }
            if (turn) {
                if (relative_mirror) cx = cw - 1 - cx;
                for (int t = 0; t < turns_k; ++t) {
                    const int ny = cw - 1 - cx;
                    const int nx = cy;
                    cy = ny;
                    cx = nx;
                    std::swap(ch, cw);
                }
            }
            return {cy, cx};
        };
        const std::pair<int, int> origin = map_point(0, 0);
        int step_y_y = 0, step_y_x = 0, step_x_y = 0, step_x_x = 0;
        if (height > 1) {
            const auto p = map_point(1, 0);
            step_y_y = p.first - origin.first;
            step_y_x = p.second - origin.second;
        }
        if (width > 1) {
            const auto p = map_point(0, 1);
            step_x_y = p.first - origin.first;
            step_x_x = p.second - origin.second;
        }
        const std::size_t out_count =
            static_cast<std::size_t>(result_height) * result_width * 3;
        std::unique_ptr<uint16_t, decltype(&std::free)> buffer(
            alloc_array<uint16_t>(out_count), &std::free);
        std::size_t bad_count[3] = {0, 0, 0};
        bool has_max[3] = {false, false, false};
        float max_value[3] = {0.0f, 0.0f, 0.0f};
        for (int ay = 0; ay < height; ++ay) {
            if (cancel != nullptr && (ay & 255) == 0 && cancel(cancel_context) != 0) {
                throw CodedError(SC_ERR_CALIB_CANCELLED, "cancelled");
            }
            const int base_y = origin.first + step_y_y * ay;
            const int base_x = origin.second + step_y_x * ay;
            for (int ax = 0; ax < width; ++ax) {
                const int dy = base_y + step_x_y * ax;
                const int dx = base_x + step_x_x * ax;
                const std::size_t copy_idx = static_cast<std::size_t>(ay) * width + ax;
                const std::size_t dst =
                    (static_cast<std::size_t>(dy) * result_width + dx) * 3;
                for (int c = 0; c < 3; ++c) {
                    const float value = planes[static_cast<std::size_t>(c)].data[copy_idx];
                    const uint16_t bits = half_from_float(value);
                    buffer.get()[dst + static_cast<std::size_t>(c)] = bits;
                    if ((bits & 0x7c00u) == 0x7c00u) ++bad_count[c];
                    if (!std::isnan(value) && (!has_max[c] || value > max_value[c])) {
                        has_max[c] = true;
                        max_value[c] = value;
                    }
                }
            }
        }
        bool overflow = false;
        for (int c = 0; c < 3; ++c) {
            if (bad_count[c] > 0) overflow = true;
        }
        if (overflow) {
            // raw_to_exr_personal.py:1056-1071 to_half refusal.
            const char channels[3] = {'R', 'G', 'B'};
            std::string detail;
            for (int c = 0; c < 3; ++c) {
                if (bad_count[c] == 0) continue;
                if (!detail.empty()) detail += ", ";
                const double shown = has_max[c] ? static_cast<double>(max_value[c])
                                                : std::numeric_limits<double>::quiet_NaN();
                detail += std::string(1, channels[c]) + " " + std::to_string(bad_count[c]) +
                          " px (max " + format_4g(shown) + ")";
            }
            std::string gain_text;
            if (anchor_gains != nullptr) {
                gain_text = " at anchor gain R " + format_4g(anchor_gains[0]) + " G " +
                            format_4g(anchor_gains[1]) + " B " + format_4g(anchor_gains[2]);
            }
            const std::string frame_label = label != nullptr ? std::string(label) : std::string();
            throw CodedError(SC_ERR_RANGE, "[" + frame_label +
                                               "] pixels half float cannot hold" + gain_text +
                                               ": " + detail + ". Not written.");
        }
        std::string info_json = "[";
        for (std::size_t i = 0; i < infos.size(); ++i) {
            if (i > 0) info_json += ", ";
            info_json += infos[i];
        }
        info_json += "]";
        *out_half = buffer.release();
        *out_height = result_height;
        *out_width = result_width;
        set_out_string(out_info_json, info_json);
    });
}

}  // extern "C"

