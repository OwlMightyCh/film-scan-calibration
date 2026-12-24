#include "Common.hpp"

#include <cmath>
#include <cstring>
#include <deque>
#include <fstream>
#include <memory>
#include <string>
#include <vector>

#include "scancore/measure.hpp"

struct sc_roi_frame {
    scancore::RgbImage image;
    scancore::JsonValue meta;
};

namespace {

using namespace scancore;
using namespace scancore::api_detail;

std::vector<std::uint8_t> read_bytes_file(const std::string& path, const char* what) {
    std::ifstream in(path, std::ios::binary);
    if (!in) throw IoError(std::string("cannot open ") + what + ": " + path);
    in.seekg(0, std::ios::end);
    const std::streamoff size = in.tellg();
    if (size < 0) throw IoError(std::string("cannot read ") + what + ": " + path);
    in.seekg(0, std::ios::beg);
    std::vector<std::uint8_t> data(static_cast<std::size_t>(size));
    if (size > 0 && !in.read(reinterpret_cast<char*>(data.data()), size)) {
        throw IoError(std::string("cannot read ") + what + ": " + path);
    }
    return data;
}

double parse_json_number_or_special(const JsonValue& value, const char* what) {
    if (value.kind == JsonValue::Kind::Int) return static_cast<double>(value.integer);
    if (value.kind == JsonValue::Kind::Double) return value.number;
    if (value.kind == JsonValue::Kind::String) {
        if (value.string == "nan" || value.string == "NaN") return std::nan("");
        if (value.string == "inf" || value.string == "Infinity") return HUGE_VAL;
        if (value.string == "-inf" || value.string == "-Infinity") return -HUGE_VAL;
    }
    throw std::invalid_argument(std::string(what) + ": expected a number");
}

std::vector<double> parse_double_list(const JsonValue& value, const char* what) {
    if (value.kind != JsonValue::Kind::Array) {
        throw std::invalid_argument(std::string(what) + ": expected an array");
    }
    std::vector<double> out;
    out.reserve(value.array.size());
    for (const JsonValue& item : value.array) {
        out.push_back(parse_json_number_or_special(item, what));
    }
    return out;
}

RoiSpec parse_roi_spec(const JsonValue& value, const char* what) {
    if (value.is_null()) return RoiSpec::none();
    if (value.is_number()) return RoiSpec::fraction_of(need_number(value, what));
    if (value.is_array()) {
        if (value.array.size() != 4) {
            throw std::invalid_argument(std::string(what) + ": box needs 4 numbers");
        }
        return RoiSpec::from_box(need_number(value.array[0], what),
                                 need_number(value.array[1], what),
                                 need_number(value.array[2], what),
                                 need_number(value.array[3], what));
    }
    if (value.is_object()) {
        if (const JsonValue* f = value.find("fraction")) {
            return RoiSpec::fraction_of(need_number(*f, what));
        }
        if (const JsonValue* box = value.find("box")) {
            if (!box->is_array() || box->array.size() != 4) {
                throw std::invalid_argument(std::string(what) + ": box needs 4 numbers");
            }
            return RoiSpec::from_box(need_number(box->array[0], what),
                                     need_number(box->array[1], what),
                                     need_number(box->array[2], what),
                                     need_number(box->array[3], what));
        }
        throw std::invalid_argument(std::string(what) + ": bad ROI spec");
    }
    throw std::invalid_argument(std::string(what) + ": bad ROI spec");
}

struct OwnedMosaic {
    std::vector<std::uint16_t> image;
    std::vector<std::uint8_t> colors;
    std::vector<double> black;
    double white = 0.0;
    std::string desc;
    MosaicArrays arrays;
    ExifRecord exif;
};

std::optional<double> optional_exif_number(const JsonValue* value, const char* what) {
    if (value == nullptr || value->is_null()) return std::nullopt;
    return need_number(*value, what);
}

OwnedMosaic load_raw_descriptor(const JsonValue& desc) {
    if (!desc.is_object()) throw std::invalid_argument("raw descriptor must be an object");
    const int height = static_cast<int>(need_int(need_member(desc, "height", "raw"), "height"));
    const int width = static_cast<int>(need_int(need_member(desc, "width", "raw"), "width"));
    if (height <= 0 || width <= 0) throw std::invalid_argument("raw dimensions must be positive");
    const std::size_t pixels = static_cast<std::size_t>(height) * width;
    const std::string image_path =
        need_string(need_member(desc, "image_path", "raw"), "image_path");
    const std::string colors_path =
        need_string(need_member(desc, "colors_path", "raw"), "colors_path");
    const std::vector<std::uint8_t> image_bytes = read_bytes_file(image_path, "raw image");
    if (image_bytes.size() != pixels * sizeof(std::uint16_t)) {
        throw std::invalid_argument("raw image file has a wrong size");
    }
    const std::vector<std::uint8_t> color_bytes = read_bytes_file(colors_path, "raw colors");
    if (color_bytes.size() != pixels) {
        throw std::invalid_argument("raw colors file has a wrong size");
    }
    OwnedMosaic out;
    out.image.resize(pixels);
    std::memcpy(out.image.data(), image_bytes.data(), image_bytes.size());
    out.colors = color_bytes;
    if (const JsonValue* black = desc.find("black")) {
        out.black = parse_double_list(*black, "raw black");
    }
    if (const JsonValue* white = desc.find("white")) {
        out.white = need_number(*white, "raw white");
    }
    if (const JsonValue* text = desc.find("desc")) {
        out.desc = need_string(*text, "raw desc");
    }
    if (const JsonValue* exif = desc.find("exif")) {
        if (exif->is_object()) {
            out.exif.exposure_s = optional_exif_number(exif->find("exposure_s"), "exif");
            out.exif.iso = optional_exif_number(exif->find("iso"), "exif");
            out.exif.f_number = optional_exif_number(exif->find("f_number"), "exif");
        }
    }
    out.arrays.height = height;
    out.arrays.width = width;
    out.arrays.image = out.image.data();
    out.arrays.colors = out.colors.data();
    out.arrays.black = out.black;
    out.arrays.white = out.white;
    out.arrays.desc = out.desc;
    return out;
}

struct RoleRequest {
    bool present = false;
    std::vector<std::string> args;
    std::vector<const JsonValue*> raw_entries;
};

RoleRequest parse_role(const JsonValue& value) {
    RoleRequest out;
    if (value.is_null()) return out;
    if (value.is_array()) {
        out.present = true;
        out.args = need_string_list(value, "role args");
        return out;
    }
    if (value.is_object()) {
        out.present = true;
        out.args = need_string_list(need_member(value, "args", "role"), "role args");
        const JsonValue* raw = value.find("raw");
        if (raw != nullptr && raw->is_array()) {
            for (const JsonValue& entry : raw->array) {
                out.raw_entries.push_back(entry.is_null() ? nullptr : &entry);
            }
        }
        return out;
    }
    throw std::invalid_argument("role must be null, an array or an object");
}

void assign_role(FrameSetInput& target, const RoleRequest& request,
                 std::deque<OwnedMosaic>& storage) {
    target.present = request.present;
    target.args = request.args;
    std::vector<RawFrameInput> raw_inputs(request.args.size());
    for (std::size_t i = 0; i < request.args.size(); ++i) {
        const JsonValue* entry =
            i < request.raw_entries.size() ? request.raw_entries[i] : nullptr;
        if (entry == nullptr) continue;
        storage.push_back(load_raw_descriptor(*entry));
        RawFrameInput input;
        input.arrays = &storage.back().arrays;
        input.exif = storage.back().exif;
        raw_inputs[i] = input;
    }
    bool any_raw = false;
    for (const JsonValue* entry : request.raw_entries) {
        if (entry != nullptr) any_raw = true;
    }
    if (any_raw) target.raw = std::move(raw_inputs);
}

std::optional<double> parse_exif_number(const JsonValue& value, const char* what) {
    if (value.is_null()) return std::nullopt;
    if (value.is_int()) return static_cast<double>(value.integer);
    if (value.is_double()) return value.number;
    if (value.is_bool()) return value.boolean ? 1.0 : 0.0;
    if (value.is_string()) {
        const std::string& text = value.string;
        char* end = nullptr;
        const double parsed = std::strtod(text.c_str(), &end);
        if (end != nullptr && *end == '\0' && end != text.c_str() &&
            std::isfinite(parsed)) {
            return parsed;
        }
    }
    (void)what;
    return std::nullopt;
}

std::map<std::string, std::optional<double>> parse_exif_provider(const JsonValue& root) {
    std::map<std::string, std::optional<double>> out;
    if (!root.is_object()) throw std::invalid_argument("exif JSON must be an object");
    for (const auto& item : root.object) {
        if (item.second.is_object()) {
            const JsonValue* exp = item.second.find("exposure_s");
            out[item.first] = exp != nullptr ? parse_exif_number(*exp, "exposure_s")
                                             : std::nullopt;
        } else {
            out[item.first] = parse_exif_number(item.second, "exposure_s");
        }
    }
    return out;
}

void add_hist_plugins(JsonValue& out, const HistPlanes& planes) {
    JsonValue obj;
    obj.kind = JsonValue::Kind::Object;
    for (int c = 0; c < 3; ++c) {
        JsonValue arr;
        arr.kind = JsonValue::Kind::Array;
        for (double v : planes[static_cast<std::size_t>(c)]) {
            if (!std::isfinite(v)) {
                throw std::runtime_error("JSON cannot encode a non-finite number");
            }
            arr.array.push_back(jv_double(v));
        }
        obj.object[std::string(1, kChannels[c])] = std::move(arr);
    }
    out = std::move(obj);
}

}  // namespace

