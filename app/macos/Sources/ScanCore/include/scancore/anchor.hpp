#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

#include "scancore/roll.hpp"

namespace scancore {

// raw_to_exr_personal.py:626-640.
inline constexpr const char* kValuesLinear =
    "linear, black-subtracted, normalized to white level";
inline constexpr const char* kValuesAnchored =
    "linear, black-subtracted, normalized to white level, then multiplied by "
    "10^dmin_exr_scale per channel (film base = 1.0)";
inline constexpr const char* kBakedDminNote =
    "density vs sensor white level, matching raw_to_exr normalization, measured "
    "on the unanchored Dmin frame. Baked into every EXR of this roll "
    "(x 10^dmin_exr_scale per channel, film base = 1.0), so re-measuring a "
    "baked frame reads about 0. Valid only if the dmin frame was shot at the "
    "roll's per-channel exposure and at the same ISO";
inline constexpr const char* kBakedBlockNote =
    "dmin_exr_scale is applied to every EXR in this folder (film base = 1.0).";
// raw_to_exr_personal.py:1032-1034 (anchor_from_record's rule field).
inline constexpr const char* kAnchorRule =
    "x 10^dmin_exr_scale per channel, applied before the half-float write";

// raw_to_exr_personal.py:993: math.log10(float(np.finfo(np.float32).max)).
// The gain is applied in float32; 10^d overflows it at d >= this bound.
double float32_log10_max();

struct Anchor {
    double dmin_exr_scale[3] = {0.0, 0.0, 0.0};
    double gain[3] = {1.0, 1.0, 1.0};
    float gain_f32[3] = {1.0f, 1.0f, 1.0f};
    std::string anchor_json;
    std::string rule = kAnchorRule;
};

struct AnchorOutcome {
    bool ok = false;
    Anchor anchor;
    // SystemExit text verbatim; other Python exceptions carry their type name
    // and str().
    std::string error;
    std::string error_type;  // empty on success
};

// raw_to_exr_personal.py:1001 anchor_from_record. record_json follows Python
// json.loads (NaN/Infinity accepted).
AnchorOutcome anchor_from_record(const JsonValue& record, const std::string& json_name);
AnchorOutcome anchor_from_record_json(const std::string& record_json,
                                      const std::string& json_name);

// raw_to_exr_personal.py:1037 confirm_warnings; answer is what input() returns
// for the prompt, used only when the record carries warnings.
struct ConfirmWarningsResult {
    bool proceed = true;
    bool prompted = false;
    std::string prompt;
    std::string error;  // SystemExit text when !proceed
};
ConfirmWarningsResult confirm_warnings(const JsonValue& record, const std::string& answer);
ConfirmWarningsResult confirm_warnings_json(const std::string& record_json,
                                            const std::string& answer);

// raw_to_exr_personal.py:1050 apply_anchor. rgb/out hold pixel_count RGB
// triples in float32; a null anchor copies rgb to out unchanged. Each value is
// multiplied by the channel's float32 gain, one float32 multiply.
void apply_anchor(const float* rgb, std::size_t pixel_count, const Anchor* anchor, float* out);

// raw_to_exr_personal.py:1056 to_half fed with apply_anchor's output (the
// conversion goes through scancore::to_half). On overflow the half bits are
// still written, ok is false and error holds the SystemExit text verbatim.
struct AnchoredHalf {
    bool ok = true;
    std::vector<std::uint16_t> half;  // height x width x 3 RGB half bits
    std::string error;
};
AnchoredHalf anchor_to_half(const float* rgb, int height, int width, const Anchor* anchor,
                            const std::string& label);

}  // namespace scancore
