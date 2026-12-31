#include "scancore/raw.hpp"

#include <libraw/libraw.h>

#include <algorithm>
#include <atomic>
#include <climits>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <memory>
#include <stdexcept>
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

int status_for(int code) {
    switch (code) {
        case LIBRAW_NO_THUMBNAIL:
        case LIBRAW_UNSUPPORTED_THUMBNAIL:
        case LIBRAW_FILE_UNSUPPORTED:
        case LIBRAW_NOT_IMPLEMENTED:
        case LIBRAW_TOO_BIG:
            return SC_ERR_UNSUPPORTED;
        case LIBRAW_UNSUFFICIENT_MEMORY:
        case LIBRAW_MEMPOOL_OVERFLOW:
            return SC_ERR_MEMORY;
        case LIBRAW_UNSPECIFIED_ERROR:
            return SC_ERR_INTERNAL;
        case LIBRAW_REQUEST_FOR_NONEXISTENT_IMAGE:
        case LIBRAW_OUT_OF_ORDER_CALL:
        case LIBRAW_REQUEST_FOR_NONEXISTENT_THUMBNAIL:
        case LIBRAW_INPUT_CLOSED:
        case LIBRAW_BAD_CROP:
            return SC_ERR_INVALID;
        default:
            return SC_ERR_IO;
    }
}

[[noreturn]] void throw_libraw(LibRaw& lr, int code) {
    if (code == LIBRAW_NO_THUMBNAIL) throw RawError(SC_ERR_UNSUPPORTED, "no thumbnail");
    if (code == LIBRAW_UNSUPPORTED_THUMBNAIL) {
        throw RawError(SC_ERR_UNSUPPORTED, "unsupported thumbnail");
    }
    std::string message;
    if (code < 0) {
        const char* text = lr.strerror(code);
        if (text != nullptr) message = text;
    } else {
        const char* text = std::strerror(code);
        if (text != nullptr) message = text;
    }
    if (message.empty()) message = "libraw error " + std::to_string(code);
    throw RawError(status_for(code), message);
}

struct SupportProbe {
    Support support = Support::Unreadable;
    int status = SC_ERR_IO;
};

// Classifies a LibRaw instance that has just called open_file(path). The
// vendored LibRaw builds without a JPEG library (NO_JPEG), so lossy DNGs and
// JPEG-compressed Kodak raws are unsupported here, as are unknown DNG
// compressions, Foveon and decoders LibRaw flags unsupported.
SupportProbe inspect_support(LibRaw& lr, const std::string& path) {
    const int open_code = lr.open_file(path.c_str());
    if (open_code == LIBRAW_IO_ERROR || open_code == LIBRAW_UNSUFFICIENT_MEMORY) {
        // Nothing was identified: LibRaw has not set its decoder pointer yet,
        // so get_decoder_info would read an uninitialised value.
        SupportProbe unread;
        unread.status = status_for(open_code);
        return unread;
    }
    libraw_decoder_info_t info{};
    info.decoder_name = nullptr;
    info.decoder_flags = 0;
    const int info_code = lr.get_decoder_info(&info);
    const char* name = info_code == LIBRAW_SUCCESS ? info.decoder_name : nullptr;
    const unsigned flags = info_code == LIBRAW_SUCCESS ? info.decoder_flags : 0;
    const bool no_jpeg_decoder =
        name != nullptr && (std::strcmp(name, "lossy_dng_load_raw()") == 0 ||
                            std::strcmp(name, "kodak_jpeg_load_raw()") == 0);
    const bool foveon = lr.imgdata.idata.is_foveon != 0 ||
                        (name != nullptr && std::strcmp(name, "x3f_load_raw()") == 0);
    const bool marked_unsupported =
        (flags & (LIBRAW_DECODER_UNSUPPORTED_FORMAT | LIBRAW_DECODER_NOTSET)) != 0;
    const bool no_decoder_dng =
        name == nullptr && (lr.imgdata.idata.dng_version != 0 ||
                            (lr.imgdata.process_warnings & LIBRAW_WARN_NO_JPEGLIB) != 0);
    const bool unsupported =
        (lr.imgdata.process_warnings & LIBRAW_WARN_NO_JPEGLIB) != 0 || no_jpeg_decoder ||
        foveon || marked_unsupported || no_decoder_dng;
    SupportProbe out;
    if (open_code != 0 || lr.error_count() > 0) {
        out.status = open_code != 0 ? status_for(open_code) : SC_ERR_IO;
        out.support =
            unsupported ? Support::UnsupportedCompression : Support::Unreadable;
        return out;
    }
    if (unsupported) {
        out.support = Support::UnsupportedCompression;
        out.status = SC_ERR_UNSUPPORTED;
        return out;
    }
    out.support = Support::Supported;
    out.status = SC_OK;
    return out;
}

