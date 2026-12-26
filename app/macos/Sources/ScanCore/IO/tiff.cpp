#include "scancore/io.hpp"
#include "../parallel.hpp"

#include <zlib.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <limits>
#include <map>
#include <string>
#include <vector>

namespace scancore {
namespace {

// tifffile writes this Software tag; matching it keeps native TIFF bytes
// identical to a TIFF written by tifffile.
constexpr const char* kSoftware = "tifffile.py";

std::vector<std::uint8_t> read_file_bytes(const std::string& path,
                                          const char* what) {
    std::ifstream in(path, std::ios::binary);
    if (!in) {
        throw IoError(std::string("cannot open ") + what + ": " + path);
    }
    in.seekg(0, std::ios::end);
    std::streamoff size = in.tellg();
    if (size < 0) {
        throw IoError(std::string("cannot read ") + what + ": " + path);
    }
    in.seekg(0, std::ios::beg);
    std::vector<std::uint8_t> data(static_cast<std::size_t>(size));
    if (size > 0 && !in.read(reinterpret_cast<char*>(data.data()), size)) {
        throw IoError(std::string("cannot read ") + what + ": " + path);
    }
    return data;
}

void append_u16(std::vector<std::uint8_t>& out, std::uint16_t value) {
    out.push_back(static_cast<std::uint8_t>(value & 0xffu));
    out.push_back(static_cast<std::uint8_t>((value >> 8) & 0xffu));
}

void append_u32(std::vector<std::uint8_t>& out, std::uint32_t value) {
    out.push_back(static_cast<std::uint8_t>(value & 0xffu));
    out.push_back(static_cast<std::uint8_t>((value >> 8) & 0xffu));
    out.push_back(static_cast<std::uint8_t>((value >> 16) & 0xffu));
    out.push_back(static_cast<std::uint8_t>((value >> 24) & 0xffu));
}

bool host_is_little_endian() {
    const std::uint16_t one = 1;
    return *reinterpret_cast<const std::uint8_t*>(&one) == 1;
}

struct IfdEntry {
    std::uint16_t type = 0;
    std::uint32_t count = 0;
    // Absolute file offset of the 4-byte value/offset field.
    std::uint32_t field_pos = 0;
};

class TiffReader {
public:
    explicit TiffReader(std::vector<std::uint8_t> bytes)
        : data_(std::move(bytes)) {}

