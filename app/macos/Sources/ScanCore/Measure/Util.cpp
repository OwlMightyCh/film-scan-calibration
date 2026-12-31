#include "Internal.hpp"

#include <algorithm>
#include <charconv>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <limits>
#include <sstream>

#include "scancore/measure.hpp"

namespace scancore {

MeasureError::MeasureError(Kind kind, const std::string& message)
    : std::runtime_error(message), kind_(kind) {}

namespace measure_detail {

double py_round(double x, int ndigits) {
    if (!std::isfinite(x)) return x;
    const int size = std::snprintf(nullptr, 0, "%.*f", ndigits, x);
    if (size < 0) return x;
    std::vector<char> buf(static_cast<std::size_t>(size) + 1);
    std::snprintf(buf.data(), buf.size(), "%.*f", ndigits, x);
    return std::strtod(buf.data(), nullptr);
}

std::int64_t py_round_int(double x) {
    // Python round(float) without ndigits: ties to even.
    if (!std::isfinite(x)) {
        throw MeasureError(MeasureError::Kind::InvalidArgument,
                           "cannot convert float value to integer");
    }
    if (x >= 9.2233720368547758e18 || x <= -9.2233720368547758e18) {
        throw MeasureError(MeasureError::Kind::InvalidArgument,
                           "cannot convert float value to integer");
    }
    return static_cast<std::int64_t>(std::nearbyint(x));
}

std::string py_float_repr(double x) {
    if (std::isnan(x)) return "nan";
    if (std::isinf(x)) return x < 0 ? "-inf" : "inf";
    if (x == 0.0) return std::signbit(x) ? "-0.0" : "0.0";
    char buf[64];
    const auto result = std::to_chars(buf, buf + sizeof buf, x, std::chars_format::scientific);
    std::string sci(buf, result.ptr);
    bool negative = false;
    std::size_t pos = 0;
    if (sci[pos] == '-') {
        negative = true;
        ++pos;
    }
    const std::size_t epos = sci.find('e');
    const std::string mantissa = sci.substr(pos, epos - pos);
    const int exponent = std::atoi(sci.c_str() + epos + 1);
    std::string digits;
    for (char c : mantissa) {
        if (c != '.') digits.push_back(c);
    }
    std::string out = negative ? "-" : "";
    if (exponent < -4 || exponent >= 16) {
        out += digits.substr(0, 1);
        if (digits.size() > 1) {
            out += "." + digits.substr(1);
        }
        out += "e";
        out += exponent < 0 ? "-" : "+";
        int mag = exponent < 0 ? -exponent : exponent;
        if (mag < 10) out += "0";
        out += std::to_string(mag);
    } else if (exponent >= 0) {
        std::string intpart = digits.substr(0, std::min<std::size_t>(digits.size(),
                                                                     static_cast<std::size_t>(exponent) + 1));
        while (intpart.size() < static_cast<std::size_t>(exponent) + 1) intpart.push_back('0');
        std::string frac = digits.size() > static_cast<std::size_t>(exponent) + 1
                               ? digits.substr(static_cast<std::size_t>(exponent) + 1)
                               : "0";
        out += intpart + "." + frac;
    } else {
        out += "0.";
        out.append(static_cast<std::size_t>(-exponent - 1), '0');
        out += digits;
    }
    return out;
}

std::string py_str(const JsonValue& value) {
    switch (value.kind) {
        case JsonValue::Kind::Null: return "None";
        case JsonValue::Kind::Bool: return value.boolean ? "True" : "False";
        case JsonValue::Kind::Int: return std::to_string(value.integer);
        case JsonValue::Kind::Double: return py_float_repr(value.number);
        case JsonValue::Kind::String: return py_repr_str(value.string);
        case JsonValue::Kind::Array: return "[...]";
        case JsonValue::Kind::Object: return "{...}";
    }
    return "";
}

bool py_float_parse(const std::string& raw, double* out) {
    const std::string text = strip_ascii(raw);
    if (text.empty()) return false;
    std::string clean;
    clean.reserve(text.size());
    for (std::size_t i = 0; i < text.size(); ++i) {
        const char c = text[i];
        if (c == '_') {
            const bool before = i > 0 && text[i - 1] >= '0' && text[i - 1] <= '9';
            const bool after = i + 1 < text.size() && text[i + 1] >= '0' && text[i + 1] <= '9';
            if (!before || !after) return false;
            continue;
        }
        clean.push_back(c);
    }
    std::size_t pos = 0;
    if (clean[pos] == '+' || clean[pos] == '-') ++pos;
    if (pos >= clean.size()) return false;
    const std::string rest = lower_ascii(clean.substr(pos));
    if (rest == "inf" || rest == "infinity" || rest == "nan") {
        char* end = nullptr;
        *out = std::strtod(clean.c_str(), &end);
        return end && *end == '\0';
    }
    std::size_t digits = 0;
    while (pos < clean.size() && clean[pos] >= '0' && clean[pos] <= '9') {
        ++pos;
        ++digits;
    }
    if (pos < clean.size() && clean[pos] == '.') {
        ++pos;
        while (pos < clean.size() && clean[pos] >= '0' && clean[pos] <= '9') {
            ++pos;
            ++digits;
        }
    }
    if (digits == 0) return false;
    if (pos < clean.size() && (clean[pos] == 'e' || clean[pos] == 'E')) {
        ++pos;
        if (pos < clean.size() && (clean[pos] == '+' || clean[pos] == '-')) ++pos;
        std::size_t exp_digits = 0;
        while (pos < clean.size() && clean[pos] >= '0' && clean[pos] <= '9') {
            ++pos;
            ++exp_digits;
        }
        if (exp_digits == 0) return false;
    }
    if (pos != clean.size()) return false;
    char* end = nullptr;
    *out = std::strtod(clean.c_str(), &end);
    return end && *end == '\0';
}

std::string py_repr_str(const std::string& text) {
    const bool has_single = text.find('\'') != std::string::npos;
    const bool has_double = text.find('"') != std::string::npos;
    const char quote = (has_single && !has_double) ? '"' : '\'';
    std::string out(1, quote);
    for (unsigned char c : text) {
        switch (c) {
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c == static_cast<unsigned char>(quote)) {
                    out += "\\";
                    out.push_back(static_cast<char>(c));
                } else if (c < 0x20 || c == 0x7f) {
                    char buf[8];
                    std::snprintf(buf, sizeof buf, "\\x%02x", c);
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(c));
                }
        }
    }
    out.push_back(quote);
    return out;
}