// rawpy's LibRawNoThumbnailError / LibRawUnsupportedThumbnailError reach the
// caller through libjpeg's header check; the vendored LibRaw builds with
// NO_JPEG, so the first marker after SOI is checked here instead.
bool jpeg_header_plausible(const unsigned char* data, std::size_t len) {
    if (data == nullptr || len < 4) return false;
    if (data[0] != 0xff || data[1] != 0xd8) return false;
    if (data[2] != 0xff) return false;
    std::size_t i = 2;
    while (i < len && data[i] == 0xff) ++i;
    if (i >= len) return false;
    const unsigned marker = data[i];
    if (marker < 0xc0 || marker > 0xfe) return false;
    if (marker == 0xd8 || marker == 0xd9) return false;
    if (marker >= 0xd0 && marker <= 0xd7) return false;
    return true;
}

void clip_store(float& value) {
    // np.clip(out, 0.0, None): negatives and -0.0 become +0.0.
    if (value <= 0.0f) value = 0.0f;
}

float sample_at(const std::uint16_t* base, std::int64_t byte_offset) {
    std::uint16_t value;
    std::memcpy(&value, reinterpret_cast<const char*>(base) + byte_offset,
                sizeof value);
    return static_cast<float>(value);
}

struct Site {
    int index = 0;
    int y = 0;
    int x = 0;
};

struct ChannelCoords {
    int ri = 0, ry = 0, rx = 0;
    int g1i = 0, g1y = 0, g1x = 0;
    int g2i = 0, g2y = 0, g2x = 0;
    int bi = 0, by = 0, bx = 0;
};

// raw_to_exr_personal.py:160 channel_coords.
ChannelCoords channel_coords(const Pattern& pattern) {
    if (!pattern.present || pattern.size != 2 || pattern.cells.size() != 4) {
        throw RawError(SC_ERR_UNSUPPORTED,
                       "No 2x2 CFA pattern: this file is not a Bayer mosaic. X-Trans "
                       "sensors report a 6x6 pattern and are not supported, because 2x2 "
                       "binning has no meaning on them.");
    }
    const int* p = pattern.cells.data();
    std::vector<Site> zeros, twos, ones, threes;
    for (int y = 0; y < 2; ++y) {
        for (int x = 0; x < 2; ++x) {
            const int colour = p[y * 2 + x];
            Site site{colour, y, x};
            if (colour == 0) zeros.push_back(site);
            else if (colour == 2) twos.push_back(site);
            else if (colour == 1) ones.push_back(site);
            else if (colour == 3) threes.push_back(site);
        }
    }
    if (zeros.empty() || twos.empty() || ones.size() + threes.size() != 2) {
        throw RawError(SC_ERR_UNSUPPORTED, "Unexpected CFA pattern");
    }
    std::vector<Site> greens = ones;
    greens.insert(greens.end(), threes.begin(), threes.end());
    ChannelCoords out;
    out.ri = 0;
    out.ry = zeros[0].y;
    out.rx = zeros[0].x;
    out.g1i = greens[0].index;
    out.g1y = greens[0].y;
    out.g1x = greens[0].x;
    out.g2i = greens[1].index;
    out.g2y = greens[1].y;
    out.g2x = greens[1].x;
    out.bi = 2;
    out.by = twos[0].y;
    out.bx = twos[0].x;
    return out;
}

