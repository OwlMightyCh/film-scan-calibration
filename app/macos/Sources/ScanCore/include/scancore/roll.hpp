#pragma once

#include <cstddef>
#include <cstdint>
#include <map>
#include <optional>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

namespace scancore {

// Exact JSON value used by roll records and request parsing. Integers stay
// 64-bit instead of passing through a double so that sizes and nanosecond
// timestamps round-trip without precision loss.
struct JsonValue {
    enum class Kind { Null, Bool, Int, Double, String, Array, Object };
    Kind kind = Kind::Null;
    bool boolean = false;
    std::int64_t integer = 0;
    double number = 0.0;
    std::string string;
    std::vector<JsonValue> array;
    std::map<std::string, JsonValue> object;
    std::vector<std::string> keys;  // object keys in document order, set by parse_json

    bool is_null() const { return kind == Kind::Null; }
    bool is_bool() const { return kind == Kind::Bool; }
    bool is_int() const { return kind == Kind::Int; }
    bool is_double() const { return kind == Kind::Double; }
    bool is_number() const { return kind == Kind::Int || kind == Kind::Double; }
    bool is_string() const { return kind == Kind::String; }
    bool is_array() const { return kind == Kind::Array; }
    bool is_object() const { return kind == Kind::Object; }
    bool contains(const std::string& key) const;
    const JsonValue* find(const std::string& key) const;
};

// Parses one JSON document; throws std::runtime_error on malformed input.
JsonValue parse_json(const std::string& text);
// Serialises a value. indent < 0 writes compact JSON; indent >= 1 writes
// json.dump-style indented output.
std::string dump_json(const JsonValue& value, int indent = -1);

// Orientation: mirror left-right when mirror, then rotate clockwise
// by turns * 90 degrees. The default is the horizontal flip of the camera
// frame (film is photographed from its back).
class Orientation {
public:
    explicit Orientation(bool mirror = true, int turns = 0);

    bool mirror() const { return mirror_; }
    int turns() const { return turns_; }

    Orientation rotate_right() const;
    Orientation rotate_left() const;
    Orientation flip_h() const;
    Orientation flip_v() const;

    bool is_default() const { return mirror_ && turns_ == 0; }
    bool portrait() const { return turns_ % 2 == 1; }
    const std::string& label() const;
    // (mirror, turns) to do to a frame already in the default orientation.
    std::pair<bool, int> relative() const { return {!mirror_, turns_}; }

    JsonValue to_request() const;
    std::string to_request_json() const;
    // request JSON object; malformed values raise std::invalid_argument.
    static Orientation from_request(const JsonValue& request);
    static Orientation from_request_json(const std::string& text);

    static Orientation default_orientation() { return Orientation(true, 0); }

    // Applies relative() to an H x W (channels == 1) or
    // H x W x C array in the default orientation.
    template <typename T>
    struct Applied {
        int height = 0;
        int width = 0;
        int channels = 0;
        std::vector<T> data;
    };

    template <typename T>
    Applied<T> apply(const T* values, int height, int width, int channels = 1) const {
        if (height < 0 || width < 0 || channels <= 0) {
            throw std::invalid_argument("invalid array shape");
        }
        const std::pair<bool, int> rel = relative();
        int h = height;
        int w = width;
        std::vector<T> cur(values, values + static_cast<std::size_t>(h) * w * channels);
        if (rel.first) {
            std::vector<T> flipped(cur.size());
            for (int y = 0; y < h; ++y) {
                for (int x = 0; x < w; ++x) {
                    for (int c = 0; c < channels; ++c) {
                        flipped[(static_cast<std::size_t>(y) * w + x) * channels + c] =
                            cur[(static_cast<std::size_t>(y) * w + (w - 1 - x)) * channels + c];
                    }
                }
            }
            cur.swap(flipped);
        }
        const int k = ((-rel.second) % 4 + 4) % 4;
        for (int turn = 0; turn < k; ++turn) {
            const int nh = w;
            const int nw = h;
            std::vector<T> next(cur.size());
            for (int y = 0; y < nh; ++y) {
                for (int x = 0; x < nw; ++x) {
                    for (int c = 0; c < channels; ++c) {
                        // np.rot90 k=1: out[y][x] = in[x][w-1-y]
                        next[(static_cast<std::size_t>(y) * nw + x) * channels + c] =
                            cur[(static_cast<std::size_t>(x) * w + (w - 1 - y)) * channels + c];
                    }
                }
            }
            cur.swap(next);
            h = nh;
            w = nw;
        }
        Applied<T> out;
        out.height = h;
        out.width = w;
        out.channels = channels;
        out.data = std::move(cur);
        return out;
    }

