#pragma once

#include <cstddef>
#include <cstdint>
#include <functional>
#include <map>
#include <optional>
#include <stdexcept>
#include <string>
#include <vector>

#include "scancore/roll.hpp"

namespace scancore {

// ------------------------------------------------------------- frame cache
// Versioned native frame cache: a fixed little-endian header, a zero-filled
// gap to the page-aligned pixel block, raw RGB pixels, and zero padding to the
// page boundary. The anchored frame cache carries the anchored EXR's half bits.
inline constexpr std::uint32_t kFrameCacheMagic = 0x43464353u;  // "SCFC"
inline constexpr std::uint32_t kFrameCacheVersion = 1;
// Bumped whenever the native frame computation changes; part of the frame
// cache identity so older native frames are not reused.
inline constexpr const char* kNativeImplementationRevision = "scancore-anchor-1";

enum class FramePixelType : std::uint32_t {
    Half = 0,     // binary16 bits, uint16 RGB interleaved
    Float32 = 1,  // float32 RGB interleaved
    Float64 = 2,  // float64 RGB interleaved
};
std::uint32_t frame_pixel_size(FramePixelType type);

struct FrameCacheSpec {
    int height = 0;
    int width = 0;
    int channels = 3;
    FramePixelType pixel_type = FramePixelType::Half;
    std::string identity;
    std::string capture_metadata;  // EXR capture_metadata attribute
    std::map<std::string, std::string> exr_attributes;  // other EXR header attributes
    std::string implementation_revision = kNativeImplementationRevision;
};

struct FrameCacheHeader {
    std::uint32_t version = kFrameCacheVersion;
    int height = 0;
    int width = 0;
    int channels = 3;
    FramePixelType pixel_type = FramePixelType::Half;
    std::uint64_t pixel_offset = 0;
    std::uint64_t pixel_bytes = 0;
    std::string identity;
    std::string capture_metadata;
    std::map<std::string, std::string> exr_attributes;
    std::string implementation_revision;
};

class FrameCacheError : public std::runtime_error {
public:
    explicit FrameCacheError(const std::string& message) : std::runtime_error(message) {}
};

std::size_t frame_cache_page_size();
std::uint64_t frame_cache_pixel_bytes(const FrameCacheSpec& spec);
std::uint64_t frame_cache_pixel_offset(const FrameCacheSpec& spec);
// Header + page padding + pixel block padded to a page boundary.
std::uint64_t frame_cache_file_size(const FrameCacheSpec& spec);

// Atomic write: temp file in path's directory, fsync, rename over path.
void write_frame_cache(const std::string& path, const FrameCacheSpec& spec, const void* pixels);
// Writes the whole file into an open descriptor (truncated first). Used by
// the density store's proxy writer for its own temp-file protocol.
void write_frame_cache_fd(int fd, const FrameCacheSpec& spec, const void* pixels);

FrameCacheHeader read_frame_cache_header(const std::string& path);

struct FrameCacheData {
    FrameCacheHeader header;
    std::vector<std::uint8_t> pixels;  // header.pixel_bytes bytes in C order
};
FrameCacheData read_frame_cache(const std::string& path);

// Read-only memory-mapped view. data() is page-aligned; mapped_length() is the
// page-aligned length mapped from data() to the end of the mapping.
class FrameCacheView {
public:
    FrameCacheView() = default;
    ~FrameCacheView();
    FrameCacheView(FrameCacheView&& other) noexcept;
    FrameCacheView& operator=(FrameCacheView&& other) noexcept;
    FrameCacheView(const FrameCacheView&) = delete;
    FrameCacheView& operator=(const FrameCacheView&) = delete;

    static FrameCacheView open(const std::string& path);

    const FrameCacheHeader& header() const { return header_; }
    const std::uint8_t* data() const { return data_; }
    std::uint64_t data_bytes() const { return header_.pixel_bytes; }
    std::uint64_t mapped_length() const { return mapped_length_; }
    const std::uint16_t* half() const;
    const float* floats() const;
    const double* doubles() const;

private:
    FrameCacheHeader header_;
    void* map_ = nullptr;
    std::size_t map_size_ = 0;
    const std::uint8_t* data_ = nullptr;
    std::uint64_t mapped_length_ = 0;
};

}  // namespace scancore