template <typename Fn>
void for_rows(int height, int threads, Fn&& fn) {
    int workers = threads > 0 ? threads : static_cast<int>(scan_workers());
    workers = std::max(1, std::min(workers, height));
    if (workers <= 1) {
        for (int y = 0; y < height; ++y) fn(y);
        return;
    }
    std::atomic<int> next{0};
    std::vector<std::thread> pool;
    pool.reserve(static_cast<std::size_t>(workers));
    for (int w = 0; w < workers; ++w) {
        pool.emplace_back([&]() {
            for (;;) {
                const int y = next.fetch_add(1, std::memory_order_relaxed);
                if (y >= height) break;
                fn(y);
            }
        });
    }
    for (std::thread& thread : pool) thread.join();
}

// raw_to_exr_personal.py:183 superpixel_rgb01.
void superpixel_rgb01(const RawFields& f, int threads, std::vector<float>& out,
                      int& out_height, int& out_width) {
    const ChannelCoords sites = channel_coords(f.pattern);
    const VisibleView& vis = f.visible;
    int ct = 0, cl = 0;
    int y0 = f.top_margin;
    int x0 = f.left_margin;
    int vh = vis.height;
    int vw = vis.width;
    int r0 = 0, c0 = 0;
    if (f.crop_width > 0 && f.crop_height > 0) {
        ct = f.crop_top_margin;
        cl = f.crop_left_margin;
        const int start_r = std::min(std::max(ct, 0), vh);
        const int stop_r = std::min(std::max(ct + f.crop_height, 0), vh);
        const int start_c = std::min(std::max(cl, 0), vw);
        const int stop_c = std::min(std::max(cl + f.crop_width, 0), vw);
        r0 = start_r;
        c0 = start_c;
        vh = std::max(0, stop_r - start_r);
        vw = std::max(0, stop_c - start_c);
        y0 += ct;
        x0 += cl;
    }
    const int mh = vh - (vh % 2);
    const int mw = vw - (vw % 2);
    const int out_h = mh / 2;
    const int out_w = mw / 2;
    out_height = out_h;
    out_width = out_w;
    if (out_h == 0 || out_w == 0) {
        out.clear();
        return;
    }
    out.resize(static_cast<std::size_t>(out_h) * out_w * 3);
    const char* base = reinterpret_cast<const char*>(vis.pointer) +
                       static_cast<std::int64_t>(r0) * vis.row_stride_bytes +
                       static_cast<std::int64_t>(c0) * 2;
    const std::uint16_t* base16 = reinterpret_cast<const std::uint16_t*>(base);
    const int yoff = y0 & 1;
    const int xoff = x0 & 1;
    const int bl_r = f.black[sites.ri];
    const int bl_g1 = f.black[sites.g1i];
    const int bl_g2 = f.black[sites.g2i];
    const int bl_b = f.black[sites.bi];
    const float bl_rf = static_cast<float>(bl_r);
    const float bl_g1f = static_cast<float>(bl_g1);
    const float bl_g2f = static_cast<float>(bl_g2);
    const float bl_bf = static_cast<float>(bl_b);
    const std::int64_t white = f.white_level;
    const float den_r = static_cast<float>(std::max<std::int64_t>(1, white - bl_r));
    const double bl_g = (static_cast<double>(bl_g1) + static_cast<double>(bl_g2)) / 2.0;
    const float den_g = static_cast<float>(std::max(1.0, static_cast<double>(white) - bl_g));
    const float den_b = static_cast<float>(std::max<std::int64_t>(1, white - bl_b));
    const int rs = (sites.ry - yoff) & 1;
    const int rx = (sites.rx - xoff) & 1;
    const int g1s = (sites.g1y - yoff) & 1;
    const int g1x = (sites.g1x - xoff) & 1;
    const int g2s = (sites.g2y - yoff) & 1;
    const int g2x = (sites.g2x - xoff) & 1;
    const int bs = (sites.by - yoff) & 1;
    const int bx = (sites.bx - xoff) & 1;
    for_rows(out_h, threads, [&](int oy) {
        const std::int64_t row_r = static_cast<std::int64_t>(rs + 2 * oy) * vis.row_stride_bytes;
        const std::int64_t row_g1 = static_cast<std::int64_t>(g1s + 2 * oy) * vis.row_stride_bytes;
        const std::int64_t row_g2 = static_cast<std::int64_t>(g2s + 2 * oy) * vis.row_stride_bytes;
        const std::int64_t row_b = static_cast<std::int64_t>(bs + 2 * oy) * vis.row_stride_bytes;
        float* dst = out.data() + static_cast<std::size_t>(oy) * out_w * 3;
        for (int ox = 0; ox < out_w; ++ox) {
            const float rv = (sample_at(base16, row_r + (rx + 2 * ox) * 2) - bl_rf) / den_r;
            const float g1v = (sample_at(base16, row_g1 + (g1x + 2 * ox) * 2) - bl_g1f) / 2.0f;
            const float g2v = (sample_at(base16, row_g2 + (g2x + 2 * ox) * 2) - bl_g2f) / 2.0f;
            const float gv = (g1v + g2v) / den_g;
            const float bv = (sample_at(base16, row_b + (bx + 2 * ox) * 2) - bl_bf) / den_b;
            float r_out = rv;
            float g_out = gv;
            float b_out = bv;
            clip_store(r_out);
            clip_store(g_out);
            clip_store(b_out);
            dst[static_cast<std::size_t>(ox) * 3] = r_out;
            dst[static_cast<std::size_t>(ox) * 3 + 1] = g_out;
            dst[static_cast<std::size_t>(ox) * 3 + 2] = b_out;
        }
    });
}