    TiffImage decode(const std::string& path) {
        if (data_.size() < 8) {
            throw IoError("TIFF: file too short: " + path);
        }
        if (data_[0] == 'I' && data_[1] == 'I') {
            little_ = true;
        } else if (data_[0] == 'M' && data_[1] == 'M') {
            little_ = false;
        } else {
            throw IoError("TIFF: bad byte order mark: " + path);
        }
        const std::uint16_t magic = get16(2, path);
        if (magic == 43) {
            throw IoError("TIFF: BigTIFF is not supported: " + path);
        }
        if (magic != 42) {
            throw IoError("TIFF: bad magic number: " + path);
        }
        const std::uint32_t ifd = get32(4, path);
        need(ifd, 2, path);
        const std::uint16_t count = get16(ifd, path);
        const std::uint64_t entries_end =
            static_cast<std::uint64_t>(ifd) + 2 +
            static_cast<std::uint64_t>(count) * 12;
        if (entries_end > data_.size()) {
            throw IoError("TIFF: truncated IFD: " + path);
        }
        for (std::uint32_t i = 0; i < count; ++i) {
            const std::uint32_t pos =
                ifd + 2 + i * 12;
            IfdEntry entry;
            const std::uint16_t tag = get16(pos, path);
            entry.type = get16(pos + 2, path);
            entry.count = get32(pos + 4, path);
            entry.field_pos = pos + 8;
            tags_[tag] = entry;
        }

        const std::uint32_t width = scalar_u32(256, path);
        const std::uint32_t height = scalar_u32(257, path);
        const std::uint32_t samples = scalar_u32(277, path);
        if (samples != 3) {
            throw IoError("TIFF: unsupported SamplesPerPixel " +
                          std::to_string(samples) + " (only 3 is supported): " +
                          path);
        }
        const std::vector<std::uint32_t> bits = u32_list(258, path);
        if (bits.size() != 3 || bits[0] != 16 || bits[1] != 16 ||
            bits[2] != 16) {
            throw IoError("TIFF: only 16-bit RGB is supported: " + path);
        }
        const std::uint32_t compression = scalar_u32(259, path);
        if (compression != 1) {
            throw IoError("TIFF: unsupported compression " +
                          std::to_string(compression) +
                          " (only uncompressed is supported): " + path);
        }
        const std::uint32_t photometric = scalar_u32(262, path);
        if (photometric != 2) {
            throw IoError("TIFF: unsupported photometric " +
                          std::to_string(photometric) +
                          " (only RGB is supported): " + path);
        }
        const auto planar_it = tags_.find(284);
        if (planar_it != tags_.end()) {
            const std::uint32_t planar = scalar_u32(284, path);
            if (planar != 1) {
                throw IoError("TIFF: unsupported planar configuration " +
                              std::to_string(planar) +
                              " (only contiguous is supported): " + path);
            }
        }
        const std::vector<std::uint32_t> strip_offsets = u32_list(273, path);
        const std::vector<std::uint32_t> strip_counts = u32_list(279, path);
        if (strip_offsets.empty() ||
            strip_offsets.size() != strip_counts.size()) {
            throw IoError("TIFF: missing or mismatched strip tables: " + path);
        }
        std::uint32_t rows_per_strip = height;
        if (tags_.count(278)) {
            rows_per_strip = scalar_u32(278, path);
        }
        if (rows_per_strip == 0) {
            throw IoError("TIFF: RowsPerStrip is zero: " + path);
        }
        if (width == 0 || height == 0) {
            throw IoError("TIFF: empty image: " + path);
        }
        const std::uint64_t row_bytes64 =
            static_cast<std::uint64_t>(width) * 3 * 2;
        if (row_bytes64 > std::numeric_limits<std::size_t>::max()) {
            throw IoError("TIFF: image too large: " + path);
        }

        TiffImage image;
        image.width = static_cast<int>(width);
        image.height = static_cast<int>(height);
        const std::uint64_t pixels64 =
            static_cast<std::uint64_t>(width) * height;
        if (pixels64 > std::numeric_limits<std::size_t>::max() / 3) {
            throw IoError("TIFF: image too large: " + path);
        }
        image.rgb.assign(static_cast<std::size_t>(pixels64) * 3, 0);

        std::uint32_t row = 0;
        for (std::size_t s = 0; s < strip_offsets.size() && row < height; ++s) {
            const std::uint32_t rows_here =
                std::min<std::uint32_t>(rows_per_strip, height - row);
            const std::uint64_t expected64 =
                static_cast<std::uint64_t>(rows_here) * row_bytes64;
            if (expected64 > strip_counts[s]) {
                throw IoError("TIFF: strip byte count too small: " + path);
            }
            const std::uint64_t end64 =
                static_cast<std::uint64_t>(strip_offsets[s]) +
                strip_counts[s];
            if (end64 > data_.size()) {
                throw IoError("TIFF: strip out of range: " + path);
            }
            for (std::uint32_t r = 0; r < rows_here; ++r) {
                const std::uint64_t strip_row =
                    static_cast<std::uint64_t>(strip_offsets[s]) +
                    static_cast<std::uint64_t>(r) * row_bytes64;
                for (std::uint32_t x = 0; x < width; ++x) {
                    for (std::uint32_t c = 0; c < 3; ++c) {
                        const std::uint64_t at =
                            strip_row + (static_cast<std::uint64_t>(x) * 3 + c) *
                                            2;
                        image.rgb[(static_cast<std::uint64_t>(row + r) *
                                       width +
                                   x) *
                                      3 +
                                  c] = get16(at, path);
                    }
                }
            }
            row += rows_here;
        }
        if (row != height) {
            throw IoError("TIFF: not enough strip rows: " + path);
        }
        const auto icc_it = tags_.find(34675);
        if (icc_it != tags_.end()) {
            const std::uint32_t n = icc_it->second.count;
            if (n > 0) {
                const std::uint64_t start =
                    value_location(icc_it->second, n, 1, path);
                if (start + n > data_.size()) {
                    throw IoError("TIFF: ICC profile out of range: " + path);
                }
                image.icc_profile.assign(
                    data_.begin() + static_cast<std::ptrdiff_t>(start),
                    data_.begin() + static_cast<std::ptrdiff_t>(start + n));
            }
        }
        return image;
    }

private:
    std::vector<std::uint8_t> data_;
    bool little_ = true;
    std::map<std::uint16_t, IfdEntry> tags_;

