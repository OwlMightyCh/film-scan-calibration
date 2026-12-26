#include "scancore/exr_write.hpp"

#include "scancore/io.hpp"

#include <compression.h>
#include <zlib.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <exception>
#include <fstream>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace scancore {
namespace {

constexpr std::uint32_t kExrMagic = 0x01312f76u;
constexpr int kLinesPerBlock = 16;
constexpr char kTypeScanline[] = "scanlineimage";

void put_u32(std::vector<std::uint8_t>& out, std::uint32_t value) {
    for (int i = 0; i < 4; ++i) out.push_back(static_cast<std::uint8_t>((value >> (8 * i)) & 0xffu));
}

void put_i32(std::vector<std::uint8_t>& out, std::int32_t value) {
    put_u32(out, static_cast<std::uint32_t>(value));
}

void put_u64(std::vector<std::uint8_t>& out, std::uint64_t value) {
    for (int i = 0; i < 8; ++i) out.push_back(static_cast<std::uint8_t>((value >> (8 * i)) & 0xffu));
}

void put_f32(std::vector<std::uint8_t>& out, float value) {
    std::uint32_t bits;
    std::memcpy(&bits, &value, sizeof bits);
    put_u32(out, bits);
}

void put_cstring(std::vector<std::uint8_t>& out, const char* text) {
    while (*text) out.push_back(static_cast<std::uint8_t>(*text++));
    out.push_back(0);
}

void put_attribute(std::vector<std::uint8_t>& header, const char* name, const char* type,
                   const std::vector<std::uint8_t>& value) {
    put_cstring(header, name);
    put_cstring(header, type);
    put_u32(header, static_cast<std::uint32_t>(value.size()));
    header.insert(header.end(), value.begin(), value.end());
}

void put_string_attribute(std::vector<std::uint8_t>& header, const char* name,
                          const std::string& text) {
    std::vector<std::uint8_t> value(text.begin(), text.end());
    put_attribute(header, name, "string", value);
}

void put_box2i_attribute(std::vector<std::uint8_t>& header, const char* name, int width,
                         int height) {
    std::vector<std::uint8_t> value;
    put_i32(value, 0);
    put_i32(value, 0);
    put_i32(value, width - 1);
    put_i32(value, height - 1);
    put_attribute(header, name, "box2i", value);
}

void put_float_attribute(std::vector<std::uint8_t>& header, const char* name, float value) {
    std::vector<std::uint8_t> bytes;
    put_f32(bytes, value);
    put_attribute(header, name, "float", bytes);
}

std::vector<std::uint8_t> build_header(int width, int height,
                                       const std::string& capture_metadata) {
    std::vector<std::uint8_t> header;
    put_u32(header, kExrMagic);
    put_u32(header, 2u);  // version 2, scanline image

    // Alphabetical order, as OpenEXR writes its header map.
    put_string_attribute(header, "capture_metadata", capture_metadata);

    std::vector<std::uint8_t> chlist;
    for (const char* name : {"B", "G", "R"}) {
        put_cstring(chlist, name);
        put_i32(chlist, 1);  // HALF
        chlist.push_back(0);  // pLinear
        chlist.push_back(0);
        chlist.push_back(0);
        chlist.push_back(0);
        put_i32(chlist, 1);  // xSampling
        put_i32(chlist, 1);  // ySampling
    }
    chlist.push_back(0);
    put_attribute(header, "channels", "chlist", chlist);

    put_attribute(header, "compression", "compression", {3});
    put_box2i_attribute(header, "dataWindow", width, height);
    put_box2i_attribute(header, "displayWindow", width, height);
    put_attribute(header, "lineOrder", "lineOrder", {0});
    put_float_attribute(header, "pixelAspectRatio", 1.0f);
    {
        std::vector<std::uint8_t> center;
        put_f32(center, 0.0f);
        put_f32(center, 0.0f);
        put_attribute(header, "screenWindowCenter", "v2f", center);
    }
    put_float_attribute(header, "screenWindowWidth", 1.0f);
    put_string_attribute(header, "type", kTypeScanline);
    header.push_back(0);
    return header;
}

// OpenEXR ZIP block encoding of the raw block (channels B, G, R per line, low
// bytes then high bytes, delta-encoded with offset 128), then a zlib stream. A
// payload that does not shrink is stored raw (the reader treats size == raw
// length as raw).
std::vector<std::uint8_t> compress_block(const std::uint8_t* raw, std::size_t n,
                                         std::vector<std::uint8_t>& encoded,
                                         std::vector<std::uint8_t>& scratch) {
    encoded.resize(n);
    const std::size_t half = (n + 1) / 2;
    for (std::size_t j = 0; j < n / 2; ++j) {
        encoded[j] = raw[2 * j];
        encoded[half + j] = raw[2 * j + 1];
    }
    if (n % 2) encoded[half - 1] = raw[n - 1];
    std::uint8_t previous = n > 0 ? encoded[0] : 0;
    for (std::size_t i = 1; i < n; ++i) {
        const std::uint8_t value = encoded[i];
        encoded[i] = static_cast<std::uint8_t>(value - previous + 128);
        previous = value;
    }
    // zlib header (deflate, 32K window), the system's deflate encoder, Adler-32.
    std::vector<std::uint8_t> payload(n + 64);
    scratch.resize(compression_encode_scratch_buffer_size(COMPRESSION_ZLIB));
    payload[0] = 0x78;
    payload[1] = 0x5e;
    const std::size_t size = compression_encode_buffer(
        payload.data() + 2, n + 56, encoded.data(), n, scratch.data(), COMPRESSION_ZLIB);
    if (size == 0 || size + 6 >= n) return std::vector<std::uint8_t>(raw, raw + n);
    const uLong check = adler32(adler32(0L, Z_NULL, 0), encoded.data(), static_cast<uInt>(n));
    for (int i = 0; i < 4; ++i) {
        payload[2 + size + static_cast<std::size_t>(i)] =
            static_cast<std::uint8_t>((check >> (24 - 8 * i)) & 0xffu);
    }
    payload.resize(size + 6);
    return payload;
}

void raw_block(const std::uint16_t* half_rgb, int height, int width, int y0,
               std::vector<std::uint8_t>& block) {
    const int lines = std::min(kLinesPerBlock, height - y0);
    block.resize(static_cast<std::size_t>(lines) * static_cast<std::size_t>(width) * 6);
    std::uint8_t* out = block.data();
    for (int li = 0; li < lines; ++li) {
        const std::uint16_t* row =
            half_rgb + static_cast<std::size_t>(y0 + li) * static_cast<std::size_t>(width) * 3;
        // Channel order in the file is B, G, R (chlist alphabetical).
        for (int channel = 2; channel >= 0; --channel) {
            for (int x = 0; x < width; ++x) {
                const std::uint16_t value = row[3 * static_cast<std::size_t>(x) + channel];
                *out++ = static_cast<std::uint8_t>(value & 0xffu);
                *out++ = static_cast<std::uint8_t>(value >> 8);
            }
        }
    }
}

}  // namespace

