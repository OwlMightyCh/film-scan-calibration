#include "Common.hpp"

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <stdexcept>
#include <string>
#include <vector>

#include "scancore/exr_write.hpp"
#include "scancore/io.hpp"
#include "scancore_exr.h"

namespace {

using namespace scancore;
using namespace scancore::api_detail;

constexpr const char* kMetadataName = "capture_metadata";
constexpr std::size_t kMaxNameLength = 255;

// Sequential reader over the header bytes of one file.
class HeaderReader {
public:
    explicit HeaderReader(const std::string& path) : path_(path), in_(path, std::ios::binary) {
        if (!in_) throw IoError("cannot open EXR: " + path);
        in_.seekg(0, std::ios::end);
        size_ = static_cast<std::uint64_t>(in_.tellg());
        in_.seekg(0, std::ios::beg);
    }

    void read(char* out, std::size_t count) {
        in_.read(out, static_cast<std::streamsize>(count));
        if (static_cast<std::size_t>(in_.gcount()) != count) truncated();
    }

    std::uint32_t u32() {
        unsigned char b[4];
        read(reinterpret_cast<char*>(b), 4);
        return static_cast<std::uint32_t>(b[0]) | (static_cast<std::uint32_t>(b[1]) << 8) |
               (static_cast<std::uint32_t>(b[2]) << 16) | (static_cast<std::uint32_t>(b[3]) << 24);
    }

    std::string name() {
        std::string out;
        char c = 0;
        for (;;) {
            read(&c, 1);
            if (c == '\0') return out;
            out.push_back(c);
            if (out.size() > kMaxNameLength) throw IoError("EXR: name too long: " + path_);
        }
    }

    // Bytes left in the file bound every attribute size.
    void check_size(std::uint32_t count) {
        if (count > size_ - static_cast<std::uint64_t>(in_.tellg())) truncated();
    }

    void skip(std::uint32_t count) { in_.seekg(count, std::ios::cur); }

private:
    [[noreturn]] void truncated() { throw IoError("EXR: truncated header: " + path_); }

    std::string path_;
    std::ifstream in_;
    std::uint64_t size_ = 0;
};

void set_metadata(char** out, const ExrHeader& header) {
    if (out == nullptr) return;
    const auto it = header.find(kMetadataName);
    if (it != header.end() && it->second.type == "string") {
        *out = dup_string(it->second.string_value);
    }
}

}  // namespace

extern "C" {

int sc_exr_capture_metadata(const char* path, char** out_text) {
    if (out_text != nullptr) *out_text = nullptr;
    return guard(SC_ERR_IO, [&]() {
        if (path == nullptr || out_text == nullptr) {
            throw std::invalid_argument("null argument");
        }
        HeaderReader in(path);
        if (in.u32() != 20000630u) throw IoError(std::string("EXR: bad magic number: ") + path);
        in.u32();  // version and flags
        for (;;) {
            const std::string name = in.name();
            if (name.empty()) return;
            const std::string type = in.name();
            const std::uint32_t size = in.u32();
            in.check_size(size);
            if (name == kMetadataName && type == "string") {
                std::string text(size, '\0');
                if (size > 0) in.read(text.data(), size);
                *out_text = dup_string(text);
                return;
            }
            in.skip(size);
        }
    });
}

int sc_exr_read(const char* path, float** out_rgb, int* out_height, int* out_width,
                char** out_metadata) {
    if (out_rgb != nullptr) *out_rgb = nullptr;
    if (out_height != nullptr) *out_height = 0;
    if (out_width != nullptr) *out_width = 0;
    if (out_metadata != nullptr) *out_metadata = nullptr;
    return guard(SC_ERR_IO, [&]() {
        if (path == nullptr || out_rgb == nullptr || out_height == nullptr ||
            out_width == nullptr) {
            throw std::invalid_argument("null argument");
        }
        const ExrImage image = read_exr_f32(path);
        float* pixels = alloc_array<float>(image.rgb.size());
        std::copy(image.rgb.begin(), image.rgb.end(), pixels);
        try {
            set_metadata(out_metadata, image.header);
        } catch (...) {
            std::free(pixels);
            throw;
        }
        *out_rgb = pixels;
        *out_height = image.height;
        *out_width = image.width;
    });
}

int sc_exr_write_half(const char* path, const uint16_t* half_rgb, int height, int width,
                      const char* capture_metadata, int threads) {
    return guard(SC_ERR_IO, [&]() {
        if (path == nullptr || half_rgb == nullptr || capture_metadata == nullptr) {
            throw std::invalid_argument("null argument");
        }
        if (height <= 0 || width <= 0) {
            throw std::invalid_argument("image dimensions must be positive");
        }
        write_exr_half_rgb(path, half_rgb, height, width, capture_metadata, threads);
    });
}

}  // extern "C"