std::string py_format_g(double x) {
    char buf[64];
    std::snprintf(buf, sizeof buf, "%g", x);
    return buf;
}

double pairwise_sum(const double* values, std::size_t count) {
    if (count < 8) {
        double res = 0.0;
        for (std::size_t i = 0; i < count; ++i) res += values[i];
        return res;
    }
    if (count <= 128) {
        double r[8] = {0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0};
        std::size_t i = 0;
        for (; i < count - 7; i += 8) {
            r[0] += values[i];
            r[1] += values[i + 1];
            r[2] += values[i + 2];
            r[3] += values[i + 3];
            r[4] += values[i + 4];
            r[5] += values[i + 5];
            r[6] += values[i + 6];
            r[7] += values[i + 7];
        }
        double res = ((r[0] + r[1]) + (r[2] + r[3])) + ((r[4] + r[5]) + (r[6] + r[7]));
        for (; i < count; ++i) res += values[i];
        return res;
    }
    std::size_t n2 = count / 2;
    n2 -= n2 % 8;
    return pairwise_sum(values, n2) + pairwise_sum(values + n2, count - n2);
}

double np_mean(const std::vector<double>& values) {
    if (values.empty()) return std::numeric_limits<double>::quiet_NaN();
    return pairwise_sum(values.data(), values.size()) / static_cast<double>(values.size());
}

double np_std(const std::vector<double>& values, int ddof) {
    if (values.empty()) return std::numeric_limits<double>::quiet_NaN();
    const double mean = np_mean(values);
    std::vector<double> sq(values.size());
    for (std::size_t i = 0; i < values.size(); ++i) {
        const double d = values[i] - mean;
        sq[i] = d * d;
    }
    const double denom = static_cast<double>(static_cast<std::ptrdiff_t>(values.size()) - ddof);
    return std::sqrt(pairwise_sum(sq.data(), sq.size()) / denom);
}

