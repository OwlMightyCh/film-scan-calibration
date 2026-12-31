#include "Common.hpp"

#include <cerrno>
#include <cmath>
#include <cstdlib>
#include <string>
#include <utility>
#include <vector>

namespace {

using namespace scancore;
using namespace scancore::api_detail;

JsonValue check_to_json(const preflight::Check& check) {
    JsonValue out;
    out.kind = JsonValue::Kind::Object;
    out.object["level"] = jv_string(check.level);
    out.object["code"] = jv_string(check.code);
    out.object["text"] = jv_string(check.text);
    out.object["frame"] = jv_int_opt(check.frame);
    return out;
}

JsonValue checks_to_json(const std::vector<preflight::Check>& checks) {
    JsonValue arr;
    arr.kind = JsonValue::Kind::Array;
    for (const preflight::Check& check : checks) arr.array.push_back(check_to_json(check));
    return arr;
}

JsonValue preflight_to_json(const preflight::Preflight& pf) {
    JsonValue out;
    out.kind = JsonValue::Kind::Object;
    out.object["files"] = jv_string_array(pf.files);
    JsonValue frames;
    frames.kind = JsonValue::Kind::Array;
    for (const auto& frame : pf.frames) frames.array.push_back(jv_string_array(frame));
    out.object["frames"] = std::move(frames);
    out.object["flats"] = pf.flats ? jv_string_array(*pf.flats) : jv_null();
    out.object["checks"] = checks_to_json(pf.checks);
    JsonValue sets;
    sets.kind = JsonValue::Kind::Array;
    for (const preflight::FrameSet& set : pf.sets) {
        JsonValue item;
        item.kind = JsonValue::Kind::Object;
        item.object["files"] = jv_string_array(set.files);
        item.object["flat"] = jv_bool(set.flat);
        item.object["frame"] = jv_int_opt(set.frame);
        sets.array.push_back(std::move(item));
    }
    out.object["sets"] = std::move(sets);
    return out;
}

preflight::FlatsArg parse_flats(const JsonValue& value) {
    if (value.is_null()) return preflight::FlatsArg::none();
    if (value.is_bool()) {
        return value.boolean ? preflight::FlatsArg::invalid() : preflight::FlatsArg::none();
    }
    if (value.is_int()) {
        return value.integer != 0 ? preflight::FlatsArg::invalid()
                                  : preflight::FlatsArg::none();
    }
    if (value.is_double()) {
        return value.number != 0.0 ? preflight::FlatsArg::invalid()
                                   : preflight::FlatsArg::none();
    }
    if (value.is_string()) {
        if (value.string.empty()) return preflight::FlatsArg::none();
        if (value.string == "last") return preflight::FlatsArg::last();
        return preflight::FlatsArg::invalid();
    }
    if (value.is_array()) {
        if (value.array.empty()) return preflight::FlatsArg::none();
        std::vector<std::string> paths;
        for (const JsonValue& item : value.array) {
            if (!item.is_string()) return preflight::FlatsArg::invalid();
            paths.push_back(item.string);
        }
        return preflight::FlatsArg::of(std::move(paths));
    }
    if (value.is_object()) {
        return value.object.empty() ? preflight::FlatsArg::none()
                                    : preflight::FlatsArg::invalid();
    }
    return preflight::FlatsArg::invalid();
}

std::optional<double> parse_exif_scalar(const JsonValue& value) {
    switch (value.kind) {
        case JsonValue::Kind::Null: return std::nullopt;
        case JsonValue::Kind::Int: return static_cast<double>(value.integer);
        case JsonValue::Kind::Double:
            return std::isfinite(value.number) ? std::optional<double>(value.number)
                                               : std::nullopt;
        case JsonValue::Kind::Bool: return value.boolean ? 1.0 : 0.0;
        case JsonValue::Kind::String: {
            const std::string& text = value.string;
            std::size_t first = 0, last = text.size();
            while (first < last && (text[first] == ' ' || text[first] == '\t' ||
                                    text[first] == '\n' || text[first] == '\r'))
                ++first;
            while (last > first && (text[last - 1] == ' ' || text[last - 1] == '\t' ||
                                    text[last - 1] == '\n' || text[last - 1] == '\r'))
                --last;
            if (first == last) return std::nullopt;
            const std::string trimmed = text.substr(first, last - first);
            char* end = nullptr;
            errno = 0;
            const double parsed = std::strtod(trimmed.c_str(), &end);
            if (end == nullptr || *end != '\0') return std::nullopt;
            return std::isfinite(parsed) ? std::optional<double>(parsed) : std::nullopt;
        }
        default: return std::nullopt;
    }
}

preflight::ExifMap parse_exif_map(const JsonValue& root) {
    if (!root.is_object()) throw std::invalid_argument("exif JSON must be an object");
    preflight::ExifMap out;
    for (const auto& item : root.object) {
        preflight::ExifValues values;
        if (item.second.is_object()) {
            if (const JsonValue* v = item.second.find("exposure_s")) {
                values.exposure_s = parse_exif_scalar(*v);
            }
            if (const JsonValue* v = item.second.find("iso")) {
                values.iso = parse_exif_scalar(*v);
            }
            if (const JsonValue* v = item.second.find("f_number")) {
                values.f_number = parse_exif_scalar(*v);
            }
        }
        out.emplace(item.first, values);
    }
    return out;
}

}  // namespace

extern "C" {

int sc_roll_check_folder(const char* folder, const char* mode, const char* flats_json,
                         int long_set, int dmin_frame, int dmax_frame, char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_json == nullptr) throw std::invalid_argument("out_json is null");
        if (folder == nullptr || mode == nullptr) throw std::invalid_argument("null argument");
        preflight::FlatsArg flats = preflight::FlatsArg::none();
        if (flats_json != nullptr && flats_json[0] != '\0') {
            const JsonValue value = parse_json_string(flats_json, "flats_json");
            flats = parse_flats(value);
        }
        const preflight::Preflight pf = preflight::check_folder(
            folder, mode, flats, long_set != 0,
            dmin_frame > 0 ? std::optional<int>(dmin_frame) : std::nullopt,
            dmax_frame > 0 ? std::optional<int>(dmax_frame) : std::nullopt);
        set_out_string(out_json, dump_json(preflight_to_json(pf)));
    });
}

int sc_roll_check_exposures(const char* preflight_json, const char* exif_json,
                            char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_json == nullptr) throw std::invalid_argument("out_json is null");
        if (preflight_json == nullptr) throw std::invalid_argument("preflight_json is null");
        const JsonValue pf_json = parse_json_string(preflight_json, "preflight_json");
        preflight::Preflight pf;
        pf.files = need_string_list(need_member(pf_json, "files", "preflight_json"), "files");
        if (const JsonValue* frames = pf_json.find("frames")) {
            if (frames->is_array()) {
                for (const JsonValue& frame : frames->array) {
                    pf.frames.push_back(need_string_list(frame, "frames"));
                }
            }
        }
        std::vector<preflight::Check> checks;
        if (exif_json == nullptr) {
            checks = preflight::check_exposures(pf, {}, true);
        } else {
            const JsonValue exif_value = parse_json_string(exif_json, "exif_json");
            if (exif_value.is_null()) {
                checks = preflight::check_exposures(pf, {}, true);
            } else {
                checks = preflight::check_exposures(pf, parse_exif_map(exif_value), false);
            }
        }
        set_out_string(out_json, dump_json(checks_to_json(checks)));
    });
}

}  // extern "C"