// raw_to_exr_personal.py:229 stack_rgb01 (quad = 4 planes, linear = 3).
void stack_rgb01(const RawFields& f, bool quad, int threads, std::vector<float>& out,
                 int& out_height, int& out_width) {
    const VisibleView& vis = f.visible;
    const int planes = vis.planes;
    const int h = vis.height;
    const int w = vis.width;
    out_height = h;
    out_width = w;
    if (h == 0 || w == 0) {
        out.clear();
        return;
    }
    out.resize(static_cast<std::size_t>(h) * w * 3);
    const int bl0 = f.black[0];
    const int bl1 = f.black[1];
    const int bl2 = f.black[2];
    const int bl3 = f.black[3];
    const float bl0f = static_cast<float>(bl0);
    const float bl1f = static_cast<float>(bl1);
    const float bl2f = static_cast<float>(bl2);
    const float bl3f = static_cast<float>(bl3);
    const std::int64_t white = f.white_level;
    const float den_r = static_cast<float>(std::max<std::int64_t>(1, white - bl0));
    const double bl_g = quad
                            ? (static_cast<double>(bl1) + static_cast<double>(bl3)) / 2.0
                            : static_cast<double>(bl1);
    const float den_g = static_cast<float>(std::max(1.0, static_cast<double>(white) - bl_g));
    const float den_b = static_cast<float>(std::max<std::int64_t>(1, white - bl2));
    const std::int64_t stride = vis.row_stride_bytes;
    const std::uint16_t* base = vis.pointer;
    for_rows(h, threads, [&](int y) {
        float* dst = out.data() + static_cast<std::size_t>(y) * w * 3;
        const std::int64_t row = static_cast<std::int64_t>(y) * stride;
        for (int x = 0; x < w; ++x) {
            const std::int64_t offset =
                row + static_cast<std::int64_t>(x) * planes * 2;
            const float rv = (sample_at(base, offset) - bl0f) / den_r;
            float gv;
            if (quad) {
                const float g1v = (sample_at(base, offset + 2) - bl1f) / 2.0f;
                const float g2v = (sample_at(base, offset + 6) - bl3f) / 2.0f;
                gv = (g1v + g2v) / den_g;
            } else {
                gv = (sample_at(base, offset + 2) - bl1f) / den_g;
            }
            const float bv = (sample_at(base, offset + 4) - bl2f) / den_b;
            float r_out = rv;
            float g_out = gv;
            float b_out = bv;
            clip_store(r_out);
            clip_store(g_out);
            clip_store(b_out);
            dst[static_cast<std::size_t>(x) * 3] = r_out;
            dst[static_cast<std::size_t>(x) * 3 + 1] = g_out;
            dst[static_cast<std::size_t>(x) * 3 + 2] = b_out;
        }
    });
}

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

}  // namespace