extern "C" {

int sc_measure_run_extraction(const char* request_json, char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_json == nullptr) throw std::invalid_argument("out_json is null");
        if (request_json == nullptr) throw std::invalid_argument("request_json is null");
        const JsonValue request = parse_json_string(request_json, "request_json");
        if (!request.is_object()) throw std::invalid_argument("request_json must be an object");
        ExtractionInput input;
        input.roll_id = need_string(need_member(request, "roll_id", "request_json"), "roll_id");
        if (const JsonValue* out = request.find("out_path")) {
            if (!out->is_null()) input.out_path = need_string(*out, "out_path");
        }
        if (const JsonValue* family = request.find("film_family")) {
            if (!family->is_null()) input.film_family = need_string(*family, "film_family");
        }
        if (const JsonValue* rois = request.find("rois")) {
            if (rois->is_object()) {
                for (const auto& item : rois->object) {
                    input.rois[item.first] = parse_roi_spec(item.second, "rois");
                }
            } else if (!rois->is_null()) {
                throw std::invalid_argument("rois must be an object or null");
            }
        }
        std::deque<OwnedMosaic> storage;
        RoleRequest plain;
        RoleRequest dmin;
        RoleRequest dmax;
        if (const JsonValue* v = request.find("plain")) plain = parse_role(*v);
        if (const JsonValue* v = request.find("dmin")) dmin = parse_role(*v);
        if (const JsonValue* v = request.find("dmax")) dmax = parse_role(*v);
        assign_role(input.plain, plain, storage);
        assign_role(input.dmin, dmin, storage);
        assign_role(input.dmax, dmax, storage);
        const JsonValue record = run_extraction(input);
        set_out_string(out_json, dump_json(record));
    });
}