double np_percentile_sorted(const std::vector<double>& sorted, double q) {
    const std::size_t n = sorted.size();
    if (n == 0) return std::numeric_limits<double>::quiet_NaN();
    if (n == 1) return sorted[0];
    // numpy percentile 'linear': (n - 1) * (q / 100).
    const double t = q / 100.0;
    const double qn = static_cast<double>(n - 1) * t;
    double previous = std::floor(qn);
    double next = previous + 1.0;
    if (qn >= static_cast<double>(n - 1)) {
        previous = static_cast<double>(n - 1);
        next = previous;
    }
    if (qn < 0.0) {
        previous = 0.0;
        next = 0.0;
    }
    const std::size_t pi = static_cast<std::size_t>(previous);
    const std::size_t ni = static_cast<std::size_t>(next);
    const double a = sorted[pi];
    const double b = sorted[ni];
    const double gamma = qn - previous;
    const double diff = b - a;
    if (gamma >= 0.5) return b - diff * (1.0 - gamma);
    return a + diff * gamma;
}

double np_percentile(const std::vector<double>& values, double q) {
    std::vector<double> work = values;
    return np_percentile_in_place(work, q);
}

double np_percentile_in_place(std::vector<double>& work, double q) {
    // np_percentile_sorted reads the two order statistics around the virtual
    // index: selecting them gives the sorted array's values without the sort.
    const std::size_t n = work.size();
    if (n > 2) {
        const double virtual_index = static_cast<double>(n - 1) * (q / 100.0);
        const std::size_t at = static_cast<std::size_t>(
            std::clamp(virtual_index, 0.0, static_cast<double>(n - 1)));
        const auto first = work.begin();
        // The neighbours cover every rounding of the index.
        const std::size_t from = at > 0 ? at - 1 : 0;
        const std::size_t to = std::min(n - 1, at + 2);
        std::nth_element(first, first + static_cast<std::ptrdiff_t>(from), work.end());
        for (std::size_t i = from + 1; i <= to; ++i) {
            const auto here = first + static_cast<std::ptrdiff_t>(i);
            std::iter_swap(here, std::min_element(here, work.end()));
        }
    } else {
        std::sort(work.begin(), work.end());
    }
    return np_percentile_sorted(work, q);
}

double np_interp(double x, const std::vector<double>& xp, const std::vector<double>& fp) {
    const std::size_t n = xp.size();
    if (n == 0) return std::numeric_limits<double>::quiet_NaN();
    if (x < xp[0]) return fp[0];
    if (x > xp[n - 1]) return fp[n - 1];
    if (x == xp[n - 1]) return fp[n - 1];
    std::size_t j = 0;
    if (n > 1) {
        std::size_t lo = 0, hi = n - 1;
        while (hi - lo > 1) {
            const std::size_t mid = (lo + hi) / 2;
            if (xp[mid] <= x) lo = mid; else hi = mid;
        }
        j = lo;
    }
    if (j + 1 >= n) return fp[n - 1];
    const double slope = (fp[j + 1] - fp[j]) / (xp[j + 1] - xp[j]);
    return slope * (x - xp[j]) + fp[j];
}

std::vector<double> np_linspace(double start, double stop, int num) {
    std::vector<double> out(static_cast<std::size_t>(num));
    if (num <= 0) return out;
    const double delta = stop - start;
    const double step = delta / static_cast<double>(num - 1);
    for (int i = 0; i < num; ++i) {
        out[static_cast<std::size_t>(i)] = static_cast<double>(i) * step + start;
    }
    out.back() = stop;
    return out;
}

JsonValue j_null() { return JsonValue(); }
JsonValue j_bool(bool value) {
    JsonValue v;
    v.kind = JsonValue::Kind::Bool;
    v.boolean = value;
    return v;
}
JsonValue j_int(std::int64_t value) {
    JsonValue v;
    v.kind = JsonValue::Kind::Int;
    v.integer = value;
    return v;
}
JsonValue j_double(double value) {
    JsonValue v;
    v.kind = JsonValue::Kind::Double;
    v.number = value;
    return v;
}
JsonValue j_str(const std::string& value) {
    JsonValue v;
    v.kind = JsonValue::Kind::String;
    v.string = value;
    return v;
}

const JsonValue* j_find(const JsonValue& obj, const std::string& key) {
    if (obj.kind != JsonValue::Kind::Object) return nullptr;
    const auto it = obj.object.find(key);
    return it == obj.object.end() ? nullptr : &it->second;
}

