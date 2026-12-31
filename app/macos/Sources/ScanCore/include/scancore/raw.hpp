#pragma once

#include <cstddef>
#include <cstdint>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace scancore {
namespace raw {

// A decoding or EXIF failure carrying a scancore status code.
class RawError : public std::runtime_error {
public:
    RawError(int status, const std::string& message)
        : std::runtime_error(message), status_(status) {}
    int status() const { return status_; }

private:
    int status_;
};

// Native-service classification of one capture file (open and identify only,
// no unpack).
enum class Support {
    Supported = 0,
    // Lossy DNG without a JPEG library, an unknown compression, Foveon, or a
    // decoder LibRaw marks unsupported.
    UnsupportedCompression = 1,
    // Damaged or not a raw file.
    Unreadable = 2,
};

// Wording used by the native service checks and the native converter for a
// capture probe_support will not decode.
inline constexpr const char* kUnsupportedCompressionMessage =
    "this raw file's compression is not supported.";
inline constexpr const char* kUnreadableMessage =
    "this file cannot be read as a camera raw.";

// Tells whether this LibRaw build can decode path, from opening and
// identifying it without unpacking.
Support probe_support(const std::string& path);

// rawpy raw_image_visible: planes is 0 for a 2-D mosaic (raw_image),
// otherwise the number of interleaved planes (3 or 4).
struct VisibleView {
    const std::uint16_t* pointer = nullptr;
    int height = 0;
    int width = 0;
    int planes = 0;
    std::int64_t row_stride_bytes = 0;
};

// rawpy raw_pattern: an n x n grid (size 0 when rawpy returns None).
struct Pattern {
    bool present = false;
    int size = 0;
    std::vector<int> cells;
};

// Every value rawpy exposes for the decode path (rawpy/_rawpy.pyx:562-855).
struct RawFields {
    VisibleView visible;
    int num_colors = 0;
    int black[4] = {0, 0, 0, 0};
    int white_level = 0;
    std::string color_desc;
    Pattern pattern;
    // rawpy ImageSizes (rawpy/_rawpy.pyx:306 and :661).
    int raw_height = 0;
    int raw_width = 0;
    int height = 0;
    int width = 0;
    int top_margin = 0;
    int left_margin = 0;
    int iheight = 0;
    int iwidth = 0;
    double pixel_aspect = 0.0;
    int flip = 0;
    int crop_left_margin = 0;
    int crop_top_margin = 0;
    int crop_width = 0;
    int crop_height = 0;
};

// Owns one LibRaw instance opened and unpacked without postprocessing.
class Decoder {
public:
    // unpack = false opens the file for thumbnail() alone: the image data
    // stays unread.
    explicit Decoder(const std::string& path, bool unpack = true);
    ~Decoder();
    Decoder(const Decoder&) = delete;
    Decoder& operator=(const Decoder&) = delete;

    VisibleView visible() const;
    Pattern pattern() const;
    RawFields fields() const;
    std::string info_json() const;
    // format: 1 = JPEG, 2 = BITMAP (rawpy.ThumbFormat values).
    void thumbnail(std::vector<std::uint8_t>& data, int& format);

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

// Opens paths concurrently on up to threads workers (<= 0: the default
// worker count); throws the first error after every worker has joined.
std::vector<std::unique_ptr<Decoder>> decode_concurrent(
    const std::vector<std::string>& paths, int threads);

// sc_read_exif: request is a JSON array of paths or
// {"paths": [...], "threads": n}; returns the result JSON object.
std::string read_exif_json(const std::string& request_json);

// sc_raw_read_rgb01: allocates *out with malloc (release with free).
void read_rgb01(const std::string& path, const std::string& mode, int threads,
                float** out, int* height, int* width);

}  // namespace raw
}  // namespace scancore