int sc_roi_open(const char* path, sc_roi_frame** out_frame, int* out_height,
                int* out_width) {
    if (out_frame != nullptr) *out_frame = nullptr;
    if (out_height != nullptr) *out_height = 0;
    if (out_width != nullptr) *out_width = 0;
    return guard(SC_ERR_IO, [&]() {
        if (out_frame == nullptr || out_height == nullptr || out_width == nullptr)
            throw std::invalid_argument("null output pointer");
        if (path == nullptr) throw std::invalid_argument("path is null");
        MergedArrays arrays = read_merged_arrays(path);
        std::unique_ptr<sc_roi_frame> frame(new sc_roi_frame());
        frame->image = std::move(arrays.image);
        frame->meta = std::move(arrays.meta);
        *out_height = frame->image.height;
        *out_width = frame->image.width;
        *out_frame = frame.release();
    });
}

void sc_roi_close(sc_roi_frame* frame) { delete frame; }

int sc_roi_preview(const sc_roi_frame* frame, int rgb, uint8_t** out_pixels,
                   int* out_height, int* out_width, int* out_step) {
    if (out_pixels != nullptr) *out_pixels = nullptr;
    if (out_height != nullptr) *out_height = 0;
    if (out_width != nullptr) *out_width = 0;
    if (out_step != nullptr) *out_step = 0;
    return guard(SC_ERR_INVALID, [&]() {
        if (frame == nullptr || out_pixels == nullptr || out_height == nullptr ||
            out_width == nullptr || out_step == nullptr) {
            throw std::invalid_argument("null argument");
        }
        const PreviewU8 preview =
            rgb != 0 ? roi_preview_rgb(frame->image) : roi_preview_grey(frame->image);
        if (!preview.values.empty()) {
            std::unique_ptr<uint8_t, decltype(&std::free)> buffer(
                alloc_array<uint8_t>(preview.values.size()), &std::free);
            std::memcpy(buffer.get(), preview.values.data(), preview.values.size());
            *out_pixels = buffer.release();
        }
        *out_height = preview.height;
        *out_width = preview.width;
        *out_step = preview.step;
    });
}