    void need(std::uint64_t pos, std::uint64_t count,
              const std::string& path) const {
        if (count > data_.size() || pos > data_.size() - count) {
            throw IoError("TIFF: truncated file: " + path);
        }
    }

    std::uint16_t get16(std::uint64_t pos, const std::string& path) const {
        need(pos, 2, path);
        const std::uint8_t* p = data_.data() + pos;
        if (little_) {
            return static_cast<std::uint16_t>(
                static_cast<std::uint16_t>(p[0]) |
                (static_cast<std::uint16_t>(p[1]) << 8));
        }
        return static_cast<std::uint16_t>(
            static_cast<std::uint16_t>(p[1]) |
            (static_cast<std::uint16_t>(p[0]) << 8));
    }

    std::uint32_t get32(std::uint64_t pos, const std::string& path) const {
        need(pos, 4, path);
        const std::uint8_t* p = data_.data() + pos;
        if (little_) {
            return static_cast<std::uint32_t>(p[0]) |
                   (static_cast<std::uint32_t>(p[1]) << 8) |
                   (static_cast<std::uint32_t>(p[2]) << 16) |
                   (static_cast<std::uint32_t>(p[3]) << 24);
        }
        return static_cast<std::uint32_t>(p[3]) |
               (static_cast<std::uint32_t>(p[2]) << 8) |
               (static_cast<std::uint32_t>(p[1]) << 16) |
               (static_cast<std::uint32_t>(p[0]) << 24);
    }

    std::uint64_t type_size(std::uint16_t type, const std::string& path) const {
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
                return 8;
            default:
                throw IoError("TIFF: unsupported field type " +
                              std::to_string(type) + ": " + path);
        }
    }

    std::uint64_t value_location(const IfdEntry& entry, std::uint64_t count,
                                 std::uint64_t unit,
                                 const std::string& path) const {
        const std::uint64_t total = count * unit * type_size(entry.type, path);
        if (total <= 4) {
            return entry.field_pos;
        }
        const std::uint64_t offset = get32(entry.field_pos, path);
        if (offset > data_.size() || total > data_.size() - offset) {
            throw IoError("TIFF: tag value out of range: " + path);
        }
        return offset;
    }

    const IfdEntry& find_tag(std::uint16_t tag,
                             const std::string& path) const {
        const auto it = tags_.find(tag);
        if (it == tags_.end()) {
            throw IoError("TIFF: missing tag " + std::to_string(tag) + ": " +
                          path);
        }
        return it->second;
    }

    std::uint32_t scalar_u32(std::uint16_t tag,
                             const std::string& path) const {
        const IfdEntry& entry = find_tag(tag, path);
        if (entry.count < 1) {
            throw IoError("TIFF: tag " + std::to_string(tag) +
                          " is empty: " + path);
        }
        const std::uint64_t start = value_location(entry, 1, 1, path);
        if (entry.type == 3) {
            return get16(start, path);
        }
        if (entry.type == 4) {
            return get32(start, path);
        }
        throw IoError("TIFF: tag " + std::to_string(tag) +
                      " has unexpected type " + std::to_string(entry.type) +
                      ": " + path);
    }