double j_number(const JsonValue& value) {
    if (value.kind == JsonValue::Kind::Int) return static_cast<double>(value.integer);
    if (value.kind == JsonValue::Kind::Double) return value.number;
    throw std::runtime_error("expected a JSON number");
}

bool has_merged_ext(const std::string& path) {
    const std::string name = base_name(path);
    const std::size_t dot = name.rfind('.');
    if (dot == std::string::npos) return false;
    if (dot == 0 && name.find('.', 1) == std::string::npos) return false;
    const std::string suffix = lower_ascii(name.substr(dot));
    for (const char* ext : kMergedExts) {
        if (suffix == ext) return true;
    }
    return false;
}

std::string lower_ascii(std::string text) {
    for (char& c : text) {
        if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
    }
    return text;
}

std::string strip_ascii(const std::string& text) {
    std::size_t a = 0, b = text.size();
    auto space = [](char c) {
        return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' || c == '\v';
    };
    while (a < b && space(text[a])) ++a;
    while (b > a && space(text[b - 1])) --b;
    return text.substr(a, b - a);
}

std::string base_name(const std::string& path) {
    const std::size_t slash = path.rfind('/');
    return slash == std::string::npos ? path : path.substr(slash + 1);
}

std::string resolve_path(const std::string& path) {
    std::error_code ec;
    const std::filesystem::path resolved = std::filesystem::weakly_canonical(path, ec);
    if (!ec) return resolved.string();
    return std::filesystem::absolute(path, ec).lexically_normal().string();
}

void dump_string_python(const std::string& text, std::string& out) {
    out.push_back('"');
    const std::size_t n = text.size();
    for (std::size_t i = 0; i < n;) {
        const unsigned char c = static_cast<unsigned char>(text[i]);
        if (c == '"') { out += "\\\""; ++i; }
        else if (c == '\\') { out += "\\\\"; ++i; }
        else if (c == '\b') { out += "\\b"; ++i; }
        else if (c == '\f') { out += "\\f"; ++i; }
        else if (c == '\n') { out += "\\n"; ++i; }
        else if (c == '\r') { out += "\\r"; ++i; }
        else if (c == '\t') { out += "\\t"; ++i; }
        else if (c < 0x20) {
            char buf[8];
            std::snprintf(buf, sizeof buf, "\\u%04x", c);
            out += buf;
            ++i;
        } else if (c < 0x80) {
            out.push_back(static_cast<char>(c));
            ++i;
        } else {
            unsigned cp = 0;
            std::size_t len = 1;
            if ((c & 0xe0) == 0xc0) { cp = c & 0x1f; len = 2; }
            else if ((c & 0xf0) == 0xe0) { cp = c & 0x0f; len = 3; }
            else if ((c & 0xf8) == 0xf0) { cp = c & 0x07; len = 4; }
            for (std::size_t k = 1; k < len && i + k < n; ++k) {
                cp = (cp << 6) | (static_cast<unsigned char>(text[i + k]) & 0x3f);
            }
            i += len;
            if (cp <= 0xffff) {
                char buf[8];
                std::snprintf(buf, sizeof buf, "\\u%04x", cp);
                out += buf;
            } else {
                cp -= 0x10000;
                char buf[16];
                std::snprintf(buf, sizeof buf, "\\u%04x\\u%04x", 0xd800 + (cp >> 10),
                              0xdc00 + (cp & 0x3ff));
                out += buf;
            }
        }
    }
    out.push_back('"');
}