int sc_roi_measure(const sc_roi_frame* frame, const char* box_json, char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_json == nullptr) throw std::invalid_argument("out_json is null");
        if (frame == nullptr || box_json == nullptr)
            throw std::invalid_argument("null argument");
        const JsonValue box_value = parse_json_string(box_json, "box_json");
        const std::vector<double> box = parse_double_list(box_value, "box_json");
        const JsonValue result = roi_measure(frame->image, box);
        set_out_string(out_json, dump_json(result));
    });
}

int sc_hist_verdict(const char* planes_json, char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_json == nullptr) throw std::invalid_argument("out_json is null");
        if (planes_json == nullptr) throw std::invalid_argument("planes_json is null");
        const JsonValue root = parse_json_string(planes_json, "planes_json");
        HistPlanes planes;
        if (root.is_object()) {
            for (int c = 0; c < 3; ++c) {
                const std::string key(1, kChannels[c]);
                const JsonValue& arr = need_member(root, key, "planes_json");
                planes[static_cast<std::size_t>(c)] = parse_double_list(arr, "planes_json");
            }
        } else if (root.is_array() && root.array.size() == 3) {
            for (int c = 0; c < 3; ++c) {
                planes[static_cast<std::size_t>(c)] =
                    parse_double_list(root.array[static_cast<std::size_t>(c)], "planes_json");
            }
        } else {
            throw std::invalid_argument("planes_json must be an object or three arrays");
        }
        const HistVerdict verdict = hist_verdict(planes);
        JsonValue out;
        out.kind = JsonValue::Kind::Object;
        out.object["valid"] = jv_bool(verdict.valid);
        if (verdict.valid) {
            JsonValue finite;
            finite.kind = JsonValue::Kind::Object;
            for (int c = 0; c < 3; ++c) {
                JsonValue arr;
                arr.kind = JsonValue::Kind::Array;
                for (double v : verdict.finite[static_cast<std::size_t>(c)]) {
                    arr.array.push_back(jv_double(v));
                }
                finite.object[std::string(1, kChannels[c])] = std::move(arr);
            }
            out.object["finite"] = std::move(finite);
        } else {
            out.object["finite"] = jv_null();
        }
        out.object["verdict"] = jv_string(verdict.verdict);
        out.object["colour"] = jv_string(verdict.colour);
        set_out_string(out_json, dump_json(out));
    });
}