    std::vector<std::uint32_t> u32_list(std::uint16_t tag,
                                        const std::string& path) const {
        const IfdEntry& entry = find_tag(tag, path);
        std::vector<std::uint32_t> out;
        if (entry.type != 3 && entry.type != 4) {
            throw IoError("TIFF: tag " + std::to_string(tag) +
                          " has unexpected type " + std::to_string(entry.type) +
                          ": " + path);
        }
        const std::uint64_t unit = entry.type == 3 ? 2 : 4;
        if (entry.count > 0) {
            const std::uint64_t start = value_location(entry, entry.count, 1,
                                                       path);
            const std::uint64_t total =
                static_cast<std::uint64_t>(entry.count) * unit;
            need(start, total, path);
            out.reserve(entry.count);
            for (std::uint32_t i = 0; i < entry.count; ++i) {
                if (entry.type == 3) {
                    out.push_back(get16(start + static_cast<std::uint64_t>(i) *
                                                  2,
                                       path));
                } else {
                    out.push_back(get32(start + static_cast<std::uint64_t>(i) *
                                                  4,
                                       path));
                }
            }
        }
        return out;
    }
};

}  // namespace

std::vector<std::uint8_t> read_icc_profile(const std::string& path) {
    return read_file_bytes(path, "ICC profile");
}

std::uint16_t float_to_u16(double value) {
    if (value != value) {
        return 0;
    }
    double clipped = value;
    if (clipped < 0.0) {
        clipped = 0.0;
    } else if (clipped > 1.0) {
        clipped = 1.0;
    }
    const double scaled = clipped * 65535.0;
    if (scaled <= 0.0) {
        return 0;
    }
    if (scaled >= 65535.0) {
        return 65535;
    }
    const double rounded = std::nearbyint(scaled);
    return static_cast<std::uint16_t>(rounded);
}

std::vector<std::uint16_t> to_u16_pixels(const double* rgb, std::size_t count) {
    std::vector<std::uint16_t> out;
    out.reserve(count);
    for (std::size_t i = 0; i < count; ++i) {
        out.push_back(float_to_u16(rgb[i]));
    }
    return out;
}

