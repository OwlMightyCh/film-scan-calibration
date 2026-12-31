#include "scancore/io.hpp"
#include "../parallel.hpp"

#include <zlib.h>

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <limits>
#include <numeric>
#include <string>
#include <utility>
#include <vector>

namespace scancore {
namespace {

constexpr std::uint32_t kExrMagic = 0x01312f76u;

std::uint32_t load_u32(const std::uint8_t* p) {
    return static_cast<std::uint32_t>(p[0]) |
           (static_cast<std::uint32_t>(p[1]) << 8) |
           (static_cast<std::uint32_t>(p[2]) << 16) |
           (static_cast<std::uint32_t>(p[3]) << 24);
}

std::uint64_t load_u64(const std::uint8_t* p) {
    return static_cast<std::uint64_t>(load_u32(p)) |
           (static_cast<std::uint64_t>(load_u32(p + 4)) << 32);
}

std::int32_t load_i32(const std::uint8_t* p) {
    return static_cast<std::int32_t>(load_u32(p));
}

float load_f32(const std::uint8_t* p) {
    std::uint32_t bits = load_u32(p);
    float value;
    std::memcpy(&value, &bits, sizeof(value));
    return value;
}

double load_f64(const std::uint8_t* p) {
    std::uint64_t bits = load_u64(p);
    double value;
    std::memcpy(&value, &bits, sizeof(value));
    return value;
}

float half_bits_to_float(std::uint16_t h) {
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
            bits = sign | (static_cast<std::uint32_t>(e + 127) << 23) |
                   (mant << 13);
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
    if (size > 0 &&
        !in.read(reinterpret_cast<char*>(data.data()), size)) {
        throw IoError(std::string("cannot read ") + what + ": " + path);
    }
    return data;
}

void require_bytes(const std::vector<std::uint8_t>& data, std::size_t pos,
                   std::size_t count, const char* what) {
    if (count > data.size() || pos > data.size() - count) {
        throw IoError(std::string("EXR: truncated ") + what);
    }
}

std::string read_cstring(const std::vector<std::uint8_t>& data,
                         std::size_t& pos, const char* what) {
    std::size_t start = pos;
    while (pos < data.size() && data[pos] != 0) {
        ++pos;
    }
    if (pos >= data.size()) {
        throw IoError(std::string("EXR: truncated ") + what);
    }
    std::string out(reinterpret_cast<const char*>(data.data() + start),
                    pos - start);
    ++pos;
    return out;
}

struct ChannelInfo {
    std::string name;
    int pixel_type = 0;
    int x_sampling = 1;
    int y_sampling = 1;
    int bytes_per_sample = 0;
};

std::uint32_t bytes_per_sample_of(int pixel_type) {
    if (pixel_type == 1) {
        return 2;
    }
    if (pixel_type == 2) {
        return 4;
    }
    return 0;
}

const char* compression_name(int compression) {
    switch (compression) {
        case 0: return "NONE";
        case 1: return "RLE";
        case 2: return "ZIPS";
        case 3: return "ZIP";
        case 4: return "PIZ";
        case 5: return "PXR24";
        case 6: return "B44";
        case 7: return "B44A";
        case 8: return "DWAA";
        case 9: return "DWAB";
        default: return "unknown";
    }
}

void undo_zip(std::vector<std::uint8_t>& inflated) {
    // OpenEXR Zip: reorder bytes, then predictor, then zlib.
    const std::size_t n = inflated.size();
    if (n == 0) {
        return;
    }
    int prev = inflated[0];
    for (std::size_t i = 1; i < n; ++i) {
        int cur = (static_cast<int>(inflated[i]) + prev - 128) & 0xff;
        inflated[i] = static_cast<std::uint8_t>(cur);
        prev = cur;
    }
    std::vector<std::uint8_t> reordered(n);
    const std::size_t half = (n + 1) / 2;
    for (std::size_t k = 0; k < n; ++k) {
        reordered[k] = (k % 2 == 0) ? inflated[k / 2]
                                    : inflated[half + k / 2];
    }
    inflated.swap(reordered);
}

void decode_exr(const std::string& path, ExrHeader& header, int long_edge,
                const std::function<void(int, int)>& initialise, const BandSink& consume) {
    const std::vector<std::uint8_t> data = read_file_bytes(path, "EXR file");
    if (data.size() < 8) {
        throw IoError("EXR: file too short: " + path);
    }
    if (load_u32(data.data()) != kExrMagic) {
        throw IoError("EXR: bad magic number: " + path);
    }
    const std::uint32_t version_field = load_u32(data.data() + 4);
    if ((version_field & 0xffu) != 2u) {
        throw IoError("EXR: unsupported file version " +
                      std::to_string(version_field & 0xffu) + ": " + path);
    }
    const std::uint32_t flags = version_field & ~0xffu;
    if (flags & 0x200u) {
        throw IoError("EXR: tiled files are not supported (scanline only): " +
                      path);
    }
    if (flags & 0x800u) {
        throw IoError("EXR: non-image (deep) files are not supported: " + path);
    }
    if (flags & 0x1000u) {
        throw IoError("EXR: multi-part files are not supported: " + path);
    }
    if (flags & ~0x400u) {
        throw IoError("EXR: unsupported file flags: " + path);
    }

    std::size_t pos = 8;
    while (true) {
        if (pos >= data.size()) {
            throw IoError("EXR: truncated header: " + path);
        }
        if (data[pos] == 0) {
            ++pos;
            break;
        }
        const std::string name = read_cstring(data, pos, "attribute name");
        const std::string type = read_cstring(data, pos, "attribute type");
        require_bytes(data, pos, 4, "attribute size");
        const std::uint32_t size = load_u32(data.data() + pos);
        pos += 4;
        require_bytes(data, pos, size, "attribute value");
        ExrAttribute attr;
        attr.type = type;
        attr.raw.assign(data.begin() + static_cast<std::ptrdiff_t>(pos),
                        data.begin() + static_cast<std::ptrdiff_t>(pos + size));
        const std::uint8_t* v = data.data() + pos;
        pos += size;
        if (type == "string") {
            attr.string_value.assign(reinterpret_cast<const char*>(v), size);
        } else if (type == "float" && size == 4) {
            attr.number = load_f32(v);
        } else if (type == "double" && size == 8) {
            attr.number = load_f64(v);
        } else if (type == "int" && size == 4) {
            attr.number = static_cast<double>(load_i32(v));
        } else if (type == "v2f" && size == 8) {
            attr.vec[0] = load_f32(v);
            attr.vec[1] = load_f32(v + 4);
        } else if (type == "v2i" && size == 8) {
            attr.vec[0] = static_cast<double>(load_i32(v));
            attr.vec[1] = static_cast<double>(load_i32(v + 4));
        } else if (type == "box2i" && size == 16) {
            for (int i = 0; i < 4; ++i) {
                attr.vec[i] = static_cast<double>(load_i32(v + 4 * i));
            }
        } else if ((type == "compression" || type == "lineOrder") &&
                   size == 1) {
            attr.number = static_cast<double>(v[0]);
        }
        header[name] = std::move(attr);
    }

    const auto type_it = header.find("type");
    if (type_it != header.end() && type_it->second.type == "string" &&
        type_it->second.string_value != "scanlineimage") {
        throw IoError("EXR: unsupported file type '" +
                      type_it->second.string_value +
                      "' (only scanlineimage is supported): " + path);
    }

    const auto channels_it = header.find("channels");
    if (channels_it == header.end() || channels_it->second.type != "chlist") {
        throw IoError("EXR: missing channels attribute: " + path);
    }
    const std::vector<std::uint8_t>& chraw = channels_it->second.raw;
    std::vector<ChannelInfo> channels;
    std::size_t cpos = 0;
    while (true) {
        if (cpos >= chraw.size()) {
            throw IoError("EXR: truncated channel list: " + path);
        }
        if (chraw[cpos] == 0) {
            ++cpos;
            break;
        }
        std::size_t start = cpos;
        while (cpos < chraw.size() && chraw[cpos] != 0) {
            ++cpos;
        }
        if (cpos >= chraw.size()) {
            throw IoError("EXR: truncated channel name: " + path);
        }
        ChannelInfo ch;
        ch.name.assign(reinterpret_cast<const char*>(chraw.data() + start),
                       cpos - start);
        ++cpos;
        if (cpos + 16 > chraw.size()) {
            throw IoError("EXR: truncated channel entry: " + path);
        }
        ch.pixel_type = load_i32(chraw.data() + cpos);
        ch.x_sampling = load_i32(chraw.data() + cpos + 8);
        ch.y_sampling = load_i32(chraw.data() + cpos + 12);
        cpos += 16;
        if (ch.pixel_type != 1 && ch.pixel_type != 2) {
            throw IoError("EXR: channel '" + ch.name +
                          "' has unsupported pixel type " +
                          std::to_string(ch.pixel_type) +
                          " (only HALF and FLOAT are supported): " + path);
        }
        if (ch.x_sampling != 1 || ch.y_sampling != 1) {
            throw IoError("EXR: channel '" + ch.name +
                          "' is subsampled, which is not supported: " + path);
        }
        ch.bytes_per_sample =
            static_cast<int>(bytes_per_sample_of(ch.pixel_type));
        channels.push_back(std::move(ch));
    }

    if (channels.size() != 3) {
        std::string present;
        for (const auto& ch : channels) {
            if (!present.empty()) {
                present += ", ";
            }
            present += ch.name;
        }
        throw IoError("EXR: channels present are [" + present +
                      "]; R, G and B are required: " + path);
    }
    int channel_index[3] = {-1, -1, -1};
    const char* letters[3] = {"R", "G", "B"};
    for (int c = 0; c < 3; ++c) {
        for (std::size_t i = 0; i < channels.size(); ++i) {
            if (channels[i].name == letters[c]) {
                channel_index[c] = static_cast<int>(i);
            }
        }
    }
    if (channel_index[0] < 0 || channel_index[1] < 0 ||
        channel_index[2] < 0) {
        std::string present;
        for (const auto& ch : channels) {
            if (!present.empty()) {
                present += ", ";
            }
            present += ch.name;
        }
        throw IoError("EXR: channels present are [" + present +
                      "]; R, G and B are required: " + path);
    }

    const auto compression_it = header.find("compression");
    if (compression_it == header.end() || compression_it->second.type !=
                                              "compression" ||
        compression_it->second.raw.size() != 1) {
        throw IoError("EXR: missing compression attribute: " + path);
    }
    const int compression =
        static_cast<int>(compression_it->second.raw[0]);
    if (compression != 3 && compression != 2 && compression != 0) {
        throw IoError(std::string("EXR: unsupported compression ") +
                      std::to_string(compression) + " (" +
                      compression_name(compression) +
                      "); only NONE, ZIPS and ZIP are supported: " + path);
    }
    const std::uint32_t lines_per_block =
        compression == 3 ? 16u : 1u;

    const auto data_window_it = header.find("dataWindow");
    if (data_window_it == header.end() ||
        data_window_it->second.type != "box2i" ||
        data_window_it->second.raw.size() != 16) {
        throw IoError("EXR: missing dataWindow attribute: " + path);
    }
    const std::int64_t x_min =
        static_cast<std::int64_t>(data_window_it->second.vec[0]);
    const std::int64_t y_min =
        static_cast<std::int64_t>(data_window_it->second.vec[1]);
    const std::int64_t x_max =
        static_cast<std::int64_t>(data_window_it->second.vec[2]);
    const std::int64_t y_max =
        static_cast<std::int64_t>(data_window_it->second.vec[3]);
    if (x_max < x_min || y_max < y_min) {
        throw IoError("EXR: empty dataWindow: " + path);
    }
    const std::int64_t w64 = x_max - x_min + 1;
    const std::int64_t h64 = y_max - y_min + 1;
    if (w64 <= 0 || h64 <= 0 ||
        w64 > static_cast<std::int64_t>(std::numeric_limits<int>::max()) ||
        h64 > static_cast<std::int64_t>(std::numeric_limits<int>::max())) {
        throw IoError("EXR: dataWindow too large: " + path);
    }
    const int w = static_cast<int>(w64);
    const int h = static_cast<int>(h64);

    const auto line_order_it = header.find("lineOrder");
    if (line_order_it != header.end() &&
        line_order_it->second.type == "lineOrder") {
        const int order =
            static_cast<int>(line_order_it->second.number);
        if (order != 0) {
            throw IoError("EXR: unsupported lineOrder " +
                          std::to_string(order) +
                          " (only INCREASING_Y is supported): " + path);
        }
    }

    std::uint64_t bytes_per_line = 0;
    for (const auto& ch : channels) {
        bytes_per_line += static_cast<std::uint64_t>(w) *
                          static_cast<std::uint64_t>(ch.bytes_per_sample);
    }
    if (bytes_per_line > std::numeric_limits<std::uint32_t>::max()) {
        throw IoError("EXR: scanline too large: " + path);
    }

    const std::uint64_t nblocks64 =
        (static_cast<std::uint64_t>(h) + lines_per_block - 1) /
        lines_per_block;
    if (nblocks64 > std::numeric_limits<std::size_t>::max() / 8) {
        throw IoError("EXR: too many scanline blocks: " + path);
    }
    const std::size_t nblocks = static_cast<std::size_t>(nblocks64);
    require_bytes(data, pos, nblocks * 8, "offset table");
    std::vector<std::uint64_t> offsets(nblocks);
    for (std::size_t i = 0; i < nblocks; ++i) {
        offsets[i] = load_u64(data.data() + pos + i * 8);
    }

    const std::uint64_t pixel_count =
        static_cast<std::uint64_t>(w) * static_cast<std::uint64_t>(h);
    if (pixel_count > std::numeric_limits<std::size_t>::max() / 3) {
        throw IoError("EXR: image too large: " + path);
    }
    const std::size_t longest = std::max(h, w);
    const std::size_t factor = long_edge > 0 ? (longest + long_edge - 1) / long_edge : 1;
    const std::size_t out_h = h / factor, out_w = w / factor;
    initialise(out_h, out_w);

    // Align to both scanline chunks and box boundaries. Only the final band
    // consumes discarded bottom rows, so malformed trailing chunks still fail.
    const std::size_t unit = std::lcm<std::size_t>(factor, lines_per_block);
    const std::size_t band = unit * std::max<std::size_t>(1, 16 / unit);
    parallel_for((h + band - 1) / band, [&](std::size_t index) {
        const std::size_t first = index * band, end = std::min<std::size_t>(h, first + band);
        const std::size_t rows = end / factor - first / factor;
        std::vector<double> rgb(rows * out_w * 3);
        std::vector<std::uint8_t> inflated;
        for (std::size_t block = first / lines_per_block; block * lines_per_block < end; ++block) {
            const std::uint64_t off = offsets[block];
            if (off > data.size() || data.size() - off < 8) {
                throw IoError("EXR: chunk offset out of range: " + path);
            }
            const std::uint8_t* chunk = data.data() + off;
            const std::int32_t y = load_i32(chunk);
            const std::int32_t chunk_size = load_i32(chunk + 4);
            if (chunk_size < 0) {
                throw IoError("EXR: negative chunk size: " + path);
            }
            if (static_cast<std::uint64_t>(chunk_size) > data.size() - off - 8) {
                throw IoError("EXR: truncated chunk data: " + path);
            }
            const std::uint8_t* payload = chunk + 8;
            if (y < y_min || y > y_max || static_cast<std::size_t>(y - y_min) != block * lines_per_block) {
                throw IoError("EXR: chunk scanline out of dataWindow: " + path);
            }
            std::uint64_t remaining_rows =
                static_cast<std::uint64_t>(y_max - y + 1);
            const std::uint32_t nlines = static_cast<std::uint32_t>(
                std::min<std::uint64_t>(lines_per_block, remaining_rows));
            const std::uint64_t expected64 =
                static_cast<std::uint64_t>(nlines) * bytes_per_line;
            if (expected64 > std::numeric_limits<std::size_t>::max()) {
                throw IoError("EXR: scanline block too large: " + path);
            }
            const std::size_t expected = static_cast<std::size_t>(expected64);
            const std::uint8_t* raw = nullptr;
            if (compression == 0) {
                if (static_cast<std::uint64_t>(chunk_size) != expected) {
                    throw IoError("EXR: unexpected chunk size in NONE "
                                  "compression: " + path);
                }
                raw = payload;
            } else if (static_cast<std::size_t>(chunk_size) == expected) {
                raw = payload;
            } else if (static_cast<std::size_t>(chunk_size) < expected) {
                inflated.assign(expected, 0);
                uLongf dest_len = static_cast<uLongf>(expected);
                const int status =
                    uncompress(inflated.data(), &dest_len, payload,
                               static_cast<uLong>(chunk_size));
                if (status != Z_OK || dest_len != expected) {
                    throw IoError("EXR: zlib decompression failed: " + path);
                }
                undo_zip(inflated);
                raw = inflated.data();
            } else {
                throw IoError("EXR: chunk larger than its scanline block: " +
                              path);
            }

            const std::uint8_t* p = raw;
            for (std::uint32_t li = 0; li < nlines; ++li) {
                const std::uint64_t row =
                    static_cast<std::uint64_t>(y - y_min) + li;
                for (std::size_t ci = 0; ci < channels.size(); ++ci) {
                    const ChannelInfo& ch = channels[ci];
                    int rgb_slot = -1;
                    for (int c = 0; c < 3; ++c) {
                        if (channel_index[c] == static_cast<int>(ci)) {
                            rgb_slot = c;
                        }
                    }
                    const std::size_t row_bytes =
                        static_cast<std::size_t>(w) *
                        static_cast<std::size_t>(ch.bytes_per_sample);
                    if (rgb_slot >= 0 && row / factor < out_h && out_w) {
                        double* dst = rgb.data() + ((row - first) / factor) * out_w * 3 + rgb_slot;
                        auto convert = [&](auto sample) {
                            if (factor == 1) {
                                for (std::size_t x = 0; x < out_w; ++x) dst[x * 3] = sample(x);
                            } else {
                                for (std::size_t x = 0; x < out_w; ++x) {
                                    double sum = dst[x * 3];
                                    for (std::size_t dx = 0; dx < factor; ++dx)
                                        sum += sample(x * factor + dx);
                                    dst[x * 3] = sum;
                                }
                            }
                        };
                        if (ch.pixel_type == 1) {
                            convert([&](std::size_t x) {
                                return half_bits_to_float(p[2 * x] | (p[2 * x + 1] << 8));
                            });
                        } else {
                            convert([&](std::size_t x) { return load_f32(p + 4 * x); });
                        }
                    }
                    p += row_bytes;
                }
            }
        }
        if (factor > 1) {
            for (double& value : rgb) value /= static_cast<double>(factor * factor);
        }
        if (!rgb.empty()) consume(first / factor, rows, rgb.data());
    });
}

template<class Image>
Image read_image(const std::string& path) {
    Image image;
    decode_exr(path, image.header, 0, [&](int h, int w) {
        image.height = h;
        image.width = w;
        image.rgb.resize(static_cast<std::size_t>(h) * w * 3);
    }, [&](std::size_t first, std::size_t rows, const double* pixels) {
        std::copy_n(pixels, rows * image.width * 3, image.rgb.data() + first * image.width * 3);
    });
    return image;
}

}  // namespace

void stream_exr(const std::string& path, int long_edge,
                const std::function<void(int, int)>& initialise, const BandSink& consume) {
    ExrHeader header;
    decode_exr(path, header, long_edge, initialise, consume);
}

ExrImage read_exr_f32(const std::string& path) { return read_image<ExrImage>(path); }
ExrImageF64 read_exr_f64(const std::string& path) { return read_image<ExrImageF64>(path); }

}  // namespace scancore