void dump_value_python(const JsonValue& v, int indent, int depth, std::string& out) {
    switch (v.kind) {
        case JsonValue::Kind::Null: out += "null"; return;
        case JsonValue::Kind::Bool: out += v.boolean ? "true" : "false"; return;
        case JsonValue::Kind::Int: out += std::to_string(v.integer); return;
        case JsonValue::Kind::Double: {
            const double x = v.number;
            if (std::isnan(x)) { out += "NaN"; return; }
            if (std::isinf(x)) { out += x < 0 ? "-Infinity" : "Infinity"; return; }
            char buf[64];
            const auto result = std::to_chars(buf, buf + sizeof buf, x);
            std::string s(buf, result.ptr);
            if (s.find('.') == std::string::npos && s.find('e') == std::string::npos &&
                s.find('E') == std::string::npos) {
                s += ".0";
            }
            out += s;
            return;
        }
        case JsonValue::Kind::String: dump_string_python(v.string, out); return;
        case JsonValue::Kind::Array: {
            if (v.array.empty()) { out += "[]"; return; }
            out.push_back('[');
            for (std::size_t k = 0; k < v.array.size(); ++k) {
                if (k > 0) out.push_back(',');
                if (indent >= 0) {
                    out.push_back('\n');
                    out.append(static_cast<std::size_t>((depth + 1) * indent), ' ');
                }
                dump_value_python(v.array[k], indent, depth + 1, out);
            }
            if (indent >= 0) {
                out.push_back('\n');
                out.append(static_cast<std::size_t>(depth * indent), ' ');
            }
            out.push_back(']');
            return;
        }
        case JsonValue::Kind::Object: {
            if (v.object.empty()) { out += "{}"; return; }
            out.push_back('{');
            bool first = true;
            for (const auto& item : v.object) {
                if (!first) out.push_back(',');
                first = false;
                if (indent >= 0) {
                    out.push_back('\n');
                    out.append(static_cast<std::size_t>((depth + 1) * indent), ' ');
                }
                dump_string_python(item.first, out);
                out.push_back(':');
                if (indent >= 0) out.push_back(' ');
                dump_value_python(item.second, indent, depth + 1, out);
            }
            if (indent >= 0) {
                out.push_back('\n');
                out.append(static_cast<std::size_t>(depth * indent), ' ');
            }
            out.push_back('}');
            return;
        }
    }
}

std::string dump_json_python(const JsonValue& value, int indent) {
    std::string out;
    dump_value_python(value, indent, 0, out);
    return out;
}

std::optional<std::string> read_tiff_description(const std::string& path) {
    std::ifstream in(path, std::ios::binary);
    if (!in) return std::nullopt;
    std::vector<std::uint8_t> data((std::istreambuf_iterator<char>(in)),
                                   std::istreambuf_iterator<char>());
    if (data.size() < 8) return std::nullopt;
    bool little = true;
    if (data[0] == 'I' && data[1] == 'I') little = true;
    else if (data[0] == 'M' && data[1] == 'M') little = false;
    else return std::nullopt;
    auto get16 = [&](std::size_t at) -> std::uint16_t {
        if (at + 2 > data.size()) throw std::runtime_error("tiff");
        return little ? static_cast<std::uint16_t>(data[at] | (data[at + 1] << 8))
                      : static_cast<std::uint16_t>((data[at] << 8) | data[at + 1]);
    };
    auto get32 = [&](std::size_t at) -> std::uint32_t {
        if (at + 4 > data.size()) throw std::runtime_error("tiff");
        if (little) {
            return static_cast<std::uint32_t>(data[at]) |
                   (static_cast<std::uint32_t>(data[at + 1]) << 8) |
                   (static_cast<std::uint32_t>(data[at + 2]) << 16) |
                   (static_cast<std::uint32_t>(data[at + 3]) << 24);
        }
        return static_cast<std::uint32_t>(data[at + 3]) |
               (static_cast<std::uint32_t>(data[at + 2]) << 8) |
               (static_cast<std::uint32_t>(data[at + 1]) << 16) |
               (static_cast<std::uint32_t>(data[at]) << 24);
    };
    try {
        if (get16(2) != 42) return std::nullopt;
        const std::uint32_t ifd = get32(4);
        const std::uint16_t count = get16(ifd);
        const std::size_t base = static_cast<std::size_t>(ifd) + 2;
        if (base + static_cast<std::size_t>(count) * 12 > data.size()) return std::nullopt;
        for (std::uint16_t i = 0; i < count; ++i) {
            const std::size_t pos = base + static_cast<std::size_t>(i) * 12;
            const std::uint16_t tag = get16(pos);
            if (tag != 270) continue;
            const std::uint16_t type = get16(pos + 2);
            const std::uint32_t n = get32(pos + 4);
            if (type != 2) return std::nullopt;
            std::size_t start = 0;
            if (n <= 4) {
                start = pos + 8;
            } else {
                start = get32(pos + 8);
            }
            if (start + n > data.size()) return std::nullopt;
            std::string text(reinterpret_cast<const char*>(data.data() + start), n);
            while (!text.empty() && text.back() == '\0') text.pop_back();
            return text;
        }
    } catch (...) {
        return std::nullopt;
    }
    return std::nullopt;
}

}  // namespace measure_detail
}  // namespace scancore