Support probe_support(const std::string& path) {
    auto lr = std::make_unique<LibRaw>();
    return inspect_support(*lr, path).support;
}

struct Decoder::Impl {
    std::unique_ptr<LibRaw> lr;
    bool thumb_unpacked = false;
};

Decoder::Decoder(const std::string& path, bool unpack) : impl_(std::make_unique<Impl>()) {
    impl_->lr = std::make_unique<LibRaw>();
    const SupportProbe probe = inspect_support(*impl_->lr, path);
    if (probe.support == Support::UnsupportedCompression) {
        throw RawError(SC_ERR_UNSUPPORTED, kUnsupportedCompressionMessage);
    }
    if (probe.support == Support::Unreadable) {
        throw RawError(probe.status, kUnreadableMessage);
    }
    if (!unpack) return;
    const int e = impl_->lr->unpack();
    if (e != 0) throw RawError(status_for(e), kUnreadableMessage);
    if (impl_->lr->error_count() > 0) {
        throw RawError(SC_ERR_IO, kUnreadableMessage);
    }
}

Decoder::~Decoder() = default;

VisibleView Decoder::visible() const {
    const libraw_data_t& d = impl_->lr->imgdata;
    VisibleView view;
    const ushort* base = nullptr;
    if (d.rawdata.raw_image != nullptr) {
        base = d.rawdata.raw_image;
        view.planes = 0;
    } else if (d.rawdata.color3_image != nullptr) {
        base = reinterpret_cast<const ushort*>(d.rawdata.color3_image);
        view.planes = 3;
    } else if (d.rawdata.color4_image != nullptr) {
        base = reinterpret_cast<const ushort*>(d.rawdata.color4_image);
        view.planes = 4;
    } else {
        throw RawError(SC_ERR_UNSUPPORTED, "unsupported raw data");
    }
    const int samples = view.planes == 0 ? 1 : view.planes;
    const std::int64_t raw_width = d.sizes.raw_width;
    view.row_stride_bytes = raw_width * samples * 2;
    const std::int64_t offset =
        (static_cast<std::int64_t>(d.sizes.top_margin) * raw_width +
         static_cast<std::int64_t>(d.sizes.left_margin)) *
        samples;
    view.pointer = base != nullptr ? base + offset : nullptr;
    view.height = d.sizes.height;
    view.width = d.sizes.width;
    return view;
}

Pattern Decoder::pattern() const {
    LibRaw& lr = *impl_->lr;
    const libraw_data_t& d = lr.imgdata;
    Pattern out;
    if (d.rawdata.raw_image == nullptr) return out;
    const unsigned filters = d.idata.filters;
    int n = 0;
    if (filters < 1000) {
        if (filters == 0) {
            n = 1;
        } else if (filters == 1) {
            n = 16;
        } else if (filters == LIBRAW_XTRANS) {
            n = 6;
        } else {
            throw RawError(SC_ERR_UNSUPPORTED, "filters: " + std::to_string(filters));
        }
    } else {
        n = 4;
    }
    const int top = d.sizes.top_margin;
    const int left = d.sizes.left_margin;
    std::vector<int> cells(static_cast<std::size_t>(n) * n);
    for (int y = 0; y < n; ++y) {
        for (int x = 0; x < n; ++x) {
            cells[static_cast<std::size_t>(y) * n + x] =
                lr.COLOR(y - top, x - left) & 0xff;
        }
    }
    if (n == 4) {
        bool same = true;
        for (int y = 0; y < 2 && same; ++y) {
            for (int x = 0; x < 2 && same; ++x) {
                const int value = cells[static_cast<std::size_t>(y) * 4 + x];
                if (cells[static_cast<std::size_t>(y) * 4 + x + 2] != value ||
                    cells[static_cast<std::size_t>(y + 2) * 4 + x] != value ||
                    cells[static_cast<std::size_t>(y + 2) * 4 + x + 2] != value) {
                    same = false;
                }
            }
        }
        if (same) {
            std::vector<int> reduced(4);
            for (int y = 0; y < 2; ++y) {
                for (int x = 0; x < 2; ++x) {
                    reduced[static_cast<std::size_t>(y) * 2 + x] =
                        cells[static_cast<std::size_t>(y) * 4 + x];
                }
            }
            cells = std::move(reduced);
            n = 2;
        }
    }
    out.present = true;
    out.size = n;
    out.cells = std::move(cells);
    return out;
}

