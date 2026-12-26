#include "Common.hpp"

#include <cstring>
#include <memory>
#include <string>
#include <vector>

#include "scancore/long.hpp"

namespace {

using namespace scancore;
using namespace scancore::api_detail;

JsonValue check_result_json(bool with_frames, bool has_frames, int frames,
                            const std::string* error,
                            const std::vector<std::string>& warnings) {
    JsonValue out;
    out.kind = JsonValue::Kind::Object;
    if (with_frames) {
        out.object["frames"] = error == nullptr && has_frames ? jv_int(frames) : jv_null();
    }
    out.object["error"] = error != nullptr ? jv_string(*error) : jv_null();
    out.object["warnings"] = jv_string_array(warnings);
    return out;
}

std::optional<double> parse_exif_value(const JsonValue& value) {
    if (value.is_object()) {
        const JsonValue* exp = value.find("exposure_s");
        if (exp == nullptr || exp->is_null()) return std::nullopt;
        if (exp->is_int()) return static_cast<double>(exp->integer);
        if (exp->is_double()) return exp->number;
        return std::nullopt;
    }
    if (value.is_null()) return std::nullopt;
    if (value.is_int()) return static_cast<double>(value.integer);
    if (value.is_double()) return value.number;
    return std::nullopt;
}

}  // namespace

extern "C" {

int sc_merge_long_channel(const float* short_plane, const float* long_plane, int height,
                          int width, float** out_merged, char** out_info_json) {
    if (out_merged != nullptr) *out_merged = nullptr;
    if (out_info_json != nullptr) *out_info_json = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_merged == nullptr || out_info_json == nullptr)
            throw std::invalid_argument("null output pointer");
        if (short_plane == nullptr || long_plane == nullptr)
            throw std::invalid_argument("null plane");
        if (height <= 0 || width <= 0)
            throw std::invalid_argument("image dimensions must be positive");
        const std::size_t count = static_cast<std::size_t>(height) * width;
        const std::vector<float> short_vec(short_plane, short_plane + count);
        const std::vector<float> long_vec(long_plane, long_plane + count);
        const LongMergeResult result = merge_long_channel(short_vec, long_vec, height, width);
        if (result.merged.size() != count)
            throw std::runtime_error("merge_long_channel returned a wrong shape");
        std::unique_ptr<float, decltype(&std::free)> buffer(alloc_array<float>(count),
                                                            &std::free);
        std::memcpy(buffer.get(), result.merged.data(), count * sizeof(float));
        std::string info = long_merge_info_json(result.info);
        char* info_copy = dup_string(info);
        *out_merged = buffer.release();
        *out_info_json = info_copy;
        (void)info;
    });
}

int sc_check_long_count(const char* files_json, char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_json == nullptr) throw std::invalid_argument("out_json is null");
        if (files_json == nullptr) throw std::invalid_argument("files_json is null");
        const JsonValue root = parse_json_string(files_json, "files_json");
        const std::vector<std::string> files = need_string_list(root, "files_json");
        JsonValue out;
        try {
            const int frames = check_long_count(files);
            out = check_result_json(true, true, frames, nullptr, {});
        } catch (const LongCheckError& e) {
            const std::string message = e.what();
            out = check_result_json(true, false, 0, &message, e.warnings);
        }
        set_out_string(out_json, dump_json(out));
    });
}

int sc_check_long_tiffs(const char* files_json, char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_json == nullptr) throw std::invalid_argument("out_json is null");
        if (files_json == nullptr) throw std::invalid_argument("files_json is null");
        const JsonValue root = parse_json_string(files_json, "files_json");
        const std::vector<std::string> files = need_string_list(root, "files_json");
        JsonValue out;
        try {
            check_long_tiffs(files);
            out = check_result_json(false, false, 0, nullptr, {});
        } catch (const LongCheckError& e) {
            const std::string message = e.what();
            out = check_result_json(false, false, 0, &message, e.warnings);
        }
        set_out_string(out_json, dump_json(out));
    });
}

int sc_check_long_exposures(const char* files_json, const char* exif_json,
                            char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_json == nullptr) throw std::invalid_argument("out_json is null");
        if (files_json == nullptr || exif_json == nullptr)
            throw std::invalid_argument("null argument");
        const JsonValue files_root = parse_json_string(files_json, "files_json");
        const std::vector<std::string> files = need_string_list(files_root, "files_json");
        const JsonValue exif_root = parse_json_string(exif_json, "exif_json");
        if (!exif_root.is_object()) throw std::invalid_argument("exif_json must be an object");
        std::map<std::string, LongExif> exif;
        for (const auto& item : exif_root.object) {
            LongExif entry;
            entry.exposure_s = parse_exif_value(item.second);
            exif.emplace(item.first, entry);
        }
        JsonValue out;
        try {
            const std::vector<std::string> warnings = check_long_exposures(files, exif);
            out = check_result_json(false, false, 0, nullptr, warnings);
        } catch (const LongCheckError& e) {
            const std::string message = e.what();
            out = check_result_json(false, false, 0, &message, e.warnings);
        }
        set_out_string(out_json, dump_json(out));
    });
}

}  // extern "C"
