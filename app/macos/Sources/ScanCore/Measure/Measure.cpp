#include "Internal.hpp"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <limits>
#include <map>
#include <optional>
#include <set>
#include <stdexcept>
#include <string>
#include <vector>

#include "scancore/measure.hpp"

namespace scancore {

namespace {
using measure_detail::j_bool;
using measure_detail::j_double;
using measure_detail::j_find;
using measure_detail::j_int;
using measure_detail::j_number;
using measure_detail::j_str;
using measure_detail::py_float_parse;
using measure_detail::py_float_repr;
using measure_detail::py_repr_str;
using measure_detail::py_round;

bool truthy(const JsonValue& v) {
    switch (v.kind) {
        case JsonValue::Kind::Null: return false;
        case JsonValue::Kind::Bool: return v.boolean;
        case JsonValue::Kind::Int: return v.integer != 0;
        case JsonValue::Kind::Double: return v.number != 0.0;
        case JsonValue::Kind::String: return !v.string.empty();
        case JsonValue::Kind::Array: return !v.array.empty();
        case JsonValue::Kind::Object: return !v.object.empty();
    }
    return false;
}

double valid_seconds_double(double seconds, const std::string& label) {
    if (!std::isfinite(seconds) || seconds <= 0.0) {
        throw MeasureError(MeasureError::Kind::Fatal,
                           label + ": exposure " + py_float_repr(seconds) +
                               " s is not a finite positive time");
    }
    return seconds;
}

std::vector<std::string> split_char(const std::string& text, char sep) {
    std::vector<std::string> parts;
    std::size_t start = 0;
    while (true) {
        const std::size_t pos = text.find(sep, start);
        if (pos == std::string::npos) {
            parts.push_back(text.substr(start));
            break;
        }
        parts.push_back(text.substr(start, pos - start));
        start = pos + 1;
    }
    return parts;
}

double parse_seconds_spec(const std::string& spec_in) {
    const std::string spec = measure_detail::strip_ascii(spec_in);
    double seconds = 0.0;
    bool ok = true;
    if (spec.find('/') != std::string::npos) {
        const std::vector<std::string> parts = split_char(spec, '/');
        double num = 0.0, den = 0.0;
        if (parts.size() != 2 || !py_float_parse(parts[0], &num) ||
            !py_float_parse(parts[1], &den) || den == 0.0) {
            ok = false;
        } else {
            seconds = num / den;
        }
    } else {
        if (!py_float_parse(spec, &seconds)) ok = false;
    }
    if (!ok) {
        throw MeasureError(MeasureError::Kind::Fatal,
                           "exposure override " + py_repr_str(spec) +
                               " is not a time: use seconds (0.5) or a fraction (1/125)");
    }
    return valid_seconds_double(seconds, "exposure override " + py_repr_str(spec));
}

std::string upper_ascii(std::string text) {
    for (char& c : text) {
        if (c >= 'a' && c <= 'z') c = static_cast<char>(c - 'a' + 'A');
    }
    return text;
}

double json_to_float_strict(const JsonValue& v) {
    if (v.kind == JsonValue::Kind::Int) return static_cast<double>(v.integer);
    if (v.kind == JsonValue::Kind::Double) return v.number;
    if (v.kind == JsonValue::Kind::String) {
        double out = 0.0;
        if (py_float_parse(v.string, &out)) return out;
    }
    if (v.kind == JsonValue::Kind::Bool) return v.boolean ? 1.0 : 0.0;
    throw std::runtime_error("not a number");
}

std::vector<double> crop_channel(const RgbImage& image, const Box& box, int channel) {
    std::vector<double> values;
    values.reserve(static_cast<std::size_t>(box.y1 - box.y0) *
                   static_cast<std::size_t>(box.x1 - box.x0));
    for (int y = box.y0; y < box.y1; ++y) {
        for (int x = box.x0; x < box.x1; ++x) {
            const std::size_t idx =
                (static_cast<std::size_t>(y) * image.width + x) * 3 + channel;
            values.push_back(static_cast<double>(image.rgb[idx]));
        }
    }
    return values;
}

std::string today_iso() {
    const std::time_t now = std::time(nullptr);
    std::tm local{};
    localtime_r(&now, &local);
    char buf[16];
    std::strftime(buf, sizeof buf, "%Y-%m-%d", &local);
    return buf;
}

std::string parent_name_of(const std::string& path) {
    const std::size_t slash = path.rfind('/');
    if (slash == std::string::npos) return "";
    const std::string parent = path.substr(0, slash);
    return measure_detail::base_name(parent);
}

int int_from_json(const JsonValue& v) {
    switch (v.kind) {
        case JsonValue::Kind::Int: return static_cast<int>(v.integer);
        case JsonValue::Kind::Double:
            if (!std::isfinite(v.number)) {
                throw MeasureError(MeasureError::Kind::InvalidArgument,
                                   "cannot convert float " +
                                       std::string(std::isnan(v.number) ? "NaN" : "infinity") +
                                       " to integer");
            }
            return static_cast<int>(std::trunc(v.number));
        case JsonValue::Kind::Bool: return v.boolean ? 1 : 0;
        case JsonValue::Kind::String: {
            const std::string s = measure_detail::strip_ascii(v.string);
            try {
                std::size_t pos = 0;
                const long long value = std::stoll(s, &pos);
                if (pos == s.size()) return static_cast<int>(value);
            } catch (...) {
            }
            throw MeasureError(MeasureError::Kind::InvalidArgument,
                               "invalid literal for int() with base 10: " + py_repr_str(s));
        }
        default:
            throw MeasureError(MeasureError::Kind::InvalidArgument,
                               "int() argument must be a number");
    }
}

}  // namespace

std::pair<std::string, std::string> family_patches(const std::string& film_family) {
    if (film_family == "reversal") {
        return {"light-struck clear leader", "unexposed rebate / frame gap"};
    }
    if (film_family == "negative") {
        return {"unexposed rebate / frame gap, orange mask", "light-struck leader tip"};
    }
    throw MeasureError(MeasureError::Kind::InvalidArgument,
                       "unknown film family: " + film_family);
}

std::optional<double> ExposureOverride::for_channel(int ch) const {
    if (kind == Kind::None) return std::nullopt;
    if (kind == Kind::Scalar) return seconds;
    return per_channel[static_cast<std::size_t>(ch)];
}

FrameArg parse_frame_arg(const std::string& arg) {
    FrameArg out;
    if (arg.find('@') == std::string::npos) {
        out.path = arg;
        return out;
    }
    const std::size_t at = arg.rfind('@');
    out.path = arg.substr(0, at);
    const std::string spec = arg.substr(at + 1);
    if (spec.find('=') != std::string::npos) {
        out.override_value.kind = ExposureOverride::Kind::PerChannel;
        for (const std::string& part : split_char(spec, ',')) {
            const std::size_t eq = part.find('=');
            const std::string ch_raw = measure_detail::strip_ascii(
                eq == std::string::npos ? part : part.substr(0, eq));
            const std::string ch = upper_ascii(ch_raw);
            int index = -1;
            for (int c = 0; c < 3; ++c) {
                if (ch.size() == 1 && ch[0] == kChannels[c]) index = c;
            }
            if (index < 0) {
                throw MeasureError(MeasureError::Kind::InvalidArgument,
                                   arg + ": per-channel override names " + py_repr_str(ch) +
                                       ", not one of R, G, B");
            }
            const std::string value = eq == std::string::npos ? "" : part.substr(eq + 1);
            out.override_value.per_channel[static_cast<std::size_t>(index)] =
                parse_seconds_spec(value);
        }
        return out;
    }
    out.override_value.kind = ExposureOverride::Kind::Scalar;
    out.override_value.seconds = parse_seconds_spec(spec);
    return out;
}

double parse_shutter_input(const std::string& text) {
    const std::string t = measure_detail::lower_ascii(measure_detail::strip_ascii(text));
    double seconds = 0.0;
    bool ok = true;
    if (!t.empty() && t.back() == 's') {
        const std::string body = t.substr(0, t.size() - 1);
        if (!py_float_parse(body, &seconds)) ok = false;
    } else if (t.find('/') != std::string::npos) {
        const std::vector<std::string> parts = split_char(t, '/');
        double num = 0.0, den = 0.0;
        if (parts.size() != 2 || !py_float_parse(parts[0], &num) ||
            !py_float_parse(parts[1], &den) || den == 0.0) {
            ok = false;
        } else {
            seconds = num / den;
        }
    } else {
        double v = 0.0;
        if (!py_float_parse(t, &v) || v == 0.0) {
            ok = false;
        } else {
            seconds = 1.0 / v;
        }
    }
    if (!ok) {
        throw MeasureError(MeasureError::Kind::Fatal,
                           "shutter entry " + py_repr_str(t) +
                               " is not a time: use a denominator (125), a fraction (1/30) "
                               "or seconds (2s)");
    }
    return valid_seconds_double(seconds, "shutter entry " + py_repr_str(t));
}

double valid_seconds(const JsonValue& value, const std::string& label) {
    double seconds = 0.0;
    bool ok = true;
    switch (value.kind) {
        case JsonValue::Kind::Int: seconds = static_cast<double>(value.integer); break;
        case JsonValue::Kind::Double: seconds = value.number; break;
        case JsonValue::Kind::Bool: seconds = value.boolean ? 1.0 : 0.0; break;
        case JsonValue::Kind::String:
            if (!py_float_parse(value.string, &seconds)) ok = false;
            break;
        default: ok = false; break;
    }
    if (!ok) {
        throw MeasureError(MeasureError::Kind::Fatal,
                           label + ": exposure " + measure_detail::py_str(value) +
                               " is not a number");
    }
    if (!std::isfinite(seconds) || seconds <= 0.0) {
        throw MeasureError(MeasureError::Kind::Fatal,
                           label + ": exposure " + measure_detail::py_str(value) +
                               " s is not a finite positive time");
    }
    return seconds;
}

std::vector<MissingExposure> missing_exposures(const std::vector<std::string>& frame_args,
                                               const ExifProvider& exif) {
    std::vector<MissingExposure> missing;
    for (std::size_t i = 0; i < frame_args.size(); ++i) {
        const FrameArg fa = parse_frame_arg(frame_args[i]);
        if (measure_detail::has_merged_ext(fa.path)) {
            const JsonValue known = merged_frame_exposures(fa.path);
            for (int c = 0; c < 3; ++c) {
                const char ch = kChannels[c];
                const std::optional<double> ov = fa.override_value.for_channel(c);
                const JsonValue* kv = j_find(known, std::string(1, ch));
                const bool known_none = !kv || kv->kind == JsonValue::Kind::Null;
                if (!ov && known_none) {
                    missing.push_back(
                        MissingExposure{static_cast<int>(i), c, fa.path});
                }
            }
        } else if (fa.override_value.kind == ExposureOverride::Kind::None) {
            bool ok = false;
            if (exif) {
                try {
                    ok = exif(fa.path).has_value();
                } catch (...) {
                    ok = false;
                }
            }
            if (!ok) {
                missing.push_back(
                    MissingExposure{static_cast<int>(i), std::nullopt, fa.path});
            }
        }
    }
    return missing;
}

std::optional<std::vector<std::string>> ensure_exposures(
    const std::string& name, const std::optional<std::vector<std::string>>& frame_args,
    const std::function<std::optional<std::string>(const std::string& label)>& ask,
    const ExifProvider& exif) {
    if (!frame_args) return std::nullopt;
    const std::vector<MissingExposure> missing = missing_exposures(*frame_args, exif);
    if (missing.empty()) return frame_args;
    struct Answer {
        bool has_raw = false;
        double raw_seconds = 0.0;
        std::array<std::optional<double>, 3> per;
    };
    std::map<int, Answer> answers;
    for (const MissingExposure& m : missing) {
        const std::string base = measure_detail::base_name(m.path);
        std::string label = "The " + name + " frame " + base;
        if (m.channel) {
            label += ", channel " + std::string(1, kChannels[*m.channel]) + ",";
        }
        const std::optional<std::string> answer = ask ? ask(label) : std::nullopt;
        if (!answer || answer->empty()) {
            throw MeasureError(MeasureError::Kind::Fatal,
                               name + ": no shutter speed given for " + base +
                                   (m.channel ? " channel " + std::string(1, kChannels[*m.channel])
                                              : "") +
                                   " \xe2\x80\x94 aborting.");
        }
        const double seconds = parse_shutter_input(*answer);
        Answer& a = answers[m.index];
        if (!m.channel) {
            a.has_raw = true;
            a.raw_seconds = seconds;
        } else {
            a.per[static_cast<std::size_t>(*m.channel)] = seconds;
        }
    }
    std::vector<std::string> out = *frame_args;
    for (const auto& entry : answers) {
        const int i = entry.first;
        const Answer& a = entry.second;
        const FrameArg fa = parse_frame_arg((*frame_args)[static_cast<std::size_t>(i)]);
        if (a.has_raw) {
            out[static_cast<std::size_t>(i)] = fa.path + "@" + py_float_repr(a.raw_seconds);
            continue;
        }
        std::array<std::optional<double>, 3> per;
        if (fa.override_value.kind == ExposureOverride::Kind::PerChannel) {
            per = fa.override_value.per_channel;
        }
        for (int c = 0; c < 3; ++c) {
            if (a.per[static_cast<std::size_t>(c)]) {
                per[static_cast<std::size_t>(c)] = a.per[static_cast<std::size_t>(c)];
            }
        }
        std::string spec;
        for (int c = 0; c < 3; ++c) {
            if (!per[static_cast<std::size_t>(c)]) continue;
            if (!spec.empty()) spec += ",";
            spec += std::string(1, kChannels[c]) + "=" +
                    py_float_repr(*per[static_cast<std::size_t>(c)]);
        }
        out[static_cast<std::size_t>(i)] = fa.path + "@" + spec;
    }
    return out;
}

JsonValue measure_frame(const std::vector<std::string>& args, const RoiSpec& roi,
                        const std::vector<RawFrameInput>& raws) {
    JsonValue result;
    result.kind = JsonValue::Kind::Object;
    if (args.size() == 1) {
        const FrameArg fa = parse_frame_arg(args[0]);
        if (!measure_detail::has_merged_ext(fa.path)) {
            throw MeasureError(MeasureError::Kind::Fatal,
                               measure_detail::base_name(fa.path) +
                                   ": single-file frame must be a merged EXR or TIFF (raw "
                                   "frames come as 3 files in R,G,B order)");
        }
        MergedArrays arrays = read_merged_arrays(fa.path);
        const RgbImage& image = arrays.image;
        const Box box = resolve_roi(image.height, image.width, roi);
        const JsonValue* foreign_flag = j_find(arrays.meta, "foreign");
        const bool foreign = foreign_flag && truthy(*foreign_flag);
        const JsonValue* meta_exp = j_find(arrays.meta, "exposure_s");
        const JsonValue* meta_iso = j_find(arrays.meta, "iso");
        const std::string base = measure_detail::base_name(fa.path);
        for (int c = 0; c < 3; ++c) {
            const std::string ch(1, kChannels[c]);
            const std::optional<double> ov = fa.override_value.for_channel(c);
            double exposure = 0.0;
            if (ov) {
                exposure = *ov;
            } else {
                const JsonValue* value =
                    (meta_exp && meta_exp->kind == JsonValue::Kind::Object)
                        ? j_find(*meta_exp, ch)
                        : nullptr;
                if (!value || value->kind == JsonValue::Kind::Null) {
                    throw MeasureError(
                        MeasureError::Kind::Fatal,
                        base + ": no exposure for channel " + ch + " in metadata \xe2\x80\x94 "
                               "override with '" + fa.path + "@1/125' or, per channel, '" +
                               fa.path + "@" + ch + "=1/125'");
                }
                exposure = valid_seconds(*value, base + " metadata, channel " + ch);
            }
            const JsonValue* iso_value =
                (meta_iso && meta_iso->kind == JsonValue::Kind::Object)
                    ? j_find(*meta_iso, ch)
                    : nullptr;
            const std::vector<double> values = crop_channel(image, box, c);
            const RobustStats stats = robust_stats(values, base + " channel " + ch);
            JsonValue entry;
            entry.kind = JsonValue::Kind::Object;
            entry.object["rate"] = j_double(stats.mean / exposure);
            entry.object["mean_adu"] = j_double(stats.mean);
            entry.object["std_adu"] = j_double(stats.std);
            entry.object["n_pixels"] = j_int(stats.n);
            entry.object["exposure_s"] = j_double(exposure);
            entry.object["iso"] = iso_value ? *iso_value : JsonValue();
            entry.object["white_frac"] = j_double(stats.mean);
            entry.object["adu_unit"] = j_str("fraction of white level");
            entry.object["file"] = j_str(base);
            entry.object["source"] =
                j_str(foreign ? "foreign_merged_frame" : "merged_frame");
            if (foreign) {
                entry.object["flat_field_applied"] = JsonValue();
            } else {
                const JsonValue* ff = j_find(arrays.meta, "flat_field_applied");
                entry.object["flat_field_applied"] = j_bool(ff && truthy(*ff));
            }
            JsonValue roi_px;
            roi_px.kind = JsonValue::Kind::Array;
            for (int v : box.to_array()) roi_px.array.push_back(j_int(v));
            entry.object["roi_px"] = std::move(roi_px);
            entry.object["bimodal"] = j_bool(bimodality(values));
            result.object[ch] = std::move(entry);
        }
        return result;
    }
    if (raws.size() < args.size() || args.size() != 3) {
        throw MeasureError(MeasureError::Kind::InvalidArgument,
                           "raw frame sets need three frame arguments and decoded captures");
    }
    for (int c = 0; c < 3; ++c) {
        const std::string ch(1, kChannels[c]);
        const FrameArg fa = parse_frame_arg(args[static_cast<std::size_t>(c)]);
        const RawFrameInput& raw = raws[static_cast<std::size_t>(c)];
        if (!raw.arrays) {
            throw MeasureError(MeasureError::Kind::InvalidArgument,
                               "raw capture arrays are required for " + fa.path);
        }
        const std::string base = measure_detail::base_name(fa.path);
        const std::optional<double> ov = fa.override_value.for_channel(c);
        double exposure = 0.0;
        if (ov) {
            exposure = *ov;
        } else if (raw.exif.exposure_s) {
            exposure = *raw.exif.exposure_s;
        } else {
            throw MeasureError(MeasureError::Kind::InvalidArgument,
                               "No ExposureTime in EXIF of " + fa.path + "; override with '" +
                                   fa.path + "@1/125' syntax");
        }
        JsonValue iso;
        if (raw.exif.iso) iso = j_double(*raw.exif.iso);
        const LinearPlanes planes = load_linear_planes(*raw.arrays, roi);
        const auto ch_it = planes.planes.find(kChannels[c]);
        if (ch_it == planes.planes.end()) {
            throw MeasureError(MeasureError::Kind::Fatal,
                               base + " plane " + ch + " is missing");
        }
        const std::vector<double>& values = ch_it->second;
        const RobustStats stats = robust_stats(values, base + " plane " + ch);
        JsonValue response;
        response.kind = JsonValue::Kind::Object;
        for (int cam = 0; cam < 3; ++cam) {
            const char letter = kChannels[cam];
            const auto it = planes.planes.find(letter);
            if (it == planes.planes.end()) continue;
            const RobustStats cam_stats =
                robust_stats(it->second, base + " plane " + std::string(1, letter));
            const double span = planes.spans.at(letter);
            const double rate = cam_stats.mean / span / exposure;
            response.object[std::string(1, letter)] = j_double(py_round(rate, 6));
        }
        const double white_frac = stats.mean / planes.spans.at(kChannels[c]);
        JsonValue entry;
        entry.kind = JsonValue::Kind::Object;
        entry.object["rate"] = j_double(white_frac / exposure);
        entry.object["mean_adu"] = j_double(stats.mean);
        entry.object["std_adu"] = j_double(stats.std);
        entry.object["n_pixels"] = j_int(stats.n);
        entry.object["exposure_s"] = j_double(exposure);
        entry.object["iso"] = iso;
        entry.object["white_frac"] = j_double(white_frac);
        entry.object["adu_unit"] = j_str("ADU");
        entry.object["file"] = j_str(base);
        entry.object["source"] = j_str("raw");
        JsonValue roi_px;
        roi_px.kind = JsonValue::Kind::Array;
        for (int v : planes.box.to_array()) roi_px.array.push_back(j_int(v));
        entry.object["roi_px"] = std::move(roi_px);
        entry.object["bimodal"] = j_bool(bimodality(values));
        entry.object["cfa_response"] = std::move(response);
        result.object[ch] = std::move(entry);
    }
    return result;
}

JsonValue crosstalk_matrix(const JsonValue& frame) {
    if (frame.kind != JsonValue::Kind::Object) return JsonValue();
    std::array<const JsonValue*, 3> responses{nullptr, nullptr, nullptr};
    for (int c = 0; c < 3; ++c) {
        const JsonValue* ch = j_find(frame, std::string(1, kChannels[c]));
        if (!ch || ch->kind != JsonValue::Kind::Object) return JsonValue();
        const JsonValue* resp = j_find(*ch, "cfa_response");
        if (!resp || !truthy(*resp) || resp->kind != JsonValue::Kind::Object) {
            return JsonValue();
        }
        responses[static_cast<std::size_t>(c)] = resp;
    }
    JsonValue rows;
    rows.kind = JsonValue::Kind::Object;
    for (int led = 0; led < 3; ++led) {
        const JsonValue& resp = *responses[static_cast<std::size_t>(led)];
        const JsonValue* diag_v = j_find(resp, std::string(1, kChannels[led]));
        if (!diag_v || !truthy(*diag_v)) return JsonValue();
        const double diag = j_number(*diag_v);
        if (diag <= 0.0) return JsonValue();
        JsonValue row;
        row.kind = JsonValue::Kind::Object;
        for (int cam = 0; cam < 3; ++cam) {
            const JsonValue* v = j_find(resp, std::string(1, kChannels[cam]));
            const double value = v && v->kind != JsonValue::Kind::Null ? j_number(*v) : 0.0;
            row.object[std::string(1, kChannels[cam])] = j_double(py_round(value / diag, 6));
        }
        rows.object[std::string(1, kChannels[led])] = std::move(row);
    }
    return rows;
}

JsonValue density(const JsonValue& frame, const JsonValue& reference,
                  const std::string& reference_name) {
    JsonValue out;
    out.kind = JsonValue::Kind::Object;
    for (int c = 0; c < 3; ++c) {
        const std::string ch(1, kChannels[c]);
        const JsonValue* f_ch = j_find(frame, ch);
        const JsonValue* r_ch = j_find(reference, ch);
        const JsonValue* r_rate = r_ch ? j_find(*r_ch, "rate") : nullptr;
        const JsonValue* f_rate = f_ch ? j_find(*f_ch, "rate") : nullptr;
        if (!r_rate || !f_rate) throw std::runtime_error("frame record is missing a rate");
        const double ref = j_number(*r_rate);
        if (!(ref > 0.0)) {
            throw MeasureError(
                MeasureError::Kind::Fatal,
                reference_name + " rate for channel " + ch + " is " + py_float_repr(ref) +
                    ", not positive: the reference frame carries no signal on that channel. "
                    "Reshoot the " +
                    reference_name + " set.");
        }
        const double value = j_number(*f_rate);
        out.object[ch] = j_double(-std::log10(std::max(value, 1e-30) / ref));
    }
    return out;
}

JsonValue density_exr_scale(const JsonValue& frame) {
    JsonValue out;
    out.kind = JsonValue::Kind::Object;
    for (int c = 0; c < 3; ++c) {
        const std::string ch(1, kChannels[c]);
        const JsonValue* f_ch = j_find(frame, ch);
        const JsonValue* wf = f_ch ? j_find(*f_ch, "white_frac") : nullptr;
        if (!wf) throw std::runtime_error("frame record is missing white_frac");
        out.object[ch] = j_double(-std::log10(std::max(j_number(*wf), 1e-30)));
    }
    return out;
}

JsonValue patch_snr(const JsonValue& frame) {
    JsonValue out;
    out.kind = JsonValue::Kind::Object;
    for (int c = 0; c < 3; ++c) {
        const std::string ch(1, kChannels[c]);
        const JsonValue* f_ch = j_find(frame, ch);
        if (!f_ch) throw std::runtime_error("frame record is missing a channel");
        const double mean = j_number(*j_find(*f_ch, "mean_adu"));
        const double std_dev = j_number(*j_find(*f_ch, "std_adu"));
        const double n = j_number(*j_find(*f_ch, "n_pixels"));
        const double per_pixel =
            std_dev > 0.0 ? mean / std_dev : std::numeric_limits<double>::infinity();
        JsonValue entry;
        entry.kind = JsonValue::Kind::Object;
        entry.object["per_pixel"] = j_double(py_round(per_pixel, 3));
        entry.object["patch_mean"] =
            j_double(py_round(per_pixel * std::sqrt(n), 1));
        out.object[ch] = std::move(entry);
    }
    return out;
}

void require_one_input_kind(
    const std::vector<std::pair<std::string, std::optional<std::vector<std::string>>>>&
        frame_sets) {
    std::vector<std::pair<std::string, std::string>> kinds;
    for (const auto& entry : frame_sets) {
        if (!entry.second) continue;
        kinds.emplace_back(entry.first, entry.second->size() == 1 ? "merged" : "raw");
    }
    std::set<std::string> unique;
    for (const auto& k : kinds) unique.insert(k.second);
    if (unique.size() > 1) {
        std::string detail;
        for (std::size_t i = 0; i < kinds.size(); ++i) {
            if (i) detail += ", ";
            detail += kinds[i].first + ": " + kinds[i].second;
        }
        throw MeasureError(
            MeasureError::Kind::Fatal,
            "Frame sets mix raw captures and merged frames (" + detail +
                "). Measure the whole set from raws, or the whole set from the "
                "converter's EXRs.");
    }
}

std::map<std::string, Box> validate_rois(
    const JsonValue& answer,
    const std::vector<std::pair<std::string, std::pair<int, int>>>& sizes) {
    if (answer.kind != JsonValue::Kind::Object) {
        throw MeasureError(
            MeasureError::Kind::InvalidArgument,
            "ROIs must be an object mapping frame name to [x0, y0, x1, y1]");
    }
    std::map<std::string, Box> resolved;
    std::vector<std::string> problems;
    for (const auto& entry : sizes) {
        const std::string& name = entry.first;
        const int height = entry.second.first;
        const int width = entry.second.second;
        const JsonValue* boxv = j_find(answer, name);
        if (!boxv) {
            problems.push_back(name + ": no ROI given");
            continue;
        }
        try {
            std::vector<JsonValue> items;
            if (boxv->kind == JsonValue::Kind::Array) {
                items = boxv->array;
            } else if (boxv->kind == JsonValue::Kind::String) {
                for (char c : boxv->string) {
                    JsonValue ch;
                    ch.kind = JsonValue::Kind::String;
                    ch.string = std::string(1, c);
                    items.push_back(ch);
                }
            } else if (boxv->kind == JsonValue::Kind::Object) {
                for (const auto& kv : boxv->object) {
                    JsonValue ch;
                    ch.kind = JsonValue::Kind::String;
                    ch.string = kv.first;
                    items.push_back(ch);
                }
            } else {
                throw MeasureError(MeasureError::Kind::InvalidArgument,
                                   "ROI must be a list of four values");
            }
            std::vector<double> ints;
            ints.reserve(items.size());
            for (const JsonValue& item : items) {
                ints.push_back(static_cast<double>(int_from_json(item)));
            }
            if (ints.size() < 4) {
                throw MeasureError(MeasureError::Kind::InvalidArgument,
                                   "not enough values to unpack (expected 4, got " +
                                       std::to_string(ints.size()) + ")");
            }
            if (ints.size() > 4) {
                throw MeasureError(MeasureError::Kind::InvalidArgument,
                                   "too many values to unpack (expected 4)");
            }
            resolved[name] = resolve_roi(
                height, width, RoiSpec::from_box(ints[0], ints[1], ints[2], ints[3]));
        } catch (const std::exception& e) {
            problems.push_back(name + ": " + e.what());
        }
    }
    if (!problems.empty()) {
        std::string joined;
        for (std::size_t i = 0; i < problems.size(); ++i) {
            if (i) joined += "; ";
            joined += problems[i];
        }
        throw MeasureError(MeasureError::Kind::InvalidArgument, joined);
    }
    return resolved;
}

PreparedFrame inspect_merged_frame(const std::string& path) {
    MergedArrays arrays = read_merged_arrays(path);
    PreparedFrame out;
    out.path = path;
    out.height = arrays.image.height;
    out.width = arrays.image.width;
    for (const MissingExposure& m : missing_exposures({path})) {
        if (m.channel) out.missing.emplace_back(1, kChannels[*m.channel]);
    }
    return out;
}

JsonValue run_extraction(const ExtractionInput& input) {
    using namespace measure_detail;
    const bool has_plain = input.plain.present && !input.plain.args.empty();
    const bool has_dmax = input.dmax.present && !input.dmax.args.empty();
    std::vector<std::pair<std::string, std::optional<std::vector<std::string>>>> kinds;
    kinds.emplace_back("plain", input.plain.present
                                   ? std::optional<std::vector<std::string>>(input.plain.args)
                                   : std::nullopt);
    kinds.emplace_back("dmin", input.dmin.args);
    kinds.emplace_back("dmax", input.dmax.present
                                   ? std::optional<std::vector<std::string>>(input.dmax.args)
                                   : std::nullopt);
    require_one_input_kind(kinds);

    auto roi_for = [&](const std::string& name) {
        const auto it = input.rois.find(name);
        return it == input.rois.end() ? RoiSpec::none() : it->second;
    };

    std::vector<std::pair<std::string, RawFrameInput>> raw_by_path;
    auto collect_raw = [&](const FrameSetInput& set) {
        for (std::size_t i = 0; i < set.args.size(); ++i) {
            if (has_merged_ext(parse_frame_arg(set.args[i]).path)) continue;
            if (i < set.raw.size()) {
                raw_by_path.emplace_back(parse_frame_arg(set.args[i]).path, set.raw[i]);
            }
        }
    };
    if (has_plain) collect_raw(input.plain);
    collect_raw(input.dmin);
    if (has_dmax) collect_raw(input.dmax);

    std::vector<std::string> all_paths;
    auto add_paths = [&](const std::vector<std::string>& args) {
        for (const std::string& a : args) all_paths.push_back(parse_frame_arg(a).path);
    };
    if (has_plain) add_paths(input.plain.args);
    add_paths(input.dmin.args);
    if (has_dmax) add_paths(input.dmax.args);

    // exif_consistency
    struct TagEntry {
        std::string key_path;
        std::optional<int> channel;
        double value = 0.0;
    };
    std::vector<TagEntry> tags;
    auto add_tag = [&](const std::string& path, std::optional<int> ch, double value) {
        const std::string key = resolve_path(path);
        for (TagEntry& t : tags) {
            if (t.key_path == key && t.channel == ch) {
                t.value = value;
                return;
            }
        }
        tags.push_back(TagEntry{key, ch, value});
    };
    for (const std::string& path : all_paths) {
        if (has_merged_ext(path)) {
            const JsonValue meta = merged_frame_meta(path);
            const JsonValue* f_numbers = j_find(meta, "f_number");
            if (!f_numbers || f_numbers->kind != JsonValue::Kind::Object) continue;
            for (int c = 0; c < 3; ++c) {
                const std::string ch(1, kChannels[c]);
                const JsonValue* v = j_find(*f_numbers, ch);
                if (!v || v->kind == JsonValue::Kind::Null) continue;
                try {
                    add_tag(path, c, json_to_float_strict(*v));
                } catch (...) {
                }
            }
        } else {
            for (const auto& raw : raw_by_path) {
                if (raw.first != path) continue;
                if (raw.second.exif.f_number) {
                    add_tag(path, std::nullopt, *raw.second.exif.f_number);
                }
            }
        }
    }
    bool aperture_differs = false;
    if (!tags.empty()) {
        const double first = py_round(tags.front().value, 2);
        for (const TagEntry& t : tags) {
            if (py_round(t.value, 2) != first) aperture_differs = true;
        }
    }
    if (aperture_differs) {
        std::string detail;
        for (std::size_t i = 0; i < tags.size(); ++i) {
            if (i) detail += "; ";
            const TagEntry& t = tags[i];
            detail += parent_name_of(t.key_path) + "/" + base_name(t.key_path);
            if (t.channel) {
                detail += " (" + std::string(1, kChannels[*t.channel]) + " capture)";
            }
            detail += ": f/" + py_format_g(t.value);
        }
        throw MeasureError(MeasureError::Kind::Fatal,
                           "Aperture differs across frames \xe2\x80\x94 normalization is "
                           "invalid. " +
                               detail);
    }

    std::optional<JsonValue> plain_frame;
    if (has_plain) {
        plain_frame = measure_frame(input.plain.args, roi_for("plain"), input.plain.raw);
    }
    const JsonValue dmin_frame = measure_frame(input.dmin.args, roi_for("dmin"), input.dmin.raw);

    JsonValue record;
    record.kind = JsonValue::Kind::Object;
    record.object["roll_id"] = j_str(input.roll_id);
    record.object["measured"] = j_str(today_iso());
    record.object["mode"] = j_str("narrowband");
    record.object["film_family"] = j_str(input.film_family);
    record.object["density_convention"] = j_str(
        plain_frame
            ? "scanner-space density relative to plain light (clear gate = 0.0)"
            : "no plain-light set: densities relative to the sensor white level "
              "(dmin_exr_scale) and to the Dmin frame (dmax_above_base) only");
    {
        const JsonValue scale = density_exr_scale(dmin_frame);
        JsonValue rounded;
        rounded.kind = JsonValue::Kind::Object;
        for (int c = 0; c < 3; ++c) {
            const std::string ch(1, kChannels[c]);
            rounded.object[ch] = j_double(py_round(j_number(*j_find(scale, ch)), 4));
        }
        record.object["dmin_exr_scale"] = std::move(rounded);
    }
    record.object["dmin_exr_scale_note"] = j_str(
        "density vs sensor white level, matching raw_to_exr normalization, measured on the "
        "unanchored Dmin frame. Baked into every EXR of this roll (x 10^dmin_exr_scale per "
        "channel, film base = 1.0), so re-measuring a baked frame reads about 0. Valid only "
        "if the dmin frame was shot at the roll's per-channel exposure and at the same ISO");

    std::vector<std::pair<std::string, JsonValue>> frames_list;
    frames_list.emplace_back("dmin", dmin_frame);

    if (plain_frame) {
        const JsonValue dmin_density = density(dmin_frame, *plain_frame);
        JsonValue rounded;
        rounded.kind = JsonValue::Kind::Object;
        for (int c = 0; c < 3; ++c) {
            const std::string ch(1, kChannels[c]);
            rounded.object[ch] = j_double(py_round(j_number(*j_find(dmin_density, ch)), 4));
        }
        record.object["dmin"] = std::move(rounded);
        frames_list.emplace_back("plain", *plain_frame);
        record.object["flat_field_note"] = j_str(
            "plain-frame per-pixel std includes shot noise AND field nonuniformity; see "
            "std_adu/mean_adu per channel");
        const JsonValue xtalk = crosstalk_matrix(*plain_frame);
        if (xtalk.kind == JsonValue::Kind::Object && !xtalk.object.empty()) {
            record.object["led_crosstalk"] = xtalk;
            record.object["led_crosstalk_note"] = j_str(
                "MEASURED on the plain-light frames (no film in the gate), so this is the "
                "rig's own LED->CFA leak. Row = LED, column = camera channel, rows scaled "
                "to a 1.0 diagonal. Nothing consumes this yet; it exists so the engines' "
                "COMPUTED crosstalk (LED_SPD x camera_SSF) can be checked against a "
                "measurement. Only available from 3-raw frame sets.");
        }
    }

    std::vector<std::string> warnings;
    if (has_dmax) {
        const JsonValue dmax_frame =
            measure_frame(input.dmax.args, roi_for("dmax"), input.dmax.raw);
        if (plain_frame) {
            const JsonValue dmax_density = density(dmax_frame, *plain_frame);
            JsonValue rounded;
            rounded.kind = JsonValue::Kind::Object;
            for (int c = 0; c < 3; ++c) {
                const std::string ch(1, kChannels[c]);
                rounded.object[ch] =
                    j_double(py_round(j_number(*j_find(dmax_density, ch)), 4));
            }
            record.object["dmax"] = std::move(rounded);
        }
        const JsonValue above = density(dmax_frame, dmin_frame, "Dmin");
        JsonValue rounded_above;
        rounded_above.kind = JsonValue::Kind::Object;
        for (int c = 0; c < 3; ++c) {
            const std::string ch(1, kChannels[c]);
            rounded_above.object[ch] = j_double(py_round(j_number(*j_find(above, ch)), 4));
        }
        record.object["dmax_above_base"] = std::move(rounded_above);
        record.object["dmax_snr"] = patch_snr(dmax_frame);
        frames_list.emplace_back("dmax", dmax_frame);
        record.object["dmax_black_handling"] =
            j_str("vendor black level (dark-frame subtraction removed 2026-07-18)");
        for (int c = 0; c < 3; ++c) {
            const std::string ch(1, kChannels[c]);
            const JsonValue* chan = j_find(dmax_frame, ch);
            const double mean = j_number(*j_find(*chan, "mean_adu"));
            const double std_dev = j_number(*j_find(*chan, "std_adu"));
            const double n = j_number(*j_find(*chan, "n_pixels"));
            if (mean < 3.0 * std_dev / std::sqrt(n)) {
                warnings.push_back("Dmax channel " + ch +
                                   ": patch mean is not significant vs noise (< 3 sigma of "
                                   "the mean) \xe2\x80\x94 treat this Dmax as a lower bound "
                                   "only");
            }
        }
    }

    // iso_drift_warnings over the frame set in insertion order.
    {
        struct Seen {
            double iso;
            std::vector<std::string> where;
        };
        std::vector<Seen> seen;
        for (const auto& frame : frames_list) {
            for (int c = 0; c < 3; ++c) {
                const std::string ch(1, kChannels[c]);
                const JsonValue* chan = j_find(frame.second, ch);
                const JsonValue* iso = chan ? j_find(*chan, "iso") : nullptr;
                if (!iso || iso->kind == JsonValue::Kind::Null) continue;
                double value = 0.0;
                try {
                    value = json_to_float_strict(*iso);
                } catch (...) {
                    continue;
                }
                bool found = false;
                for (Seen& s : seen) {
                    if (s.iso == value) {
                        s.where.push_back(frame.first + "/" + ch);
                        found = true;
                        break;
                    }
                }
                if (!found) seen.push_back(Seen{value, {frame.first + "/" + ch}});
            }
        }
        if (seen.size() >= 2) {
            std::sort(seen.begin(), seen.end(),
                      [](const Seen& a, const Seen& b) { return a.iso < b.iso; });
            std::string detail;
            for (std::size_t i = 0; i < seen.size(); ++i) {
                if (i) detail += "; ";
                detail += "ISO " + std::to_string(static_cast<long long>(std::trunc(seen[i].iso))) +
                          ": ";
                for (std::size_t j = 0; j < seen[i].where.size(); ++j) {
                    if (j) detail += ", ";
                    detail += seen[i].where[j];
                }
            }
            warnings.push_back(
                "ISO differs across the frame set \xe2\x80\x94 sensor gain no longer cancels in "
                "the density ratio and these densities are biased by log10 of the gain "
                "ratio. Reshoot at one ISO. " +
                detail);
        }
    }

    for (const auto& frame : frames_list) {
        const JsonValue* r_chan = j_find(frame.second, "R");
        const JsonValue* source = r_chan ? j_find(*r_chan, "source") : nullptr;
        if (source && source->kind == JsonValue::Kind::String &&
            source->string == "foreign_merged_frame") {
            const JsonValue* file = j_find(*r_chan, "file");
            warnings.push_back(
                frame.first + " frame " +
                (file && file->kind == JsonValue::Kind::String ? file->string : "") +
                " carries no capture metadata (not written by raw_to_exr / mono_to_exr): "
                "exposure was supplied by the operator, ISO and flat-field state are "
                "unknown, and its EXR-scale densities are relative to the file's own unit "
                "white \xe2\x80\x94 valid for grading files of the same normalisation, not "
                "for datasheet comparison");
        }
    }

    for (const auto& frame : frames_list) {
        for (int c = 0; c < 3; ++c) {
            const std::string ch(1, kChannels[c]);
            const JsonValue* chan = j_find(frame.second, ch);
            const JsonValue* bim = chan ? j_find(*chan, "bimodal") : nullptr;
            if (bim && truthy(*bim)) {
                warnings.push_back(
                    frame.first + " channel " + ch +
                    ": ROI pixel distribution is bimodal \xe2\x80\x94 a second population "
                    "(film box / gate edge / holder?) is inside the ROI; reselect a cleaner "
                    "region");
            }
        }
    }

    JsonValue frames_json;
    frames_json.kind = JsonValue::Kind::Object;
    for (const auto& frame : frames_list) frames_json.object[frame.first] = frame.second;
    record.object["frames"] = std::move(frames_json);
    if (!warnings.empty()) {
        JsonValue arr;
        arr.kind = JsonValue::Kind::Array;
        for (const std::string& w : warnings) arr.array.push_back(j_str(w));
        record.object["warnings"] = std::move(arr);
    }

    if (!input.out_path.empty()) {
        const std::size_t slash = input.out_path.rfind('/');
        if (slash != std::string::npos && slash > 0) {
            std::error_code ec;
            std::filesystem::create_directories(input.out_path.substr(0, slash), ec);
        }
        std::ofstream out(input.out_path, std::ios::binary);
        if (!out) throw IoError("cannot write " + input.out_path);
        out << dump_json_python(record, 1);
    }
    return record;
}

}  // namespace scancore
