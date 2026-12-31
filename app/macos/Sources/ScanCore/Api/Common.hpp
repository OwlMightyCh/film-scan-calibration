#pragma once

#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <optional>
#include <stdexcept>
#include <string>
#include <vector>

#include "scancore.h"
#include "scancore/anchor.hpp"
#include "scancore/frame_cache.hpp"
#include "scancore/io.hpp"
#include "scancore/long.hpp"
#include "scancore/measure.hpp"
#include "scancore/roll.hpp"
#include "scancore/short.hpp"

namespace scancore {
namespace api_detail {

void set_last_error(const std::string& message);
void clear_last_error();
const char* last_error_c_str();

// An exception that carries its own status code and message verbatim.
class CodedError : public std::runtime_error {
public:
    CodedError(int status_code, const std::string& message)
        : std::runtime_error(message), status(status_code) {}
    int status;
};

inline bool is_unsupported_io_message(const std::string& message) {
    static const char* const kMarkers[] = {
        "EXR: channels present are [",
        "EXR: unsupported compression",
        "EXR: unsupported lineOrder",
        "EXR: tiled files are not supported",
        "EXR: non-image (deep) files are not supported",
        "EXR: multi-part files are not supported",
        "EXR: unsupported file version",
        "EXR: unsupported file flags",
        "EXR: unsupported file type",
        "has unsupported pixel type",
        "is subsampled, which is not supported",
        "TIFF: only 16-bit RGB is supported",
        "TIFF: unsupported SamplesPerPixel",
        "TIFF: unsupported photometric",
        "TIFF: unsupported compression",
        "TIFF: unsupported planar configuration",
        "TIFF: BigTIFF is not supported",
    };
    for (const char* marker : kMarkers) {
        if (message.find(marker) != std::string::npos) return true;
    }
    return false;
}

template <typename Fn>
int guard(int runtime_code, Fn&& fn) {
    clear_last_error();
    try {
        fn();
        return SC_OK;
    } catch (const CodedError& e) {
        set_last_error(e.what());
        return e.status;
    } catch (const MeasureError& e) {
        set_last_error(e.what());
        return SC_ERR_INVALID;
    } catch (const LongCheckError& e) {
        set_last_error(e.what());
        return SC_ERR_INVALID;
    } catch (const FrameCacheError& e) {
        set_last_error(e.what());
        return SC_ERR_IO;
    } catch (const IoError& e) {
        set_last_error(e.what());
        return is_unsupported_io_message(e.what()) ? SC_ERR_UNSUPPORTED : SC_ERR_IO;
    } catch (const std::invalid_argument& e) {
        set_last_error(e.what());
        return SC_ERR_INVALID;
    } catch (const std::out_of_range& e) {
        set_last_error(e.what());
        return SC_ERR_INVALID;
    } catch (const std::bad_alloc& e) {
        set_last_error(e.what());
        return SC_ERR_MEMORY;
    } catch (const std::exception& e) {
        set_last_error(e.what());
        return runtime_code;
    } catch (...) {
        set_last_error("unknown error");
        return SC_ERR_INTERNAL;
    }
}

inline char* dup_string(const std::string& text) {
    char* out = static_cast<char*>(std::malloc(text.size() + 1));
    if (out == nullptr) throw std::bad_alloc();
    if (!text.empty()) std::memcpy(out, text.data(), text.size());
    out[text.size()] = '\0';
    return out;
}

inline void set_out_string(char** out, const std::string& text) {
    if (out == nullptr) throw std::invalid_argument("null output pointer");
    *out = dup_string(text);
}

template <typename T>
T* alloc_array(std::size_t count) {
    if (count == 0) return nullptr;
    if (count > static_cast<std::size_t>(-1) / sizeof(T)) throw std::bad_alloc();
    T* out = static_cast<T*>(std::malloc(count * sizeof(T)));
    if (out == nullptr) throw std::bad_alloc();
    return out;
}

inline JsonValue jv_bool(bool value) {
    JsonValue v;
    v.kind = JsonValue::Kind::Bool;
    v.boolean = value;
    return v;
}
inline JsonValue jv_int(std::int64_t value) {
    JsonValue v;
    v.kind = JsonValue::Kind::Int;
    v.integer = value;
    return v;
}
inline JsonValue jv_double(double value) {
    JsonValue v;
    v.kind = JsonValue::Kind::Double;
    v.number = value;
    return v;
}
inline JsonValue jv_string(const std::string& value) {
    JsonValue v;
    v.kind = JsonValue::Kind::String;
    v.string = value;
    return v;
}
inline JsonValue jv_null() { return JsonValue(); }
inline JsonValue jv_int_opt(const std::optional<int>& value) {
    return value ? jv_int(*value) : jv_null();
}
inline JsonValue jv_string_array(const std::vector<std::string>& values) {
    JsonValue arr;
    arr.kind = JsonValue::Kind::Array;
    for (const std::string& s : values) arr.array.push_back(jv_string(s));
    return arr;
}

inline JsonValue parse_json_string(const std::string& text, const char* what) {
    try {
        return parse_json(text);
    } catch (const std::exception& e) {
        throw std::invalid_argument(std::string(what) + ": " + e.what());
    }
}

inline const JsonValue& need_member(const JsonValue& obj, const std::string& key,
                                    const char* what) {
    if (obj.kind != JsonValue::Kind::Object) {
        throw std::invalid_argument(std::string(what) + ": expected an object");
    }
    const JsonValue* found = obj.find(key);
    if (found == nullptr) {
        throw std::invalid_argument(std::string(what) + ": missing key '" + key + "'");
    }
    return *found;
}

inline std::string need_string(const JsonValue& value, const char* what) {
    if (value.kind != JsonValue::Kind::String) {
        throw std::invalid_argument(std::string(what) + ": expected a string");
    }
    return value.string;
}

inline std::int64_t need_int(const JsonValue& value, const char* what) {
    if (value.kind == JsonValue::Kind::Int) return value.integer;
    if (value.kind == JsonValue::Kind::Double && std::isfinite(value.number) &&
        std::trunc(value.number) == value.number &&
        value.number >= -9.0e18 && value.number <= 9.0e18) {
        return static_cast<std::int64_t>(value.number);
    }
    throw std::invalid_argument(std::string(what) + ": expected an integer");
}

inline double need_number(const JsonValue& value, const char* what) {
    if (value.kind == JsonValue::Kind::Int) return static_cast<double>(value.integer);
    if (value.kind == JsonValue::Kind::Double) return value.number;
    throw std::invalid_argument(std::string(what) + ": expected a number");
}

inline bool need_bool(const JsonValue& value, const char* what) {
    if (value.kind != JsonValue::Kind::Bool) {
        throw std::invalid_argument(std::string(what) + ": expected a bool");
    }
    return value.boolean;
}

inline std::vector<std::string> need_string_list(const JsonValue& value, const char* what) {
    if (value.kind != JsonValue::Kind::Array) {
        throw std::invalid_argument(std::string(what) + ": expected an array");
    }
    std::vector<std::string> out;
    out.reserve(value.array.size());
    for (const JsonValue& item : value.array) {
        out.push_back(need_string(item, what));
    }
    return out;
}

inline std::vector<double> need_number_list(const JsonValue& value, const char* what) {
    if (value.kind != JsonValue::Kind::Array) {
        throw std::invalid_argument(std::string(what) + ": expected an array");
    }
    std::vector<double> out;
    out.reserve(value.array.size());
    for (const JsonValue& item : value.array) {
        out.push_back(need_number(item, what));
    }
    return out;
}

}  // namespace api_detail
}  // namespace scancore
