#include "Common.hpp"

#include <cstdlib>
#include <cstring>
#include <memory>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

#include "scancore/raw.hpp"

struct sc_raw {
    std::unique_ptr<scancore::raw::Decoder> decoder;
};

namespace {

using namespace scancore;
using namespace scancore::api_detail;

template <typename Fn>
void translate_raw(Fn&& fn) {
    try {
        fn();
    } catch (const raw::RawError& e) {
        throw CodedError(e.status(), e.what());
    }
}

}  // namespace

extern "C" {

namespace {

int open_raw(const char* path, bool unpack, sc_raw** out) {
    if (out != nullptr) *out = nullptr;
    return guard(SC_ERR_IO, [&]() {
        if (out == nullptr) throw std::invalid_argument("out is null");
        if (path == nullptr) throw std::invalid_argument("path is null");
        translate_raw([&]() {
            auto decoder = std::make_unique<raw::Decoder>(path, unpack);
            *out = new sc_raw{std::move(decoder)};
        });
    });
}

}  // namespace

int sc_raw_open(const char* path, sc_raw** out) { return open_raw(path, true, out); }

int sc_raw_open_preview(const char* path, sc_raw** out) { return open_raw(path, false, out); }

void sc_raw_close(sc_raw* raw) { delete raw; }

int sc_raw_info(const sc_raw* raw, char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (raw == nullptr || out_json == nullptr) {
            throw std::invalid_argument("null raw argument");
        }
        std::string text;
        translate_raw([&]() { text = raw->decoder->info_json(); });
        set_out_string(out_json, text);
    });
}

int sc_raw_visible(const sc_raw* raw, const uint16_t** out) {
    if (out != nullptr) *out = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (raw == nullptr || out == nullptr) {
            throw std::invalid_argument("null raw argument");
        }
        raw::VisibleView view;
        translate_raw([&]() { view = raw->decoder->visible(); });
        *out = view.pointer;
    });
}

int sc_raw_thumbnail(sc_raw* raw, uint8_t** out, size_t* len, int* format) {
    if (out != nullptr) *out = nullptr;
    if (len != nullptr) *len = 0;
    if (format != nullptr) *format = 0;
    return guard(SC_ERR_UNSUPPORTED, [&]() {
        if (raw == nullptr || out == nullptr || len == nullptr || format == nullptr) {
            throw std::invalid_argument("null raw argument");
        }
        std::vector<std::uint8_t> data;
        int fmt = 0;
        translate_raw([&]() { raw->decoder->thumbnail(data, fmt); });
        if (data.empty()) {
            *out = nullptr;
            *len = 0;
        } else {
            std::unique_ptr<std::uint8_t, decltype(&std::free)> buffer(
                alloc_array<std::uint8_t>(data.size()), &std::free);
            std::memcpy(buffer.get(), data.data(), data.size());
            *out = buffer.release();
            *len = data.size();
        }
        *format = fmt;
    });
}

int sc_read_exif(const char* paths_json, char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (paths_json == nullptr || out_json == nullptr) {
            throw std::invalid_argument("null exif argument");
        }
        std::string text;
        translate_raw([&]() { text = raw::read_exif_json(paths_json); });
        set_out_string(out_json, text);
    });
}

int sc_raw_read_rgb01(const char* path, const char* mode, int threads, float** out,
                      int* height, int* width) {
    if (out != nullptr) *out = nullptr;
    if (height != nullptr) *height = 0;
    if (width != nullptr) *width = 0;
    return guard(SC_ERR_INVALID, [&]() {
        if (out == nullptr || height == nullptr || width == nullptr) {
            throw std::invalid_argument("null output pointer");
        }
        if (path == nullptr || mode == nullptr) {
            throw std::invalid_argument("null argument");
        }
        float* buffer = nullptr;
        int h = 0, w = 0;
        std::unique_ptr<float, decltype(&std::free)> holder(nullptr, &std::free);
        translate_raw([&]() {
            raw::read_rgb01(path, mode, threads, &buffer, &h, &w);
        });
        holder.reset(buffer);
        *out = holder.release();
        *height = h;
        *width = w;
    });
}

}  // extern "C"
