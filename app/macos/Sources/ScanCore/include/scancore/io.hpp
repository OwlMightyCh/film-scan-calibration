#pragma once

#include <cstddef>
#include <cstdint>
#include <functional>
#include <map>
#include <stdexcept>
#include <string>
#include <vector>

namespace scancore {

class IoError : public std::runtime_error {
public:
    explicit IoError(const std::string& message) : std::runtime_error(message) {}
};

// One EXR header attribute, parsed for the types the writers emit and kept raw
// for everything else. `raw` always holds the attribute value bytes.
struct ExrAttribute {
    std::string type;
    std::string string_value;
    double number = 0.0;
    double vec[4] = {0.0, 0.0, 0.0, 0.0};
    std::vector<std::uint8_t> raw;
};

using ExrHeader = std::map<std::string, ExrAttribute>;

struct ExrImage {
    int width = 0;
    int height = 0;
    std::vector<float> rgb;  // H x W x 3, RGB interleaved
    ExrHeader header;
};

struct ExrImageF64 {
    int width = 0;
    int height = 0;
    std::vector<double> rgb;  // H x W x 3, RGB interleaved
    ExrHeader header;
};

// Scanline OpenEXR, compression NONE/ZIPS/ZIP, channels R, G and B of type
// HALF or FLOAT (any order in the file). other compressions and channel types
// are refused with IoError.
ExrImage read_exr_f32(const std::string& path);
ExrImageF64 read_exr_f64(const std::string& path);

// Initialise once with output height/width, then consume disjoint RGB row
// bands concurrently (first row, row count, pixels valid during the call).
using BandSink = std::function<void(std::size_t, std::size_t, const double*)>;
void stream_exr(const std::string& path, int long_edge,
                const std::function<void(int, int)>& initialise, const BandSink& consume);

inline constexpr const char* kDisplayP3IccPath =
    "/System/Library/ColorSync/Profiles/Display P3.icc";

std::vector<std::uint8_t> read_icc_profile(
    const std::string& path = kDisplayP3IccPath);

// Clip to [0, 1], multiply by 65535, round ties to even.
std::uint16_t float_to_u16(double value);
std::vector<std::uint16_t> to_u16_pixels(const double* rgb, std::size_t count);

struct TiffImage {
    int width = 0;
    int height = 0;
    std::vector<std::uint16_t> rgb;  // H x W x 3, RGB interleaved, host order
    std::vector<std::uint8_t> icc_profile;
};

// Uncompressed, contiguous 16-bit RGB classic TIFF.
void write_tiff_u16(const std::string& path, const std::uint16_t* rgb,
                    int height, int width,
                    const std::vector<std::uint8_t>& icc_profile);
void write_tiff_zip(const std::string& path, const std::uint16_t* rgb,
                    int height, int width, const std::vector<std::uint8_t>& icc_profile,
                    int level = 4);
void write_tiff(const std::string& path, const double* rgb, int height,
                int width);
void write_tiff_f32(const std::string& path, const float* rgb, int height,
                    int width);

// Uncompressed contiguous 16-bit RGB classic TIFF reader; carries the
// ICC_PROFILE (tag 34675) bytes when present.
TiffImage read_tiff_u16(const std::string& path);

}  // namespace scancore