    template <typename T>
    Applied<T> apply(const std::vector<T>& values, int height, int width,
                     int channels = 1) const {
        return apply(values.data(), height, width, channels);
    }

private:
    bool mirror_ = true;
    int turns_ = 0;
};

namespace preflight {

inline constexpr const char* kRawExts[] = {
    ".dng", ".arw", ".arq", ".cr2", ".cr3", ".nef", ".nrw", ".raf"};
inline constexpr const char* kTiffExts[] = {".tif", ".tiff"};
inline constexpr const char* kLongPositions[] = {
    "R", "G", "B", "R long", "G long", "B long"};
std::vector<std::string> raw_exts();
std::vector<std::string> tiff_exts();
std::vector<std::string> long_positions();

// Process-wide switch: TIFF files count as scan captures in folder checks,
// grouping and fingerprints. Default true (TIFF files are listed).
bool tiff_captures();
void set_tiff_captures(bool enabled);

// Check / Preflight (sets entries carry files, flat, frame).
struct Check {
    std::string level;
    std::string code;
    std::string text;
    std::optional<int> frame;

    Check() = default;
    Check(std::string lvl, std::string c, std::string t,
          std::optional<int> f = std::nullopt)
        : level(std::move(lvl)), code(std::move(c)), text(std::move(t)), frame(f) {}
};

struct FrameSet {
    std::vector<std::string> files;
    bool flat = false;
    std::optional<int> frame;
};

struct Preflight {
    std::vector<std::string> files;
    std::vector<std::vector<std::string>> frames;
    std::optional<std::vector<std::string>> flats;
    std::vector<Check> checks;
    std::vector<FrameSet> sets;
};

// Sort key: last number in the stem as an integer, then name.
// Numbers wider than 64 bits compare correctly through their decimal text.
struct SortKey {
    std::string number;  // normalised decimal digits; sentinel 10^18 if none
    std::string name;
    bool operator<(const SortKey& other) const;
    bool operator==(const SortKey& other) const;
};
SortKey sort_key(const std::string& path);

// Flat frame test: path or content (SHA-256) match.
bool is_flat_frame(const std::string& path, const std::vector<std::string>& flats);

std::vector<std::string> list_scan_frames(const std::string& in_dir,
                                          const std::vector<std::string>& exts,
                                          const std::vector<std::string>& flats = {});

std::int64_t counter_stride(const std::vector<std::int64_t>& counters);
struct CounterGaps {
    std::int64_t stride = 1;
    std::vector<std::string> problems;
    std::vector<std::string> gaps;
};
CounterGaps counter_gaps(const std::vector<std::string>& files,
                         const std::vector<std::int64_t>& counters);

// Last three as flats; throws std::runtime_error carrying the
// SystemExit message when fewer than six files are present.
std::pair<std::vector<std::string>, std::vector<std::string>> last_three_as_flats(
    const std::vector<std::string>& files);

// Grouping helpers.
std::vector<std::vector<std::string>> group_frames(
    const std::vector<std::string>& files, int per);
std::optional<std::vector<int>> flat_positions(
    const std::vector<std::string>& all_files,
    const std::vector<std::string>& flat_paths);
bool flat_is_one_set(const std::optional<std::vector<int>>& positions, int total,
                     bool long_set);
std::vector<FrameSet> build_sets(
    const std::vector<std::string>& all_files,
    const std::vector<std::vector<std::string>>& frames,
    const std::optional<std::vector<std::string>>& flat_paths,
    const std::optional<std::vector<int>>& flat_positions);
std::vector<Check> flat_anchor_checks(const std::vector<FrameSet>& sets,
                                      std::optional<int> dmin_frame,
                                      std::optional<int> dmax_frame);
std::vector<Check> counter_checks(const std::vector<std::string>& files);

// How the app's `flats` argument arrives: null, "last", a list of paths, or a
// truthy non-list value (which preflight rejects as bad_flats).
struct FlatsArg {
    enum class Kind { None, Last, Paths, Invalid };
    Kind kind = Kind::None;
    std::vector<std::string> paths;

