#include "scancore/anchor.hpp"

#include "PythonJson.hpp"
#include "scancore/short.hpp"

#include <cmath>
#include <limits>
#include <stdexcept>

namespace scancore {
namespace {

using anchor_internal::json_truthy;
using anchor_internal::parse_json_python;
using anchor_internal::python_format_g4;
using anchor_internal::python_repr;
using anchor_internal::python_str_repr;

// str(value) as the error message interpolates it: strings unquoted, other
// types through Python repr.
std::string python_str(const JsonValue& value) {
    if (value.kind == JsonValue::Kind::String) return value.string;
    return python_repr(value);
}

const char* type_name(const JsonValue& v) {
    switch (v.kind) {
        case JsonValue::Kind::Null: return "NoneType";
        case JsonValue::Kind::Bool: return "bool";
        case JsonValue::Kind::Int: return "int";
        case JsonValue::Kind::Double: return "float";
        case JsonValue::Kind::String: return "str";
        case JsonValue::Kind::Array: return "list";
        case JsonValue::Kind::Object: return "dict";
    }
    return "object";
}

AnchorOutcome failure(const char* type, std::string message) {
    AnchorOutcome out;
    out.ok = false;
    out.error_type = type;
    out.error = std::move(message);
    return out;
}

AnchorOutcome index_error(const JsonValue& container, const std::string& key) {
    switch (container.kind) {
        case JsonValue::Kind::Object: {
            const auto it = container.object.find(key);
            if (it == container.object.end()) {
                return failure("KeyError", python_str_repr(key));
            }
            return failure("TypeError", "missing member");  // unused; caller uses found
        }
        case JsonValue::Kind::Array:
            return failure("TypeError", "list indices must be integers or slices, not str");
        case JsonValue::Kind::String:
            return failure("TypeError", "string indices must be integers, not 'str'");
        default:
            return failure("TypeError",
                           std::string("'") + type_name(container) + "' object is not subscriptable");
    }
}

// Python container[key]; false when it cannot be looked up (outcome set).
bool subscript(const JsonValue& container, const std::string& key, const JsonValue*& out,
               AnchorOutcome& outcome) {
    if (container.kind != JsonValue::Kind::Object) {
        outcome = index_error(container, key);
        return false;
    }
    const auto it = container.object.find(key);
    if (it == container.object.end()) {
        outcome = failure("KeyError", python_str_repr(key));
        return false;
    }
    out = &it->second;
    return true;
}

bool dict_get(const JsonValue& container, const std::string& key, const JsonValue*& out,
              AnchorOutcome& outcome) {
    if (container.kind != JsonValue::Kind::Object) {
        outcome = failure("AttributeError", std::string("'") + type_name(container) +
                                                "' object has no attribute 'get'");
        return false;
    }
    const auto it = container.object.find(key);
    out = it == container.object.end() ? nullptr : &it->second;
    return true;
}

JsonValue none_value() { return JsonValue(); }

bool finite_number(const JsonValue& value) {
    if (value.kind == JsonValue::Kind::Int) return true;
    if (value.kind == JsonValue::Kind::Double) return std::isfinite(value.number);
    return false;
}

double as_double(const JsonValue& value) {
    if (value.kind == JsonValue::Kind::Int) return static_cast<double>(value.integer);
    return value.number;
}

bool greater_than_zero(const JsonValue& value) {
    if (value.kind == JsonValue::Kind::Int) return value.integer > 0;
    if (value.kind == JsonValue::Kind::Double) return value.number > 0.0;
    return false;
}

std::size_t python_len(const JsonValue& value) {
    switch (value.kind) {
        case JsonValue::Kind::Array: return value.array.size();
        case JsonValue::Kind::Object: return value.object.size();
        case JsonValue::Kind::String: {
            std::size_t count = 0;
            for (unsigned char c : value.string) {
                if ((c & 0xC0) != 0x80) ++count;
            }
            return count;
        }
        default:
            throw std::runtime_error(std::string("object of type '") + type_name(value) +
                                     "' has no len()");
    }
}

std::string strip_lower(const std::string& text) {
    const auto is_space = [](unsigned char c) {
        return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\v' || c == '\f' ||
               (c >= 0x1c && c <= 0x1f);
    };
    std::size_t first = 0, last = text.size();
    while (first < last && is_space(static_cast<unsigned char>(text[first]))) ++first;
    while (last > first && is_space(static_cast<unsigned char>(text[last - 1]))) --last;
    std::string out;
    out.reserve(last - first);
    for (std::size_t i = first; i < last; ++i) {
        unsigned char c = static_cast<unsigned char>(text[i]);
        if (c >= 'A' && c <= 'Z') c = static_cast<unsigned char>(c - 'A' + 'a');
        out.push_back(static_cast<char>(c));
    }
    return out;
}

}  // namespace

double float32_log10_max() {
    // raw_to_exr_personal.py:993.
    return std::log10(static_cast<double>(std::numeric_limits<float>::max()));
}

AnchorOutcome anchor_from_record(const JsonValue& record, const std::string& json_name) {
    // raw_to_exr_personal.py:1001-1035.
    AnchorOutcome outcome;
    const JsonValue* frames = nullptr;
    if (!subscript(record, "frames", frames, outcome)) return outcome;
    const JsonValue* frame = nullptr;
    if (!subscript(*frames, "dmin", frame, outcome)) return outcome;
    const char channels[3] = {'R', 'G', 'B'};
    std::vector<std::string> problems;
    for (int c = 0; c < 3; ++c) {
        const std::string ch(1, channels[c]);
        const JsonValue* channel = nullptr;
        if (!subscript(*frame, ch, channel, outcome)) return outcome;
        const JsonValue* white_frac_ptr = nullptr;
        if (!dict_get(*channel, "white_frac", white_frac_ptr, outcome)) return outcome;
        const JsonValue white_frac =
            white_frac_ptr != nullptr ? *white_frac_ptr : none_value();
        const JsonValue* scale = nullptr;
        if (!subscript(record, "dmin_exr_scale", scale, outcome)) return outcome;
        const JsonValue* dmin_ptr = nullptr;
        if (!subscript(*scale, ch, dmin_ptr, outcome)) return outcome;
        const JsonValue dmin = *dmin_ptr;
        const bool good = finite_number(white_frac) && greater_than_zero(white_frac) &&
                          finite_number(dmin) && as_double(dmin) < float32_log10_max();
        if (!good) {
            problems.push_back(ch + " patch mean " + python_repr(white_frac) + " of white, Dmin " +
                               python_repr(dmin));
        }
    }
    if (!problems.empty()) {
        const JsonValue* red = nullptr;
        std::string roi_text = "None";
        std::string file_text = "None";
        if (subscript(*frame, "R", red, outcome)) {
            const JsonValue* value = nullptr;
            if (dict_get(*red, "roi_px", value, outcome)) {
                roi_text = python_str(value != nullptr ? *value : none_value());
            } else {
                return outcome;
            }
            if (dict_get(*red, "file", value, outcome)) {
                file_text = python_str(value != nullptr ? *value : none_value());
            } else {
                return outcome;
            }
        } else {
            return outcome;
        }
        std::string joined;
        for (std::size_t k = 0; k < problems.size(); ++k) {
            if (k > 0) joined += "; ";
            joined += problems[k];
        }
        return failure("SystemExit",
                       "The Dmin measurement is not a film base: " + joined + " (ROI " + roi_text +
                           " in " + file_text +
                           "). A channel with no signal in the ROI (gate edge, holder, a dark "
                           "area) cannot anchor the roll. Nothing written; any earlier run is "
                           "untouched. Re-run and select the clear base.");
    }
    Anchor anchor;
    anchor.anchor_json = json_name;
    anchor.rule = kAnchorRule;
    const JsonValue* scale = nullptr;
    if (!subscript(record, "dmin_exr_scale", scale, outcome)) return outcome;
    for (int c = 0; c < 3; ++c) {
        const JsonValue* dmin = nullptr;
        if (!subscript(*scale, std::string(1, channels[c]), dmin, outcome)) return outcome;
        anchor.dmin_exr_scale[c] = as_double(*dmin);
        anchor.gain[c] = std::pow(10.0, anchor.dmin_exr_scale[c]);
        anchor.gain_f32[c] = static_cast<float>(anchor.gain[c]);
    }
    outcome.ok = true;
    outcome.error.clear();
    outcome.error_type.clear();
    outcome.anchor = anchor;
    return outcome;
}

AnchorOutcome anchor_from_record_json(const std::string& record_json,
                                      const std::string& json_name) {
    JsonValue record;
    try {
        record = parse_json_python(record_json);
    } catch (const std::exception& exc) {
        return failure("JSONDecodeError", exc.what());
    }
    return anchor_from_record(record, json_name);
}

ConfirmWarningsResult confirm_warnings(const JsonValue& record, const std::string& answer) {
    // raw_to_exr_personal.py:1037-1047.
    ConfirmWarningsResult result;
    const JsonValue* warnings = nullptr;
    if (record.kind == JsonValue::Kind::Object) {
        const auto it = record.object.find("warnings");
        if (it != record.object.end()) warnings = &it->second;
    }
    if (warnings == nullptr || !json_truthy(*warnings)) return result;
    std::size_t count = 0;
    try {
        count = python_len(*warnings);
    } catch (const std::exception& exc) {
        result.proceed = false;
        result.error = exc.what();
        return result;
    }
    result.prompted = true;
    result.prompt = "\nThe anchor measurement carries " + std::to_string(count) +
                    " warning(s), listed above. Bake it into the roll anyway? [y/N] ";
    const std::string normalized = strip_lower(answer);
    if (normalized == "y" || normalized == "yes") {
        result.proceed = true;
        return result;
    }
    result.proceed = false;
    result.error = "Nothing written; any earlier run is untouched.";
    return result;
}

ConfirmWarningsResult confirm_warnings_json(const std::string& record_json,
                                            const std::string& answer) {
    return confirm_warnings(parse_json_python(record_json), answer);
}

void apply_anchor(const float* rgb, std::size_t pixel_count, const Anchor* anchor, float* out) {
    // raw_to_exr_personal.py:1050-1053.
    const std::size_t values = pixel_count * 3;
    if (anchor == nullptr) {
        for (std::size_t i = 0; i < values; ++i) out[i] = rgb[i];
        return;
    }
    const float gr = anchor->gain_f32[0];
    const float gg = anchor->gain_f32[1];
    const float gb = anchor->gain_f32[2];
    for (std::size_t p = 0; p < pixel_count; ++p) {
        const std::size_t base = p * 3;
        const float r = rgb[base] * gr;
        const float g = rgb[base + 1] * gg;
        const float b = rgb[base + 2] * gb;
        out[base] = r;
        out[base + 1] = g;
        out[base + 2] = b;
    }
}

AnchoredHalf anchor_to_half(const float* rgb, int height, int width, const Anchor* anchor,
                            const std::string& label) {
    // raw_to_exr_personal.py:1056-1071.
    AnchoredHalf result;
    if (height < 0 || width < 0) throw std::invalid_argument("invalid array shape");
    const std::size_t pixels = static_cast<std::size_t>(height) * static_cast<std::size_t>(width);
    const std::size_t values = pixels * 3;
    std::vector<float> anchored(values);
    if (values > 0) apply_anchor(rgb, pixels, anchor, anchored.data());
    result.half.resize(values);
    const int bad = values > 0 ? scancore::to_half(anchored.data(), values, result.half.data()) : 0;
    if (!bad) return result;
    const char channels[3] = {'R', 'G', 'B'};
    std::string detail;
    for (int c = 0; c < 3; ++c) {
        std::size_t count = 0;
        bool has_max = false;
        float max_value = 0.0f;
        for (std::size_t p = 0; p < pixels; ++p) {
            const std::size_t index = p * 3 + static_cast<std::size_t>(c);
            if ((result.half[index] & 0x7c00u) == 0x7c00u) ++count;
            const float value = anchored[index];
            if (!std::isnan(value) && (!has_max || value > max_value)) {
                has_max = true;
                max_value = value;
            }
        }
        if (count == 0) continue;
        if (!detail.empty()) detail += ", ";
        const double shown = has_max ? static_cast<double>(max_value)
                                     : std::numeric_limits<double>::quiet_NaN();
        detail += std::string(1, channels[c]) + " " + std::to_string(count) + " px (max " +
                  python_format_g4(shown) + ")";
    }
    std::string gain_text;
    if (anchor != nullptr) {
        gain_text = " at anchor gain ";
        for (int c = 0; c < 3; ++c) {
            if (c > 0) gain_text.push_back(' ');
            gain_text += channels[c];
            gain_text.push_back(' ');
            gain_text += python_format_g4(anchor->gain[c]);
        }
    }
    result.ok = false;
    result.error = "[" + label + "] pixels half float cannot hold" + gain_text + ": " + detail +
                   ". Not written.";
    return result;
}

}  // namespace scancore
