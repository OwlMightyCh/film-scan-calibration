#include "scancore/raw.hpp"

#include <libraw/libraw.h>
#include <libraw/libraw_datastream.h>

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "scancore.h"
#include "scancore/roll.hpp"
#include "../parallel.hpp"

namespace scancore {
namespace raw {
namespace {

JsonValue jv_null() { return JsonValue(); }

JsonValue jv_int(std::int64_t value) {
    JsonValue v;
    v.kind = JsonValue::Kind::Int;
    v.integer = value;
    return v;
}

JsonValue jv_double(double value) {
    JsonValue v;
    v.kind = JsonValue::Kind::Double;
    v.number = value;
    return v;
}

JsonValue jv_string(const std::string& value) {
    JsonValue v;
    v.kind = JsonValue::Kind::String;
    v.string = value;
    return v;
}

struct ExifFields {
    bool has[3] = {false, false, false};
    JsonValue value[3];
};

int unit_size(int type) {
    switch (type) {
        case 1:  // BYTE
        case 2:  // ASCII
        case 6:  // SBYTE
        case 7:  // UNDEFINED
            return 1;
        case 3:  // SHORT
        case 8:  // SSHORT
            return 2;
        case 4:  // LONG
        case 9:  // SLONG
        case 11: // FLOAT
        case 13: // IFD
            return 4;
        case 5:  // RATIONAL
        case 10: // SRATIONAL
        case 12: // DOUBLE
        case 16: // LONG8
        case 17: // SLONG8
        case 18: // IFD8
            return 8;
        default:
            return 0;
    }
}

std::uint16_t read_u16(const std::uint8_t* data, bool little) {
    if (little) {
        return static_cast<std::uint16_t>(data[0] | (data[1] << 8));
    }
    return static_cast<std::uint16_t>((data[0] << 8) | data[1]);
}

std::uint32_t read_u32(const std::uint8_t* data, bool little) {
    if (little) {
        return static_cast<std::uint32_t>(data[0]) |
               (static_cast<std::uint32_t>(data[1]) << 8) |
               (static_cast<std::uint32_t>(data[2]) << 16) |
               (static_cast<std::uint32_t>(data[3]) << 24);
    }
    return (static_cast<std::uint32_t>(data[0]) << 24) |
           (static_cast<std::uint32_t>(data[1]) << 16) |
           (static_cast<std::uint32_t>(data[2]) << 8) |
           static_cast<std::uint32_t>(data[3]);
}

bool token_to_json(const char* text, JsonValue& out) {
    bool integral = true;
    for (const char* p = text; *p != '\0'; ++p) {
        if (*p == '.' || *p == 'e' || *p == 'E') {
            integral = false;
            break;
        }
    }
    if (integral) {
        errno = 0;
        char* end = nullptr;
        const long long value = std::strtoll(text, &end, 10);
        if (errno == 0 && end != text && *end == '\0') {
            out = jv_int(value);
            return true;
        }
    }
    const double value = std::strtod(text, nullptr);
    if (!std::isfinite(value)) return false;
    out = jv_double(value);
    return true;
}

// ExifTool GetRational64u / GetRational64s: sprintf("%.10g", num/den);
// a zero denominator prints "inf" (non-zero numerator) or "undef".
bool rational_to_json(long long num, long long den, JsonValue& out) {
    if (den == 0) {
        out = jv_string(num != 0 ? "inf" : "undef");
        return true;
    }
    char buffer[64];
    std::snprintf(buffer, sizeof buffer, "%.10g",
                  static_cast<double>(num) / static_cast<double>(den));
    return token_to_json(buffer, out);
}

void exif_callback(void* context, int tag, int type, int len, unsigned int ord, void* ifp,
                   INT64 /*base*/) {
    int field = -1;
    if (tag == 0x829a) field = 0;       // ExposureTime
    else if (tag == 0x829d) field = 1;  // FNumber
    else if (tag == 0x8827) field = 2;  // ISO
    if (field < 0) return;
    ExifFields* fields = static_cast<ExifFields*>(context);
    if (fields == nullptr || fields->has[field] || len < 1) return;
    const int unit = unit_size(type);
    if (unit <= 0 || unit > 8) return;
    LibRaw_abstract_datastream* stream = static_cast<LibRaw_abstract_datastream*>(ifp);
    if (stream == nullptr) return;
    std::uint8_t bytes[8] = {0, 0, 0, 0, 0, 0, 0, 0};
    for (int i = 0; i < unit; ++i) {
        const int c = stream->get_char();
        if (c < 0) return;
        bytes[i] = static_cast<std::uint8_t>(c);
    }
    const bool little = ord == 0x4949;
    JsonValue value;
    bool ok = true;
    if (type == 5 || type == 10) {
        const std::uint32_t num = read_u32(bytes, little);
        const std::uint32_t den = read_u32(bytes + 4, little);
        if (type == 5) {
            ok = rational_to_json(static_cast<long long>(num),
                                  static_cast<long long>(den), value);
        } else {
            ok = rational_to_json(static_cast<long long>(static_cast<std::int32_t>(num)),
                                  static_cast<long long>(static_cast<std::int32_t>(den)),
                                  value);
        }
    } else if (type == 1) {
        value = jv_int(bytes[0]);
    } else if (type == 6) {
        value = jv_int(static_cast<std::int8_t>(bytes[0]));
    } else if (type == 3) {
        value = jv_int(read_u16(bytes, little));
    } else if (type == 8) {
        value = jv_int(static_cast<std::int16_t>(read_u16(bytes, little)));
    } else if (type == 4) {
        value = jv_int(read_u32(bytes, little));
    } else if (type == 9) {
        value = jv_int(static_cast<std::int32_t>(read_u32(bytes, little)));
    } else if (type == 11) {
        const std::uint32_t bits = read_u32(bytes, little);
        float number;
        std::memcpy(&number, &bits, sizeof number);
        if (!std::isfinite(static_cast<double>(number))) return;
        value = jv_double(static_cast<double>(number));
    } else if (type == 12) {
        std::uint64_t bits = 0;
        for (int i = 0; i < 8; ++i) {
            const int index = little ? 7 - i : i;
            bits |= static_cast<std::uint64_t>(bytes[index]) << (8 * i);
        }
        double number;
        std::memcpy(&number, &bits, sizeof number);
        if (!std::isfinite(number)) return;
        value = jv_double(number);
    } else {
        ok = false;
    }
    if (!ok) return;
    fields->has[field] = true;
    fields->value[field] = std::move(value);
}

JsonValue null_record() {
    JsonValue record;
    record.kind = JsonValue::Kind::Object;
    record.object["exposure_s"] = jv_null();
    record.object["iso"] = jv_null();
    record.object["f_number"] = jv_null();
    return record;
}

JsonValue value_record(const ExifFields& fields) {
    JsonValue record;
    record.kind = JsonValue::Kind::Object;
    record.object["exposure_s"] = fields.has[0] ? fields.value[0] : jv_null();
    record.object["iso"] = fields.has[2] ? fields.value[2] : jv_null();
    record.object["f_number"] = fields.has[1] ? fields.value[1] : jv_null();
    return record;
}

}  // namespace

std::string read_exif_json(const std::string& request_json) {
    JsonValue request;
    try {
        request = parse_json(request_json);
    } catch (const std::exception& e) {
        throw RawError(SC_ERR_INVALID, std::string("request_json: ") + e.what());
    }
    std::vector<std::string> paths;
    int threads = 0;
    if (request.kind == JsonValue::Kind::Array) {
        for (const JsonValue& item : request.array) {
            if (item.kind != JsonValue::Kind::String) {
                throw RawError(SC_ERR_INVALID, "request_json: expected path strings");
            }
            paths.push_back(item.string);
        }
    } else if (request.kind == JsonValue::Kind::Object) {
        const JsonValue* list = request.find("paths");
        if (list == nullptr || list->kind != JsonValue::Kind::Array) {
            throw RawError(SC_ERR_INVALID, "request_json: missing paths array");
        }
        for (const JsonValue& item : list->array) {
            if (item.kind != JsonValue::Kind::String) {
                throw RawError(SC_ERR_INVALID, "request_json: expected path strings");
            }
            paths.push_back(item.string);
        }
        if (const JsonValue* t = request.find("threads")) {
            if (t->kind == JsonValue::Kind::Int) {
                threads = static_cast<int>(t->integer);
            } else if (t->kind != JsonValue::Kind::Null) {
                throw RawError(SC_ERR_INVALID, "request_json: threads must be an integer");
            }
        }
    } else {
        throw RawError(SC_ERR_INVALID, "request_json: expected an array or an object");
    }
    if (paths.empty()) return "{}";

    const std::size_t count = paths.size();
    std::vector<ExifFields> fields(count);
    std::atomic<bool> unreadable{false};
    int workers = threads > 0 ? threads : static_cast<int>(scan_workers());
    workers = std::max(1, std::min<int>(workers, static_cast<int>(count)));
    std::atomic<std::size_t> next{0};
    auto run = [&]() {
        for (;;) {
            const std::size_t i = next.fetch_add(1, std::memory_order_relaxed);
            if (i >= count) break;
            FILE* file = std::fopen(paths[i].c_str(), "rb");
            if (file == nullptr) {
                unreadable.store(true);
                continue;
            }
            std::fclose(file);
            try {
                // LibRaw's object is several hundred KiB; keep it off the thread stack.
                auto lr = std::make_unique<LibRaw>();
                lr->set_exifparser_handler(exif_callback, &fields[i]);
                lr->open_file(paths[i].c_str());
            } catch (...) {
            }
        }
    };
    if (workers <= 1) {
        run();
    } else {
        std::vector<std::thread> pool;
        pool.reserve(static_cast<std::size_t>(workers));
        for (int w = 0; w < workers; ++w) pool.emplace_back(run);
        for (std::thread& thread : pool) thread.join();
    }

    const bool missing = unreadable.load();
    JsonValue root;
    root.kind = JsonValue::Kind::Object;
    for (std::size_t i = 0; i < count; ++i) {
        root.object[paths[i]] = missing ? null_record() : value_record(fields[i]);
    }
    return dump_json(root);
}

}  // namespace raw
}  // namespace scancore