void write_exr_half_rgb(const std::string& path, const std::uint16_t* half_rgb,
                        int height, int width, const std::string& capture_metadata,
                        int threads) {
    if (height <= 0 || width <= 0) {
        throw IoError("write_exr_half_rgb: empty image");
    }
    if (half_rgb == nullptr) {
        throw IoError("write_exr_half_rgb: null pixel buffer");
    }
    const std::vector<std::uint8_t> header = build_header(width, height, capture_metadata);

    std::ofstream out(path, std::ios::binary | std::ios::trunc);
    if (!out) throw IoError("cannot open EXR for writing: " + path);
    out.write(reinterpret_cast<const char*>(header.data()),
              static_cast<std::streamsize>(header.size()));

    const std::size_t nblocks =
        (static_cast<std::size_t>(height) + kLinesPerBlock - 1) / kLinesPerBlock;
    const std::streamoff table_pos = static_cast<std::streamoff>(header.size());
    const std::vector<std::uint8_t> zeros(nblocks * 8, 0);
    out.write(reinterpret_cast<const char*>(zeros.data()),
              static_cast<std::streamsize>(zeros.size()));
    if (!out) throw IoError("cannot write EXR header: " + path);

    std::vector<std::uint64_t> offsets(nblocks, 0);
    const int workers = std::max(1, threads);
    // Groups bound the compressed data held in memory; a file keeps block order.
    const std::size_t group_size = static_cast<std::size_t>(workers) * 8;
    std::uint64_t position = static_cast<std::uint64_t>(header.size() + zeros.size());
    for (std::size_t first = 0; first < nblocks; first += group_size) {
        const std::size_t count = std::min(group_size, nblocks - first);
        std::vector<std::vector<std::uint8_t>> payloads(count);
        std::atomic<std::size_t> next{0};
        std::exception_ptr error;
        std::mutex error_mutex;
        const auto work = [&]() {
            std::vector<std::uint8_t> raw, encoded, scratch;
            try {
                for (std::size_t i = next.fetch_add(1); i < count; i = next.fetch_add(1)) {
                    raw_block(half_rgb, height, width,
                              static_cast<int>((first + i) * kLinesPerBlock), raw);
                    payloads[i] = compress_block(raw.data(), raw.size(), encoded, scratch);
                }
            } catch (...) {
                next.store(count);
                std::lock_guard<std::mutex> lock(error_mutex);
                if (!error) error = std::current_exception();
            }
        };
        const std::size_t extra = std::min(static_cast<std::size_t>(workers), count) - 1;
        std::vector<std::thread> pool;
        pool.reserve(extra);
        for (std::size_t i = 0; i < extra; ++i) pool.emplace_back(work);
        work();
        for (auto& worker : pool) worker.join();
        if (error) std::rethrow_exception(error);
        for (std::size_t i = 0; i < count; ++i) {
            offsets[first + i] = position;
            std::vector<std::uint8_t> chunk_header;
            put_i32(chunk_header, static_cast<std::int32_t>((first + i) * kLinesPerBlock));
            put_i32(chunk_header, static_cast<std::int32_t>(payloads[i].size()));
            out.write(reinterpret_cast<const char*>(chunk_header.data()),
                      static_cast<std::streamsize>(chunk_header.size()));
            out.write(reinterpret_cast<const char*>(payloads[i].data()),
                      static_cast<std::streamsize>(payloads[i].size()));
            if (!out) throw IoError("cannot write EXR chunk: " + path);
            position += chunk_header.size() + payloads[i].size();
        }
    }

    std::vector<std::uint8_t> table;
    table.reserve(offsets.size() * 8);
    for (std::uint64_t offset : offsets) put_u64(table, offset);
    out.seekp(table_pos);
    out.write(reinterpret_cast<const char*>(table.data()),
              static_cast<std::streamsize>(table.size()));
    if (!out) throw IoError("cannot write EXR offset table: " + path);
    out.close();
    if (!out) throw IoError("cannot close EXR: " + path);
}

}  // namespace scancore