RawFields Decoder::fields() const {
    LibRaw& lr = *impl_->lr;
    const libraw_data_t& d = lr.imgdata;
    RawFields f;
    f.visible = visible();
    f.num_colors = d.idata.colors;

    // rawpy data_helper.h adjust_bl_: LibRaw::adjust_bl on a copy.
    unsigned cblack[LIBRAW_CBLACK_SIZE];
    std::memcpy(cblack, d.rawdata.color.cblack, sizeof cblack);
    unsigned black = d.rawdata.color.black;
    const unsigned filters = d.idata.filters;
    if (filters > 1000 && (cblack[4] + 1) / 2 == 1 && (cblack[5] + 1) / 2 == 1) {
        int clrs[4];
        int lastg = -1;
        int gcnt = 0;
        for (int c = 0; c < 4; ++c) {
            clrs[c] = lr.FC(c / 2, c % 2);
            if (clrs[c] == 1) {
                ++gcnt;
                lastg = c;
            }
        }
        if (gcnt > 1 && lastg >= 0) clrs[lastg] = 3;
        for (int c = 0; c < 4; ++c) {
            const unsigned idx =
                6u + static_cast<unsigned>(c / 2) % cblack[4] * cblack[5] +
                static_cast<unsigned>(c % 2) % cblack[5];
            if (idx < LIBRAW_CBLACK_SIZE) cblack[clrs[c]] += cblack[idx];
        }
        cblack[4] = cblack[5] = 0;
    } else if (filters <= 1000 && cblack[4] == 1 && cblack[5] == 1) {
        for (int c = 0; c < 4; ++c) cblack[c] += cblack[6];
        cblack[4] = cblack[5] = 0;
    }
    int i = static_cast<int>(cblack[3]);
    for (int c = 0; c < 3; ++c) {
        if (static_cast<unsigned>(i) > cblack[c]) i = static_cast<int>(cblack[c]);
    }
    for (int c = 0; c < 4; ++c) cblack[c] -= static_cast<unsigned>(i);
    black += static_cast<unsigned>(i);
    if (cblack[4] && cblack[5]) {
        const unsigned count = cblack[4] * cblack[5];
        if (count > 0 && count <= LIBRAW_CBLACK_SIZE - 6) {
            int common = static_cast<int>(cblack[6]);
            for (unsigned c = 1; c < count; ++c) {
                if (static_cast<unsigned>(common) > cblack[6 + c]) {
                    common = static_cast<int>(cblack[6 + c]);
                }
            }
            unsigned nonz = 0;
            for (unsigned c = 0; c < count; ++c) {
                cblack[6 + c] -= static_cast<unsigned>(common);
                if (cblack[6 + c] != 0) ++nonz;
            }
            black += static_cast<unsigned>(common);
            if (!nonz) cblack[4] = cblack[5] = 0;
        }
    }
    for (int c = 0; c < 4; ++c) cblack[c] += black;
    for (int c = 0; c < 4; ++c) f.black[c] = static_cast<int>(cblack[c]);

    f.white_level = static_cast<int>(d.rawdata.color.maximum);
    for (int c = 0; c < 5; ++c) {
        if (d.idata.cdesc[c] == '\0') break;
        f.color_desc.push_back(d.idata.cdesc[c]);
    }
    f.pattern = pattern();

    const libraw_image_sizes_t& s = d.sizes;
    f.raw_height = s.raw_height;
    f.raw_width = s.raw_width;
    f.height = s.height;
    f.width = s.width;
    f.top_margin = s.top_margin;
    f.left_margin = s.left_margin;
    f.iheight = s.iheight;
    f.iwidth = s.iwidth;
    f.pixel_aspect = s.pixel_aspect;
    f.flip = s.flip;
    const bool has_cleft = s.raw_inset_crops[0].cleft != USHRT_MAX;
    const bool has_ctop = s.raw_inset_crops[0].ctop != USHRT_MAX;
    f.crop_left_margin = has_cleft ? s.raw_inset_crops[0].cleft : 0;
    f.crop_top_margin = has_ctop ? s.raw_inset_crops[0].ctop : 0;
    f.crop_width = s.raw_inset_crops[0].cwidth;
    f.crop_height = s.raw_inset_crops[0].cheight;
    return f;
}

