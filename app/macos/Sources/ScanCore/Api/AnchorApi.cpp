#include "Common.hpp"

#include <cstdlib>
#include <cstring>
#include <memory>
#include <stdexcept>
#include <string>

#include "scancore/anchor.hpp"

namespace {

using namespace scancore;
using namespace scancore::api_detail;

}  // namespace

extern "C" {

int sc_anchor_from_record(const char* record_json, const char* json_name, char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_json == nullptr) throw std::invalid_argument("out_json is null");
        if (record_json == nullptr || json_name == nullptr)
            throw std::invalid_argument("null argument");
        const AnchorOutcome outcome = anchor_from_record_json(record_json, json_name);
        if (!outcome.ok) throw CodedError(SC_ERR_INVALID, outcome.error);
        JsonValue out;
        out.kind = JsonValue::Kind::Object;
        JsonValue dmin;
        dmin.kind = JsonValue::Kind::Object;
        JsonValue gain;
        gain.kind = JsonValue::Kind::Object;
        const char channels[3] = {'R', 'G', 'B'};
        for (int c = 0; c < 3; ++c) {
            const std::string ch(1, channels[c]);
            dmin.object[ch] = jv_double(outcome.anchor.dmin_exr_scale[c]);
            gain.object[ch] = jv_double(outcome.anchor.gain[c]);
        }
        out.object["dmin_exr_scale"] = std::move(dmin);
        out.object["gain"] = std::move(gain);
        out.object["anchor_json"] = jv_string(outcome.anchor.anchor_json);
        out.object["rule"] = jv_string(outcome.anchor.rule);
        set_out_string(out_json, dump_json(out));
    });
}

int sc_anchor_to_half(const float* rgb, int height, int width, const float* gains,
                      uint16_t** out_half) {
    if (out_half != nullptr) *out_half = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_half == nullptr) throw std::invalid_argument("out_half is null");
        if (height < 0 || width < 0) throw std::invalid_argument("invalid array shape");
        const std::size_t pixels = static_cast<std::size_t>(height) * width;
        if (pixels > 0 && rgb == nullptr) throw std::invalid_argument("rgb is null");
        Anchor anchor;
        const Anchor* anchor_ptr = nullptr;
        if (gains != nullptr) {
            for (int c = 0; c < 3; ++c) {
                anchor.gain_f32[c] = gains[c];
                anchor.gain[c] = static_cast<double>(gains[c]);
            }
            anchor_ptr = &anchor;
        }
        const AnchoredHalf result = anchor_to_half(rgb, height, width, anchor_ptr, "");
        if (!result.ok) throw CodedError(SC_ERR_RANGE, result.error);
        const std::size_t count = pixels * 3;
        if (count > 0) {
            std::unique_ptr<uint16_t, decltype(&std::free)> buffer(
                alloc_array<uint16_t>(count), &std::free);
            std::memcpy(buffer.get(), result.half.data(), count * sizeof(uint16_t));
            *out_half = buffer.release();
        }
    });
}

}  // extern "C"