namespace {

std::vector<std::uint8_t> compress_strip(const std::uint16_t* rgb, std::size_t rows,
                                         std::size_t stride, int level) {
    std::vector<std::uint16_t> predicted(rows * stride);
    for (std::size_t y = 0; y < rows; ++y) {
        const auto* src = rgb + y * stride;
        auto* dst = predicted.data() + y * stride;
        std::copy_n(src, 3, dst);
        for (std::size_t i = 3; i < stride; ++i) dst[i] = src[i] - src[i - 3];
    }
    if (!host_is_little_endian()) {
        for (auto& value : predicted) value = (value << 8) | (value >> 8);
    }
    const uLong size = predicted.size() * 2;
    uLongf length = compressBound(size);
    std::vector<std::uint8_t> result(length);
    if (compress2(result.data(), &length, reinterpret_cast<const Bytef*>(predicted.data()),
                  size, level) != Z_OK) throw IoError("TIFF: zlib compression failed");
    result.resize(length);
    return result;
}

void emit_tiff(const std::string& path, const std::uint16_t* rgb, int height, int width,
               const std::vector<std::uint8_t>& icc_profile, int level) {
    if (height <= 0 || width <= 0) {
        throw IoError("TIFF: image dimensions must be positive");
    }
    if (rgb == nullptr) {
        throw IoError("TIFF: null pixel data");
    }
    const std::uint64_t byte_count64 =
        static_cast<std::uint64_t>(width) * static_cast<std::uint64_t>(height) *
        3 * 2;
    if (byte_count64 > std::numeric_limits<std::uint32_t>::max()) {
        throw IoError("TIFF: image too large for classic TIFF: " + path);
    }
    const std::uint32_t byte_count = static_cast<std::uint32_t>(byte_count64);

    std::vector<std::uint8_t> software;
    for (const char* p = kSoftware; *p != '\0'; ++p) {
        software.push_back(static_cast<std::uint8_t>(*p));
    }
    software.push_back(0);

    const std::uint32_t ifd_offset = 8;
    const bool zip = level != 0;
    const std::uint32_t strip_rows = zip ? 16 : height;
    const std::uint32_t strips = (height + strip_rows - 1) / strip_rows;
    const std::uint16_t entry_count = zip ? 16 : 15;
    const std::uint32_t out_start =
        ifd_offset + 2 + static_cast<std::uint32_t>(entry_count) * 12 + 4;
    std::uint32_t next = out_start;
    auto alloc = [&next](std::uint32_t bytes) {
        const std::uint32_t at = next;
        next += bytes;
        return at;
    };
    const std::uint32_t bits_off = alloc(6);
    const std::uint32_t xres_off = alloc(8);
    const std::uint32_t yres_off = alloc(8);
    const std::uint32_t software_off =
        alloc(static_cast<std::uint32_t>(software.size()));
    const std::uint32_t icc_off =
        icc_profile.empty()
            ? 0
            : alloc(static_cast<std::uint32_t>(icc_profile.size()));
    const auto offsets = strips > 1 ? alloc(strips * 4) : 0;
    const auto lengths = strips > 1 ? alloc(strips * 4) : 0;
    const std::uint32_t pad = (16u - (next % 16u)) % 16u;
    const std::uint64_t pixel_off64 = static_cast<std::uint64_t>(next) + pad;
    if (pixel_off64 + byte_count64 >
        std::numeric_limits<std::uint32_t>::max()) {
        throw IoError("TIFF: file too large for classic TIFF: " + path);
    }
    const std::uint32_t pixel_off = static_cast<std::uint32_t>(pixel_off64);

    std::vector<std::uint8_t> bytes;
    bytes.reserve(pixel_off);
    bytes.push_back('I');
    bytes.push_back('I');
    append_u16(bytes, 42);
    append_u32(bytes, ifd_offset);
    append_u16(bytes, entry_count);

    struct Entry {
        std::uint16_t tag;
        std::uint16_t type;
        std::uint32_t count;
        std::uint32_t value;
    };
    const Entry entries[] = {
        {256, 4, 1, static_cast<std::uint32_t>(width)},
        {257, 4, 1, static_cast<std::uint32_t>(height)},
        {258, 3, 3, bits_off},
        {259, 3, 1, zip ? 8u : 1u},
        {262, 3, 1, 2},
        {273, 4, strips, strips > 1 ? offsets : pixel_off},
        {277, 3, 1, 3},
        {278, 4, 1, strip_rows},
        {279, 4, strips, strips > 1 ? lengths : byte_count},
        {282, 5, 1, xres_off},
        {283, 5, 1, yres_off},
        {284, 3, 1, 1},
        {296, 3, 1, 1},
        {305, 2, static_cast<std::uint32_t>(software.size()), software_off},
        {317, 3, 1, 2},
        {34675, 7, static_cast<std::uint32_t>(icc_profile.size()),
         icc_profile.empty() ? 0 : icc_off},
    };
    std::size_t inline_length = 0;
    for (const Entry& e : entries) {
        if (!zip && e.tag == 317) continue;
        if (e.tag == 279) inline_length = bytes.size() + 8;
        append_u16(bytes, e.tag);
        append_u16(bytes, e.type);
        append_u32(bytes, e.count);
        append_u32(bytes, e.value);
    }
    append_u32(bytes, 0);

    append_u16(bytes, 16);
    append_u16(bytes, 16);
    append_u16(bytes, 16);
    append_u32(bytes, 1);
    append_u32(bytes, 1);
    append_u32(bytes, 1);
    append_u32(bytes, 1);
    bytes.insert(bytes.end(), software.begin(), software.end());
    bytes.insert(bytes.end(), icc_profile.begin(), icc_profile.end());
    if (strips > 1) bytes.resize(bytes.size() + strips * 8);
    if (bytes.size() != next) {
        throw IoError("TIFF: internal layout error: " + path);
    }
    bytes.resize(static_cast<std::size_t>(pixel_off64), 0);

    std::ofstream out(path, std::ios::binary | std::ios::trunc);
    auto write = [&](const void* data, std::size_t size) {
        if (!out.write(static_cast<const char*>(data), size))
            throw IoError("cannot write TIFF: " + path);
    };
    write(bytes.data(), bytes.size());
    if (!zip) {
        if (host_is_little_endian()) write(rgb, byte_count);
        else {
            for (std::size_t i = 0; i < byte_count / 2; ++i) {
                out.put(static_cast<char>(rgb[i]));
                out.put(static_cast<char>(rgb[i] >> 8));
            }
        }
    } else {
        auto patch = [&](std::size_t at, std::uint32_t value) {
            for (int i = 0; i < 4; ++i) bytes[at + i] = value >> (8 * i);
        };
        std::uint64_t cursor = pixel_off;
        const std::size_t batch = std::min<std::size_t>(strips, scan_workers());
        const std::size_t stride = static_cast<std::size_t>(width) * 3;
        for (std::size_t start = 0; start < strips; start += batch) {
            std::vector<std::vector<std::uint8_t>> packed(std::min(batch, strips - start));
            parallel_for(packed.size(), [&](std::size_t i) {
                const auto y = (start + i) * strip_rows;
                packed[i] = compress_strip(rgb + y * stride,
                    std::min<std::size_t>(strip_rows, height - y), stride, level);
            });
            for (std::size_t i = 0; i < packed.size(); ++i) {
                const auto size = packed[i].size();
                if (cursor + size > std::numeric_limits<std::uint32_t>::max())
                    throw IoError("TIFF: file too large for classic TIFF: " + path);
                const auto delta = (start + i) * 4;
                if (strips > 1) patch(offsets + delta, cursor);
                patch(strips > 1 ? lengths + delta : inline_length, size);
                write(packed[i].data(), size);
                cursor += size;
            }
        }
        out.seekp(0);
        write(bytes.data(), bytes.size());
    }
    out.close();
    if (!out) throw IoError("cannot write TIFF: " + path);
}

}  // namespace