    static FlatsArg none() { return FlatsArg{}; }
    static FlatsArg last() {
        FlatsArg a;
        a.kind = Kind::Last;
        return a;
    }
    static FlatsArg of(std::vector<std::string> list) {
        FlatsArg a;
        a.kind = Kind::Paths;
        a.paths = std::move(list);
        return a;
    }
    static FlatsArg invalid() {
        FlatsArg a;
        a.kind = Kind::Invalid;
        return a;
    }
};

Preflight check_folder(const std::string& in_dir, const std::string& mode,
                       const FlatsArg& flats, bool long_set,
                       std::optional<int> dmin_frame = std::nullopt,
                       std::optional<int> dmax_frame = std::nullopt);

// EXIF map and formatters.
struct ExifValues {
    std::optional<double> exposure_s;
    std::optional<double> iso;
    std::optional<double> f_number;
};
using ExifMap = std::map<std::string, ExifValues>;

std::optional<double> exif_value(const ExifMap& exif, const std::string& path,
                                 const std::string& key);
std::string fmt_number(const std::optional<double>& value);
std::string fmt_shutter(const std::optional<double>& seconds);
std::string fmt_exposure(const std::string& key,
                         const std::optional<double>& value);
std::string deviation_text(const std::string& key, const std::optional<double>& value,
                           const std::optional<double>& mode);

// check_exposures. exiftool_missing reproduces the
// shutil.which("exiftool") guard when the caller reports exiftool absent.
std::vector<Check> check_exposures(const Preflight& pf, const ExifMap& exif,
                                   bool exiftool_missing = false);

}  // namespace preflight



namespace pictures {

int stride(int height, int width, int max_side);

std::vector<float> srgb_to_linear(const float* values, std::size_t count);

// Display: one exposure for the three channels together, then
// gamma 1/2.2. Input H x W x 3 float32, output H x W x 3 uint8.
std::vector<std::uint8_t> display(const float* rgb, int height, int width);

// Channel coordinates: (index, (y, x)) for R, two greens, B.
struct ChannelCoords {
    int ri = 0, ry = 0, rx = 0;
    int g1i = 0, g1y = 0, g1x = 0;
    int g2i = 0, g2y = 0, g2x = 0;
    int bi = 0, by = 0, bx = 0;
};
ChannelCoords channel_coords(const int pattern[2][2]);

// A sampled channel plus the frame size the Python functions report in info.
struct SampledChannel {
    std::vector<float> data;  // sampled height x width, float32, C order
    int height = 0;
    int width = 0;
    int full_width = 0;
    int full_height = 0;
};

struct PixelShiftInput {
    const std::uint16_t* pixels = nullptr;  // height x width x planes, C order
    std::size_t row_values = 0;  // samples from one row to the next, 0 = packed
    int height = 0;
    int width = 0;
    int planes = 0;
    int num_colors = -1;  // negative means absent: rawpy default planes
    std::vector<int> black_levels;
    int white_level = 0;
};
SampledChannel pixelshift_channel(const PixelShiftInput& input, int index,
                                  int max_side);

struct RawSizes {
    int top_margin = 0;
    int left_margin = 0;
    int crop_left_margin = 0;
    int crop_top_margin = 0;
    int crop_width = 0;
    int crop_height = 0;
};
struct SuperpixelInput {
    const std::uint16_t* mosaic = nullptr;  // height x width, C order
    std::size_t row_values = 0;  // samples from one row to the next, 0 = packed
    int height = 0;
    int width = 0;
    RawSizes sizes;
    int pattern[2][2] = {{0, 1}, {1, 2}};
    std::vector<int> black_levels;
    int white_level = 0;
};
SampledChannel superpixel_channel(const SuperpixelInput& input, int index,
                                  int max_side);

// TIFF channel over scancore::read_tiff_u16.
SampledChannel tiff_channel(const std::string& path, int index, int max_side);

std::vector<std::uint8_t> mirror_horizontal(const std::vector<std::uint8_t>& rgb,
                                            int height, int width);

// Stack three sampled channels, apply display then the default mirror, equal
// to pictures.true on the channels the decoders would have produced.
std::vector<std::uint8_t> true_picture(const std::vector<float>& r,
                                       const std::vector<float>& g,
                                       const std::vector<float>& b, int height,
                                       int width);

}  // namespace pictures

}  // namespace scancore