std::string Decoder::info_json() const {
    const RawFields f = fields();
    JsonValue root;
    root.kind = JsonValue::Kind::Object;
    JsonValue vis;
    vis.kind = JsonValue::Kind::Object;
    vis.object["height"] = jv_int(f.visible.height);
    vis.object["width"] = jv_int(f.visible.width);
    vis.object["planes"] = jv_int(f.visible.planes);
    vis.object["row_stride_bytes"] = jv_int(f.visible.row_stride_bytes);
    root.object["raw_image_visible"] = std::move(vis);
    root.object["num_colors"] = jv_int(f.num_colors);
    if (f.pattern.present) {
        JsonValue pattern;
        pattern.kind = JsonValue::Kind::Array;
        for (int y = 0; y < f.pattern.size; ++y) {
            JsonValue row;
            row.kind = JsonValue::Kind::Array;
            for (int x = 0; x < f.pattern.size; ++x) {
                row.array.push_back(
                    jv_int(f.pattern.cells[static_cast<std::size_t>(y) * f.pattern.size +
                                           x]));
            }
            pattern.array.push_back(std::move(row));
        }
        root.object["raw_pattern"] = std::move(pattern);
    } else {
        root.object["raw_pattern"] = jv_null();
    }
    JsonValue black;
    black.kind = JsonValue::Kind::Array;
    for (int c = 0; c < 4; ++c) black.array.push_back(jv_int(f.black[c]));
    root.object["black_level_per_channel"] = std::move(black);
    root.object["white_level"] = jv_int(f.white_level);
    root.object["color_desc"] = jv_string(f.color_desc);
    JsonValue sizes;
    sizes.kind = JsonValue::Kind::Object;
    sizes.object["raw_height"] = jv_int(f.raw_height);
    sizes.object["raw_width"] = jv_int(f.raw_width);
    sizes.object["height"] = jv_int(f.height);
    sizes.object["width"] = jv_int(f.width);
    sizes.object["top_margin"] = jv_int(f.top_margin);
    sizes.object["left_margin"] = jv_int(f.left_margin);
    sizes.object["iheight"] = jv_int(f.iheight);
    sizes.object["iwidth"] = jv_int(f.iwidth);
    sizes.object["pixel_aspect"] = jv_double(f.pixel_aspect);
    sizes.object["flip"] = jv_int(f.flip);
    sizes.object["crop_left_margin"] = jv_int(f.crop_left_margin);
    sizes.object["crop_top_margin"] = jv_int(f.crop_top_margin);
    sizes.object["crop_width"] = jv_int(f.crop_width);
    sizes.object["crop_height"] = jv_int(f.crop_height);
    root.object["sizes"] = std::move(sizes);
    return dump_json(root);
}

void Decoder::thumbnail(std::vector<std::uint8_t>& data, int& format) {
    LibRaw& lr = *impl_->lr;
    if (!impl_->thumb_unpacked) {
        const int e = lr.unpack_thumb();
        if (e != 0) throw_libraw(lr, e);
        impl_->thumb_unpacked = true;
    }
    int errcode = 0;
    libraw_processed_image_t* image = lr.dcraw_make_mem_thumb(&errcode);
    if (image == nullptr || errcode != 0) {
        if (image != nullptr) lr.dcraw_clear_mem(image);
        if (errcode == 0) errcode = LIBRAW_UNSPECIFIED_ERROR;
        throw_libraw(lr, errcode);
    }
    struct Cleanup {
        LibRaw& lr;
        libraw_processed_image_t* image;
        ~Cleanup() { lr.dcraw_clear_mem(image); }
    } cleanup{lr, image};
    if (image->type == LIBRAW_IMAGE_JPEG) {
        const char* raw = lr.imgdata.thumbnail.thumb;
        const unsigned raw_len = lr.imgdata.thumbnail.tlength;
        if (!jpeg_header_plausible(reinterpret_cast<const unsigned char*>(raw), raw_len)) {
            throw RawError(SC_ERR_UNSUPPORTED, "unsupported thumbnail");
        }
        format = 1;
        data.assign(image->data, image->data + image->data_size);
    } else if (image->type == LIBRAW_IMAGE_BITMAP) {
        format = 2;
        data.assign(image->data, image->data + image->data_size);
    } else {
        throw RawError(SC_ERR_UNSUPPORTED, "unsupported thumbnail");
    }
}