int sc_frame_hist_planes(const char* request_json, char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_IO, [&]() {
        if (out_json == nullptr) throw std::invalid_argument("out_json is null");
        if (request_json == nullptr) throw std::invalid_argument("request_json is null");
        const JsonValue request = parse_json_string(request_json, "request_json");
        if (!request.is_object()) throw std::invalid_argument("request_json must be an object");
        const std::vector<std::string> args =
            need_string_list(need_member(request, "args", "request_json"), "args");
        RoiSpec spec = RoiSpec::none();
        if (const JsonValue* box = request.find("box")) {
            spec = parse_roi_spec(*box, "box");
        }
        HistPlanes planes;
        if (args.size() == 1) {
            planes = frame_hist_planes(args[0], spec);
        } else {
            const JsonValue* raw = request.find("raw");
            if (raw == nullptr || !raw->is_array()) {
                throw std::invalid_argument("raw descriptors are required for three args");
            }
            if (raw->array.size() != 3)
                throw std::invalid_argument("raw needs three descriptors");
            std::deque<OwnedMosaic> storage;
            for (const JsonValue& entry : raw->array) {
                storage.push_back(load_raw_descriptor(entry));
            }
            std::vector<const MosaicArrays*> arrays;
            for (const OwnedMosaic& mosaic : storage) arrays.push_back(&mosaic.arrays);
            planes = frame_hist_planes_raw(args, arrays, spec);
        }
        JsonValue out;
        add_hist_plugins(out, planes);
        set_out_string(out_json, dump_json(out));
    });
}

int sc_missing_exposures(const char* frame_args_json, const char* exif_json,
                         char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_IO, [&]() {
        if (out_json == nullptr) throw std::invalid_argument("out_json is null");
        if (frame_args_json == nullptr) throw std::invalid_argument("frame_args_json is null");
        const JsonValue args_root = parse_json_string(frame_args_json, "frame_args_json");
        const std::vector<std::string> args = need_string_list(args_root, "frame_args_json");
        std::map<std::string, std::optional<double>> exif;
        if (exif_json != nullptr && exif_json[0] != '\0') {
            const JsonValue exif_root = parse_json_string(exif_json, "exif_json");
            if (!exif_root.is_null()) exif = parse_exif_provider(exif_root);
        }
        ExifProvider provider = [&exif](const std::string& path) -> std::optional<double> {
            const auto it = exif.find(path);
            if (it == exif.end()) return std::nullopt;
            return it->second;
        };
        const std::vector<MissingExposure> missing = missing_exposures(args, provider);
        JsonValue arr;
        arr.kind = JsonValue::Kind::Array;
        for (const MissingExposure& item : missing) {
            JsonValue entry;
            entry.kind = JsonValue::Kind::Object;
            entry.object["index"] = jv_int(item.index);
            entry.object["channel"] =
                item.channel ? jv_string(std::string(1, kChannels[*item.channel])) : jv_null();
            entry.object["path"] = jv_string(item.path);
            arr.array.push_back(std::move(entry));
        }
        set_out_string(out_json, dump_json(arr));
    });
}

int sc_parse_shutter_input(const char* text, double* out_seconds) {
    if (out_seconds != nullptr) *out_seconds = 0.0;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_seconds == nullptr) throw std::invalid_argument("out_seconds is null");
        if (text == nullptr) throw std::invalid_argument("text is null");
        *out_seconds = parse_shutter_input(text);
    });
}

}  // extern "C"
