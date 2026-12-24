#include "Internal.hpp"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <stdexcept>
#include <string>
#include <vector>

#include "scancore/frame_cache.hpp"
#include "scancore/io.hpp"
#include "scancore/measure.hpp"

namespace scancore {
namespace measure_detail {
namespace {

std::uint32_t load_u32(const std::uint8_t* p) {
    return static_cast<std::uint32_t>(p[0]) | (static_cast<std::uint32_t>(p[1]) << 8) |
           (static_cast<std::uint32_t>(p[2]) << 16) | (static_cast<std::uint32_t>(p[3]) << 24);
}

std::string read_cstring(const std::vector<std::uint8_t>& data, std::size_t& pos) {
    const std::size_t start = pos;
    while (pos < data.size() && data[pos] != 0) ++pos;
    if (pos >= data.size()) throw IoError("EXR: truncated header string");
    std::string out(reinterpret_cast<const char*>(data.data() + start), pos - start);
    ++pos;
    return out;
}

JsonValue empty_object() {
    JsonValue v;
    v.kind = JsonValue::Kind::Object;
    return v;
}

JsonValue parse_object_or_empty(const std::optional<std::string>& text) {
    if (!text) return empty_object();
    try {
        JsonValue parsed = parse_json(*text);
        if (parsed.kind == JsonValue::Kind::Object) return parsed;
    } catch (...) {
    }
    return empty_object();
}

JsonValue merged_meta_from_raw(const std::optional<std::string>& raw) {
    JsonValue meta = parse_object_or_empty(raw);
    const JsonValue* kind = j_find(meta, "kind");
    if (!kind || kind->kind != JsonValue::Kind::String || kind->string != "trichrome_merge") {
        JsonValue foreign;
        foreign.kind = JsonValue::Kind::Object;
        foreign.object["foreign"] = j_bool(true);
        return foreign;
    }
    return meta;
}

std::vector<double> grey_plane(const std::vector<float>& rgb, int height, int width) {
    std::vector<double> grey(static_cast<std::size_t>(height) * width);
    for (std::size_t i = 0; i < grey.size(); ++i) {
        const double r = rgb[i * 3];
        const double g = rgb[i * 3 + 1];
        const double b = rgb[i * 3 + 2];
        grey[i] = ((r + g) + b) / 3.0;
    }
    return grey;
}

LoadPreviewResult preview_from_grey(const std::vector<double>& grey, int h, int w,
                                    int downsample) {
    LoadPreviewResult out;
    out.raw_height = h;
    out.raw_width = w;
    if (downsample <= 0) throw std::invalid_argument("downsample must be positive");
    const int sh = (h + downsample - 1) / downsample;
    const int sw = (w + downsample - 1) / downsample;
    out.height = sh;
    out.width = sw;
    std::vector<double> small;
    small.reserve(static_cast<std::size_t>(sh) * sw);
    for (int y = 0; y < h; y += downsample) {
        for (int x = 0; x < w; x += downsample) {
            small.push_back(grey[static_cast<std::size_t>(y) * w + x]);
        }
    }
    std::vector<double> positive;
    positive.reserve(small.size());
    for (double v : small) {
        if (v > 0) positive.push_back(v);
    }
    double floor_value = 1e-9;
    if (!positive.empty()) {
        const double p = np_percentile(positive, 0.1);
        floor_value = std::max(1e-9, p);
    }
    out.display.resize(small.size());
    for (std::size_t i = 0; i < small.size(); ++i) {
        const double clipped = std::max(small[i], floor_value);
        out.display[i] = std::log10(clipped);
    }
    return out;
}

}  // namespace
}  // namespace measure_detail

using namespace measure_detail;

static std::string lower_suffix(const std::string& path) {
    const std::string name = base_name(path);
    const std::size_t dot = name.rfind('.');
    return dot == std::string::npos ? "" : lower_ascii(name.substr(dot));
}

ExrHeader read_exr_header(const std::string& path) {
    std::ifstream in(path, std::ios::binary);
    if (!in) throw IoError("cannot open EXR file: " + path);
    std::vector<std::uint8_t> data((std::istreambuf_iterator<char>(in)),
                                   std::istreambuf_iterator<char>());
    if (data.size() < 8) throw IoError("EXR: file too short: " + path);
    if (load_u32(data.data()) != 0x01312f76u) throw IoError("EXR: bad magic number: " + path);
    const std::uint32_t version = load_u32(data.data() + 4) & 0xffu;
    if (version != 2u) throw IoError("EXR: unsupported file version: " + path);
    ExrHeader header;
    std::size_t pos = 8;
    while (true) {
        if (pos >= data.size()) throw IoError("EXR: truncated header: " + path);
        if (data[pos] == 0) {
            ++pos;
            break;
        }
        const std::string name = read_cstring(data, pos);
        const std::string type = read_cstring(data, pos);
        if (pos + 4 > data.size()) throw IoError("EXR: truncated header: " + path);
        const std::uint32_t size = load_u32(data.data() + pos);
        pos += 4;
        if (pos + size > data.size()) throw IoError("EXR: truncated header: " + path);
        ExrAttribute attr;
        attr.type = type;
        attr.raw.assign(data.begin() + static_cast<std::ptrdiff_t>(pos),
                        data.begin() + static_cast<std::ptrdiff_t>(pos + size));
        if (type == "string") {
            attr.string_value.assign(reinterpret_cast<const char*>(data.data() + pos), size);
        }
        pos += size;
        header[name] = std::move(attr);
    }
    return header;
}

RgbImage read_exr_rgb(const std::string& path) {
    ExrImage image = read_exr_f32(path);
    RgbImage out;
    out.height = image.height;
    out.width = image.width;
    out.rgb = std::move(image.rgb);
    return out;
}

namespace {

float frame_cache_half_float(std::uint16_t h) {
    std::uint32_t sign = static_cast<std::uint32_t>(h >> 15) << 31;
    std::uint32_t exp = (h >> 10) & 0x1fu;
    std::uint32_t mant = h & 0x3ffu;
    std::uint32_t bits;
    if (exp == 0) {
        if (mant == 0) {
            bits = sign;
        } else {
            int e = -14;
            while ((mant & 0x400u) == 0) {
                mant <<= 1;
                --e;
            }
            mant &= 0x3ffu;
            bits = sign | (static_cast<std::uint32_t>(e + 127) << 23) | (mant << 13);
        }
    } else if (exp == 0x1fu) {
        bits = sign | 0x7f800000u | (mant << 13);
    } else {
        bits = sign | ((exp + 112u) << 23) | (mant << 13);
    }
    float value;
    std::memcpy(&value, &bits, sizeof(value));
    return value;
}

RgbImage read_frame_cache_rgb(const std::string& path) {
    const FrameCacheView view = FrameCacheView::open(path);
    const FrameCacheHeader& header = view.header();
    if (header.channels != 3) {
        throw IoError("frame cache: expected three channels");
    }
    if (header.height <= 0 || header.width <= 0) {
        throw IoError("empty frame cache");
    }
    RgbImage out;
    out.height = header.height;
    out.width = header.width;
    const std::size_t count =
        static_cast<std::size_t>(header.height) * header.width * 3;
    out.rgb.resize(count);
    if (header.pixel_type == FramePixelType::Half) {
        const std::uint16_t* bits = view.half();
        for (std::size_t i = 0; i < count; ++i) out.rgb[i] = frame_cache_half_float(bits[i]);
    } else if (header.pixel_type == FramePixelType::Float32) {
        const float* values = view.floats();
        std::copy(values, values + count, out.rgb.begin());
    } else {
        const double* values = view.doubles();
        for (std::size_t i = 0; i < count; ++i) out.rgb[i] = static_cast<float>(values[i]);
    }
    return out;
}

}  // namespace

MergedArrays read_merged_arrays(const std::string& path) {
    MergedArrays out;
    if (lower_suffix(path) == ".frame") {
        const FrameCacheView view = FrameCacheView::open(path);
        const std::string& meta = view.header().capture_metadata;
        std::optional<std::string> raw_meta;
        if (!meta.empty()) raw_meta = meta;
        out.image = read_frame_cache_rgb(path);
        out.meta = merged_meta_from_raw(raw_meta);
        return out;
    }
    if (lower_suffix(path) == ".exr") {
        ExrImage image = read_exr_f32(path);
        out.image.height = image.height;
        out.image.width = image.width;
        out.image.rgb = std::move(image.rgb);
        std::optional<std::string> raw_meta;
        const auto it = image.header.find("capture_metadata");
        if (it != image.header.end() && it->second.type == "string") {
            raw_meta = it->second.string_value;
        }
        out.meta = merged_meta_from_raw(raw_meta);
        return out;
    }
    TiffImage tiff = read_tiff_u16(path);
    out.image.height = tiff.height;
    out.image.width = tiff.width;
    out.image.rgb.resize(tiff.rgb.size());
    for (std::size_t i = 0; i < tiff.rgb.size(); ++i) {
        out.image.rgb[i] = static_cast<float>(tiff.rgb[i]);
    }
    out.meta = merged_meta_from_raw(read_tiff_description(path));
    return out;
}

JsonValue merged_frame_meta(const std::string& path) {
    try {
        const std::string suffix = lower_suffix(path);
        std::optional<std::string> raw;
        if (suffix == ".exr") {
            ExrHeader header = read_exr_header(path);
            const auto it = header.find("capture_metadata");
            if (it != header.end() && it->second.type == "string") {
                raw = it->second.string_value;
            }
        } else if (suffix == ".frame") {
            const FrameCacheHeader header = read_frame_cache_header(path);
            if (!header.capture_metadata.empty()) raw = header.capture_metadata;
        } else if (suffix == ".tif" || suffix == ".tiff") {
            raw = read_tiff_description(path);
        } else {
            return empty_object();
        }
        return parse_object_or_empty(raw);
    } catch (...) {
        return JsonValue();
    }
}

JsonValue merged_frame_exposures(const std::string& path) {
    const JsonValue meta = merged_frame_meta(path);
    const JsonValue* exp = j_find(meta, "exposure_s");
    JsonValue out;
    out.kind = JsonValue::Kind::Object;
    bool exp_usable = exp && exp->kind == JsonValue::Kind::Object;
    if (exp_usable) {
        // `or {}`: an empty dict is falsy.
        exp_usable = !exp->object.empty();
    }
    for (int c = 0; c < 3; ++c) {
        const std::string ch(1, kChannels[c]);
        const JsonValue* value = exp_usable ? j_find(*exp, ch) : nullptr;
        out.object[ch] = value ? *value : JsonValue();
    }
    return out;
}

LoadPreviewResult load_preview(const std::string& path, int downsample) {
    const std::string suffix = lower_suffix(path);
    if (suffix == ".exr") {
        RgbImage rgb = read_exr_rgb(path);
        return preview_from_grey(grey_plane(rgb.rgb, rgb.height, rgb.width), rgb.height,
                                 rgb.width, downsample);
    }
    if (suffix == ".frame") {
        RgbImage rgb = read_frame_cache_rgb(path);
        return preview_from_grey(grey_plane(rgb.rgb, rgb.height, rgb.width), rgb.height,
                                 rgb.width, downsample);
    }
    if (suffix == ".tif" || suffix == ".tiff") {
        TiffImage tiff = read_tiff_u16(path);
        std::vector<float> rgb(tiff.rgb.size());
        for (std::size_t i = 0; i < tiff.rgb.size(); ++i) {
            rgb[i] = static_cast<float>(tiff.rgb[i]);
        }
        return preview_from_grey(grey_plane(rgb, tiff.height, tiff.width), tiff.height,
                                 tiff.width, downsample);
    }
    throw MeasureError(MeasureError::Kind::Fatal,
                       "load_preview: raw previews need decoded mosaic values");
}

LoadPreviewResult load_preview_mosaic(const std::uint16_t* values, int height, int width,
                                      double black_mean, int downsample) {
    std::vector<double> grey(static_cast<std::size_t>(height) * width);
    for (std::size_t i = 0; i < grey.size(); ++i) {
        grey[i] = static_cast<double>(values[i]) - black_mean;
    }
    return preview_from_grey(grey, height, width, downsample);
}

}  // namespace scancore