void write_tiff_u16(const std::string& path, const std::uint16_t* rgb, int height, int width,
                    const std::vector<std::uint8_t>& icc_profile) {
    emit_tiff(path, rgb, height, width, icc_profile, 0);
}

void write_tiff_zip(const std::string& path, const std::uint16_t* rgb, int height, int width,
                    const std::vector<std::uint8_t>& icc_profile, int level) {
    emit_tiff(path, rgb, height, width, icc_profile, level);
}

void write_tiff(const std::string& path, const double* rgb, int height,
                int width) {
    if (height <= 0 || width <= 0) {
        throw IoError("TIFF: image dimensions must be positive");
    }
    if (rgb == nullptr) {
        throw IoError("TIFF: null pixel data");
    }
    const std::vector<std::uint8_t> icc = read_icc_profile();
    const std::size_t count = static_cast<std::size_t>(height) *
                              static_cast<std::size_t>(width) * 3;
    const std::vector<std::uint16_t> pixels = to_u16_pixels(rgb, count);
    write_tiff_u16(path, pixels.data(), height, width, icc);
}

void write_tiff_f32(const std::string& path, const float* rgb, int height,
                    int width) {
    if (height <= 0 || width <= 0) {
        throw IoError("TIFF: image dimensions must be positive");
    }
    if (rgb == nullptr) {
        throw IoError("TIFF: null pixel data");
    }
    const std::vector<std::uint8_t> icc = read_icc_profile();
    const std::size_t count = static_cast<std::size_t>(height) *
                              static_cast<std::size_t>(width) * 3;
    std::vector<std::uint16_t> pixels;
    pixels.reserve(count);
    for (std::size_t i = 0; i < count; ++i) {
        pixels.push_back(float_to_u16(static_cast<double>(rgb[i])));
    }
    write_tiff_u16(path, pixels.data(), height, width, icc);
}

TiffImage read_tiff_u16(const std::string& path) {
    TiffReader reader(read_file_bytes(path, "TIFF file"));
    return reader.decode(path);
}

}  // namespace scancore
