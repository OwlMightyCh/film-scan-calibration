#include "PythonJson.hpp"

#include <charconv>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <stdexcept>

namespace scancore {
namespace anchor_internal {
namespace {

struct Parser {
    const std::string& s;
    std::size_t i = 0;

    void skip_ws() {
        while (i < s.size() && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r')) {
            ++i;
        }
    }

    [[noreturn]] void fail(const char* what) const {
        throw std::runtime_error(std::string("JSON parse error: ") + what + " at offset " +
                                 std::to_string(i));
    }

    void expect(char c) {
        if (i >= s.size() || s[i] != c) fail("unexpected character");
        ++i;
    }

    static void append_utf8(std::string& out, unsigned cp) {
        if (cp < 0x80) {
            out.push_back(static_cast<char>(cp));
        } else if (cp < 0x800) {
            out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        } else if (cp < 0x10000) {
            out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        } else {
            out.push_back(static_cast<char>(0xF0 | (cp >> 18)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        }
    }

    unsigned hex4() {
        unsigned v = 0;
        for (int k = 0; k < 4; ++k) {
            if (i >= s.size()) fail("truncated unicode escape");
            const char c = s[i++];
            v <<= 4;
            if (c >= '0' && c <= '9') {
                v |= static_cast<unsigned>(c - '0');
            } else if (c >= 'a' && c <= 'f') {
                v |= static_cast<unsigned>(c - 'a' + 10);
            } else if (c >= 'A' && c <= 'F') {
                v |= static_cast<unsigned>(c - 'A' + 10);
            } else {
                fail("bad unicode escape");
            }
        }
        return v;
    }

    std::string parse_string() {
        expect('"');
        std::string out;
        while (i < s.size()) {
            const unsigned char c = static_cast<unsigned char>(s[i++]);
            if (c == '"') return out;
            if (c == '\\') {
                if (i >= s.size()) fail("truncated escape");
                const char e = s[i++];
                switch (e) {
                    case '"': out.push_back('"'); break;
                    case '\\': out.push_back('\\'); break;
                    case '/': out.push_back('/'); break;
                    case 'b': out.push_back('\b'); break;
                    case 'f': out.push_back('\f'); break;
                    case 'n': out.push_back('\n'); break;
                    case 'r': out.push_back('\r'); break;
                    case 't': out.push_back('\t'); break;
                    case 'u': {
                        unsigned cp = hex4();
                        if (cp >= 0xD800 && cp <= 0xDBFF && i + 1 < s.size() && s[i] == '\\' &&
                            s[i + 1] == 'u') {
                            i += 2;
                            const unsigned low = hex4();
                            if (low >= 0xDC00 && low <= 0xDFFF) {
                                cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
                            }
                        }
                        append_utf8(out, cp);
                        break;
                    }
                    default: fail("bad escape");
                }
            } else if (c < 0x20) {
                fail("control character in string");
            } else {
                out.push_back(static_cast<char>(c));
            }
        }
        fail("unterminated string");
    }

    JsonValue parse_number() {
        const std::size_t start = i;
        if (i < s.size() && s[i] == '-') ++i;
        if (i >= s.size()) fail("bad number");
        if (s[i] == '0') {
            ++i;
        } else if (s[i] >= '1' && s[i] <= '9') {
            while (i < s.size() && s[i] >= '0' && s[i] <= '9') ++i;
        } else {
            fail("bad number");
        }
        bool integral = true;
        if (i < s.size() && s[i] == '.') {
            integral = false;
            ++i;
            const std::size_t frac = i;
            while (i < s.size() && s[i] >= '0' && s[i] <= '9') ++i;
            if (i == frac) fail("bad fraction");
        }
        if (i < s.size() && (s[i] == 'e' || s[i] == 'E')) {
            integral = false;
            ++i;
            if (i < s.size() && (s[i] == '+' || s[i] == '-')) ++i;
            const std::size_t exp = i;
            while (i < s.size() && s[i] >= '0' && s[i] <= '9') ++i;
            if (i == exp) fail("bad exponent");
        }
        const std::string token = s.substr(start, i - start);
        JsonValue v;
        if (integral) {
            std::int64_t parsed = 0;
            const char* first = token.data();
            const char* last = first + token.size();
            const auto result = std::from_chars(first, last, parsed);
            if (result.ec == std::errc() && result.ptr == last) {
                v.kind = JsonValue::Kind::Int;
                v.integer = parsed;
                return v;
            }
        }
        v.kind = JsonValue::Kind::Double;
        v.number = std::strtod(token.c_str(), nullptr);
        return v;
    }

    JsonValue parse_value() {
        skip_ws();
        if (i >= s.size()) fail("unexpected end");
        const char c = s[i];
        if (c == '{') {
            ++i;
            JsonValue v;
            v.kind = JsonValue::Kind::Object;
            skip_ws();
            if (i < s.size() && s[i] == '}') {
                ++i;
                return v;
            }
            while (true) {
                skip_ws();
                std::string key = parse_string();
                skip_ws();
                expect(':');
                JsonValue item = parse_value();
                v.object[std::move(key)] = std::move(item);
                skip_ws();
                if (i < s.size() && s[i] == ',') {
                    ++i;
                    continue;
                }
                expect('}');
                return v;
            }
        }
        if (c == '[') {
            ++i;
            JsonValue v;
            v.kind = JsonValue::Kind::Array;
            skip_ws();
            if (i < s.size() && s[i] == ']') {
                ++i;
                return v;
            }
            while (true) {
                v.array.push_back(parse_value());
                skip_ws();
                if (i < s.size() && s[i] == ',') {
                    ++i;
                    continue;
                }
                expect(']');
                return v;
            }
        }
        if (c == '"') {
            JsonValue v;
            v.kind = JsonValue::Kind::String;
            v.string = parse_string();
            return v;
        }
        if (c == 't' && s.compare(i, 4, "true") == 0) {
            i += 4;
            JsonValue v;
            v.kind = JsonValue::Kind::Bool;
            v.boolean = true;
            return v;
        }
        if (c == 'f' && s.compare(i, 5, "false") == 0) {
            i += 5;
            JsonValue v;
            v.kind = JsonValue::Kind::Bool;
            v.boolean = false;
            return v;
        }
        if (c == 'n' && s.compare(i, 4, "null") == 0) {
            i += 4;
            return JsonValue();
        }
        // Python json.loads accepts these non-standard constants.
        if (c == 'N' && s.compare(i, 3, "NaN") == 0) {
            i += 3;
            JsonValue v;
            v.kind = JsonValue::Kind::Double;
            v.number = std::nan("");
            return v;
        }
        if (c == 'I' && s.compare(i, 8, "Infinity") == 0) {
            i += 8;
            JsonValue v;
            v.kind = JsonValue::Kind::Double;
            v.number = HUGE_VAL;
            return v;
        }
        if (c == '-' && s.compare(i, 9, "-Infinity") == 0) {
            i += 9;
            JsonValue v;
            v.kind = JsonValue::Kind::Double;
            v.number = -HUGE_VAL;
            return v;
        }
        if (c == '-' || (c >= '0' && c <= '9')) return parse_number();
        fail("unexpected token");
    }
};

void append_hex4(std::string& out, unsigned value) {
    char buf[8];
    std::snprintf(buf, sizeof buf, "\\u%04x", value & 0xFFFFu);
    out += buf;
}

void json_dump_string(const std::string& text, std::string& out) {
    out.push_back('"');
    std::size_t i = 0;
    while (i < text.size()) {
        const unsigned char c = static_cast<unsigned char>(text[i]);
        if (c < 0x80) {
            ++i;
            switch (c) {
                case '"': out += "\\\""; break;
                case '\\': out += "\\\\"; break;
                case '\b': out += "\\b"; break;
                case '\f': out += "\\f"; break;
                case '\n': out += "\\n"; break;
                case '\r': out += "\\r"; break;
                case '\t': out += "\\t"; break;
                default:
                    if (c < 0x20 || c == 0x7f) {
                        append_hex4(out, c);
                    } else {
                        out.push_back(static_cast<char>(c));
                    }
            }
            continue;
        }
        unsigned cp = 0;
        std::size_t need = 0;
        if ((c & 0xE0) == 0xC0) {
            cp = c & 0x1Fu;
            need = 2;
        } else if ((c & 0xF0) == 0xE0) {
            cp = c & 0x0Fu;
            need = 3;
        } else if ((c & 0xF8) == 0xF0) {
            cp = c & 0x07u;
            need = 4;
        } else {
            cp = 0xFFFD;
            need = 1;
        }
        if (need == 1) {
            ++i;
            append_hex4(out, cp);
            continue;
        }
        if (i + need > text.size()) {
            ++i;
            append_hex4(out, 0xFFFDu);
            continue;
        }
        bool valid = true;
        for (std::size_t k = 1; k < need; ++k) {
            const unsigned char cc = static_cast<unsigned char>(text[i + k]);
            if ((cc & 0xC0) != 0x80) {
                valid = false;
                break;
            }
            cp = (cp << 6) | (cc & 0x3Fu);
        }
        if (!valid) {
            ++i;
            append_hex4(out, 0xFFFDu);
            continue;
        }
        i += need;
        if (cp < 0x10000) {
            append_hex4(out, cp);
        } else {
            cp -= 0x10000;
            append_hex4(out, 0xD800 + (cp >> 10));
            append_hex4(out, 0xDC00 + (cp & 0x3FF));
        }
    }
    out.push_back('"');
}

void dump_value(const JsonValue& v, std::string& out) {
    switch (v.kind) {
        case JsonValue::Kind::Null:
            out += "null";
            return;
        case JsonValue::Kind::Bool:
            out += v.boolean ? "true" : "false";
            return;
        case JsonValue::Kind::Int:
            out += std::to_string(v.integer);
            return;
        case JsonValue::Kind::Double:
            if (std::isnan(v.number)) {
                out += "NaN";
            } else if (std::isinf(v.number)) {
                out += v.number > 0 ? "Infinity" : "-Infinity";
            } else {
                out += python_float_repr(v.number);
            }
            return;
        case JsonValue::Kind::String:
            json_dump_string(v.string, out);
            return;
        case JsonValue::Kind::Array:
            out.push_back('[');
            for (std::size_t k = 0; k < v.array.size(); ++k) {
                if (k > 0) out += ", ";
                dump_value(v.array[k], out);
            }
            out.push_back(']');
            return;
        case JsonValue::Kind::Object: {
            out.push_back('{');
            bool first = true;
            for (const auto& item : v.object) {
                if (!first) out += ", ";
                first = false;
                json_dump_string(item.first, out);
                out += ": ";
                dump_value(item.second, out);
            }
            out.push_back('}');
            return;
        }
    }
}

}  // namespace

JsonValue parse_json_python(const std::string& text) {
    Parser p{text};
    JsonValue v = p.parse_value();
    p.skip_ws();
    if (p.i != text.size()) p.fail("trailing content");
    return v;
}

std::string python_float_repr(double value) {
    if (std::isnan(value)) return "nan";
    if (std::isinf(value)) return value > 0 ? "inf" : "-inf";
    const bool negative = std::signbit(value);
    const double magnitude = negative ? -value : value;
    if (magnitude == 0.0) return negative ? "-0.0" : "0.0";
    char buf[128];
    const auto res = std::to_chars(buf, buf + sizeof buf, magnitude,
                                   std::chars_format::scientific);
    std::string sci(buf, res.ptr);
    const std::size_t epos = sci.find('e');
    std::string mantissa = sci.substr(0, epos);
    const int exponent = std::atoi(sci.c_str() + epos + 1);
    std::string digits;
    for (char c : mantissa) {
        if (c != '.') digits.push_back(c);
    }
    while (digits.size() > 1 && digits.back() == '0') digits.pop_back();
    std::string out;
    if (negative) out.push_back('-');
    if (exponent < -4 || exponent >= 16) {
        out.push_back(digits[0]);
        if (digits.size() > 1) {
            out.push_back('.');
            out += digits.substr(1);
        }
        out.push_back('e');
        out.push_back(exponent < 0 ? '-' : '+');
        char expbuf[16];
        std::snprintf(expbuf, sizeof expbuf, "%02d", exponent < 0 ? -exponent : exponent);
        out += expbuf;
    } else if (exponent >= 0) {
        if (static_cast<int>(digits.size()) <= exponent + 1) {
            out += digits;
            out.append(static_cast<std::size_t>(exponent + 1 - static_cast<int>(digits.size())),
                       '0');
            out += ".0";
        } else {
            out += digits.substr(0, static_cast<std::size_t>(exponent + 1));
            out.push_back('.');
            out += digits.substr(static_cast<std::size_t>(exponent + 1));
        }
    } else {
        out += "0.";
        out.append(static_cast<std::size_t>(-exponent - 1), '0');
        out += digits;
    }
    return out;
}

std::string python_str_repr(const std::string& text) {
    bool has_single = false, has_double = false;
    for (char c : text) {
        if (c == '\'') has_single = true;
        if (c == '"') has_double = true;
    }
    const char quote = (has_single && !has_double) ? '"' : '\'';
    std::string out;
    out.push_back(quote);
    for (unsigned char c : text) {
        if (c == static_cast<unsigned char>(quote) || c == '\\') {
            out.push_back('\\');
            out.push_back(static_cast<char>(c));
        } else if (c == '\t') {
            out += "\\t";
        } else if (c == '\n') {
            out += "\\n";
        } else if (c == '\r') {
            out += "\\r";
        } else if (c < 0x20 || c == 0x7f) {
            char buf[8];
            std::snprintf(buf, sizeof buf, "\\x%02x", c);
            out += buf;
        } else {
            out.push_back(static_cast<char>(c));
        }
    }
    out.push_back(quote);
    return out;
}

std::string python_repr(const JsonValue& value) {
    switch (value.kind) {
        case JsonValue::Kind::Null: return "None";
        case JsonValue::Kind::Bool: return value.boolean ? "True" : "False";
        case JsonValue::Kind::Int: return std::to_string(value.integer);
        case JsonValue::Kind::Double: return python_float_repr(value.number);
        case JsonValue::Kind::String: return python_str_repr(value.string);
        case JsonValue::Kind::Array: {
            std::string out = "[";
            for (std::size_t k = 0; k < value.array.size(); ++k) {
                if (k > 0) out += ", ";
                out += python_repr(value.array[k]);
            }
            out += "]";
            return out;
        }
        case JsonValue::Kind::Object: {
            std::string out = "{";
            bool first = true;
            for (const auto& item : value.object) {
                if (!first) out += ", ";
                first = false;
                out += python_str_repr(item.first);
                out += ": ";
                out += python_repr(item.second);
            }
            out += "}";
            return out;
        }
    }
    return "None";
}

std::string python_format_g4(double value) {
    if (std::isnan(value)) return "nan";
    if (std::isinf(value)) return value > 0 ? "inf" : "-inf";
    char buf[64];
    std::snprintf(buf, sizeof buf, "%.4g", value);
    return buf;
}

std::string python_json_dumps(const JsonValue& value) {
    std::string out;
    dump_value(value, out);
    return out;
}

bool json_truthy(const JsonValue& value) {
    switch (value.kind) {
        case JsonValue::Kind::Null: return false;
        case JsonValue::Kind::Bool: return value.boolean;
        case JsonValue::Kind::Int: return value.integer != 0;
        case JsonValue::Kind::Double: return value.number != 0.0;
        case JsonValue::Kind::String: return !value.string.empty();
        case JsonValue::Kind::Array: return !value.array.empty();
        case JsonValue::Kind::Object: return !value.object.empty();
    }
    return false;
}

}  // namespace anchor_internal
}  // namespace scancore