std::vector<std::unique_ptr<Decoder>> decode_concurrent(
    const std::vector<std::string>& paths, int threads) {
    const std::size_t count = paths.size();
    std::vector<std::unique_ptr<Decoder>> out(count);
    if (count == 0) return out;
    int workers = threads > 0 ? threads : static_cast<int>(scan_workers());
    workers = std::max(1, std::min<int>(workers, static_cast<int>(count)));
    if (workers <= 1) {
        for (std::size_t i = 0; i < count; ++i) {
            out[i] = std::make_unique<Decoder>(paths[i]);
        }
        return out;
    }
    std::vector<std::exception_ptr> errors(count);
    std::atomic<std::size_t> next{0};
    std::vector<std::thread> pool;
    pool.reserve(static_cast<std::size_t>(workers));
    for (int w = 0; w < workers; ++w) {
        pool.emplace_back([&]() {
            for (;;) {
                const std::size_t i = next.fetch_add(1, std::memory_order_relaxed);
                if (i >= count) break;
                try {
                    out[i] = std::make_unique<Decoder>(paths[i]);
                } catch (...) {
                    errors[i] = std::current_exception();
                }
            }
        });
    }
    for (std::thread& thread : pool) thread.join();
    for (const std::exception_ptr& error : errors) {
        if (error) std::rethrow_exception(error);
    }
    return out;
}

void read_rgb01(const std::string& path, const std::string& mode, int threads,
                float** out, int* height, int* width) {
    if (out == nullptr || height == nullptr || width == nullptr) {
        throw std::invalid_argument("null output pointer");
    }
    *out = nullptr;
    *height = 0;
    *width = 0;
    Decoder decoder(path);
    const RawFields f = decoder.fields();
    const std::string name = std::filesystem::path(path).filename().string();
    const bool stacked = f.visible.planes != 0;
    bool quad = false;
    bool linear = false;
    if (stacked) {
        if (f.visible.planes == 4 && f.num_colors == 4) quad = true;
        else if (f.visible.planes == 3) linear = true;
    }
    auto stack_error = [&]() {
        throw RawError(
            SC_ERR_UNSUPPORTED,
            name + ": a " + std::to_string(f.visible.planes) + "-plane raw declaring " +
                std::to_string(f.num_colors) +
                " colours is not a pixel-shift composite. Canon sRAW and mRAW present "
                "this way and carry subsampled chroma, so no per-site RGB exists in "
                "them; reshoot in full-size RAW.");
    };
    if (mode == "pixelshift" && !stacked) {
        throw RawError(SC_ERR_UNSUPPORTED,
                       name + ": single-shot mosaic, not a pixel-shift composite. Use "
                              "--mode superpixel.");
    }
    if (mode == "superpixel" && stacked) {
        if (!quad && !linear) stack_error();
        throw RawError(SC_ERR_UNSUPPORTED,
                       name + ": per-site composite, not a single-shot mosaic. Use "
                              "--mode pixelshift.");
    }
    std::vector<float> values;
    int h = 0, w = 0;
    if (stacked) {
        if (!quad && !linear) stack_error();
        stack_rgb01(f, quad, threads, values, h, w);
    } else {
        superpixel_rgb01(f, threads, values, h, w);
    }
    const std::size_t count = values.size();
    float* buffer = nullptr;
    if (count > 0) {
        buffer = static_cast<float*>(std::malloc(count * sizeof(float)));
        if (buffer == nullptr) throw RawError(SC_ERR_MEMORY, "out of memory");
        std::memcpy(buffer, values.data(), count * sizeof(float));
    }
    *out = buffer;
    *height = h;
    *width = w;
}

}  // namespace raw
}  // namespace scancore
