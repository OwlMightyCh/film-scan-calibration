#include "scancore/roll.hpp"

#include <charconv>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <stdexcept>

namespace scancore {

bool JsonValue::contains(const std::string& key) const {
    return kind == Kind::Object && object.find(key) != object.end();
}

const JsonValue* JsonValue::find(const std::string& key) const {
    if (kind != Kind::Object) return nullptr;
    const auto it = object.find(key);
    return it == object.end() ? nullptr : &it->second;
}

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
                if (v.object.find(key) == v.object.end()) v.keys.push_back(key);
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
        if (c == '-' || (c >= '0' && c <= '9')) return parse_number();
        fail("unexpected token");
    }
};

void dump_string(const std::string& text, std::string& out) {
    out.push_back('"');
    for (unsigned char c : text) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    char buf[8];
                    std::snprintf(buf, sizeof buf, "\\u%04x", c);
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(c));
                }
        }
    }
    out.push_back('"');
}

std::string format_double(double value) {
    if (!std::isfinite(value)) {
        throw std::runtime_error("JSON cannot encode a non-finite number");
    }
    char buf[64];
    const auto result = std::to_chars(buf, buf + sizeof buf, value);
    std::string out(buf, result.ptr);
    if (out.find('.') == std::string::npos && out.find('e') == std::string::npos &&
        out.find('E') == std::string::npos) {
        out += ".0";
    }
    return out;
}

void dump_value(const JsonValue& v, int indent, int depth, std::string& out) {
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
            out += format_double(v.number);
            return;
        case JsonValue::Kind::String:
            dump_string(v.string, out);
            return;
        case JsonValue::Kind::Array: {
            if (v.array.empty()) {
                out += "[]";
                return;
            }
            out.push_back('[');
            for (std::size_t k = 0; k < v.array.size(); ++k) {
                if (k > 0) out.push_back(',');
                if (indent >= 0) {
                    out.push_back('\n');
                    out.append(static_cast<std::size_t>((depth + 1) * indent), ' ');
                }
                dump_value(v.array[k], indent, depth + 1, out);
            }
            if (indent >= 0) {
                out.push_back('\n');
                out.append(static_cast<std::size_t>(depth * indent), ' ');
            }
            out.push_back(']');
            return;
        }
        case JsonValue::Kind::Object: {
            if (v.object.empty()) {
                out += "{}";
                return;
            }
            out.push_back('{');
            bool first = true;
            for (const auto& item : v.object) {
                if (!first) out.push_back(',');
                first = false;
                if (indent >= 0) {
                    out.push_back('\n');
                    out.append(static_cast<std::size_t>((depth + 1) * indent), ' ');
                }
                dump_string(item.first, out);
                out.push_back(':');
                if (indent >= 0) out.push_back(' ');
                dump_value(item.second, indent, depth + 1, out);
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

}  // namespace

JsonValue parse_json(const std::string& text) {
    Parser p{text};
    JsonValue v = p.parse_value();
    p.skip_ws();
    if (p.i != text.size()) p.fail("trailing content");
    return v;
}

std::string dump_json(const JsonValue& value, int indent) {
    std::string out;
    dump_value(value, indent, 0, out);
    return out;
}

}  // namespace scancore
