#pragma once

#include <array>
#include <cstdint>
#include <functional>
#include <map>
#include <optional>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

#include "scancore/io.hpp"
#include "scancore/roll.hpp"

namespace scancore {

// raw_to_exr_personal.py:1775 CHANNELS.
inline constexpr char kChannels[3] = {'R', 'G', 'B'};
// raw_to_exr_personal.py:2047 MIN_PATCH_PIXELS.
inline constexpr int kMinPatchPixels = 32;
// raw_to_exr_personal.py:2073 MERGED_EXTS, plus the native frame cache.
inline constexpr const char* kMergedExts[4] = {".tif", ".tiff", ".exr", ".frame"};
// raw_to_exr_personal.py:2073 DOWN_SAMPLE.
inline constexpr int kPreviewDownSample = 8;
// Gaussian kernel default sigma.
inline constexpr double kHistSmoothSigma = 1.5;

// Validates one exposure value (raw_to_exr_personal.py:1780 valid_seconds).
// Kind::Fatal carries the SystemExit text; InvalidArgument is a ValueError.
class MeasureError : public std::runtime_error {
public:
    enum class Kind { InvalidArgument, Fatal };
    MeasureError(Kind kind, const std::string& message);
    Kind kind() const { return kind_; }

private:
    Kind kind_;
};

// --------------------------------------------------------------- decoded data

// H x W x 3 float32 in RGB interleaved order (read_exr output order).
struct RgbImage {
    int height = 0;
    int width = 0;
    std::vector<float> rgb;
};

// read_merged_arrays: image plus capture metadata. A frame without
// "kind": "trichrome_merge" carries {"foreign": true}.
struct MergedArrays {
    RgbImage image;
    JsonValue meta;
};

// Pixel box (x0, y0, x1, y1), raw_to_exr_personal.py:1925 resolve_roi.
struct Box {
    int x0 = 0;
    int y0 = 0;
    int x1 = 0;
    int y1 = 0;
    std::array<int, 4> to_array() const { return {x0, y0, x1, y1}; }
};

// resolve_roi roi argument: None (central 50%), a fraction in (0, 1], or an
// explicit 4-value box (truncated by int(v) as Python does).
struct RoiSpec {
    enum class Kind { None, Fraction, Box };
    Kind kind = Kind::None;
    double fraction = 0.5;
    std::array<double, 4> box = {0.0, 0.0, 0.0, 0.0};

    static RoiSpec none() { return RoiSpec(); }
    static RoiSpec fraction_of(double f);
    static RoiSpec from_box(double x0, double y0, double x1, double y1);
    static RoiSpec from_box(const std::array<double, 4>& b);
};

Box resolve_roi(int h, int w, const RoiSpec& roi);

// raw_to_exr_personal.py:2131 load_merged_frame on decoded arrays.
struct MergedFramePlanes {
    std::array<std::vector<double>, 3> planes;  // ROI values per channel
    Box box;
    JsonValue meta;
};
MergedFramePlanes load_merged_frame(const MergedArrays& arrays, const RoiSpec& roi);

// Already-unpacked raw capture (rawpy stand-in). `colors` holds a CFA index
// per pixel; desc has one letter per CFA index, e.g. "RGBG".
struct MosaicArrays {
    int height = 0;
    int width = 0;
    const std::uint16_t* image = nullptr;
    const std::uint8_t* colors = nullptr;
    std::vector<double> black;
    double white = 0.0;
    std::string desc;
};

struct LinearPlanes {
    std::map<char, std::vector<double>> planes;
    Box box;
    std::map<char, double> spans;
};

// raw_to_exr_personal.py:1968 load_linear_planes on decoded mosaic arrays.
LinearPlanes load_linear_planes(const MosaicArrays& arrays, const RoiSpec& roi);

// ---------------------------------------------------------------- file input

// Header attributes only, parsed without decoding pixels (EXR).
ExrHeader read_exr_header(const std::string& path);
// Merged EXR image via IO read_exr_f32 (R, G, B channels).
RgbImage read_exr_rgb(const std::string& path);
// raw_to_exr_personal.py:2109 read_merged_arrays. EXR via IO read_exr_f32,
// TIFF via IO read_tiff_u16 (16-bit RGB, values kept on the 0..65535 scale).
MergedArrays read_merged_arrays(const std::string& path);
// raw_to_exr_personal.py:2679 merged_frame_meta; {} when none.
JsonValue merged_frame_meta(const std::string& path);
// raw_to_exr_personal.py:2697 merged_frame_exposures; object {R,G,B} with null
// or the stored value.
JsonValue merged_frame_exposures(const std::string& path);

// raw_to_exr_personal.py:2453 load_preview for merged EXR / TIFF.
struct LoadPreviewResult {
    std::vector<double> display;  // floor(h/downsample) rows x floor(w/downsample)
    int height = 0;               // display rows
    int width = 0;                // display cols
    int raw_height = 0;
    int raw_width = 0;
};
LoadPreviewResult load_preview(const std::string& path, int downsample = kPreviewDownSample);
// Raw mosaic branch of load_preview: uint16 values minus mean black level.
LoadPreviewResult load_preview_mosaic(const std::uint16_t* values, int height, int width,
                                      double black_mean, int downsample = kPreviewDownSample);

// --------------------------------------------------------- frame arguments

struct ExposureOverride {
    enum class Kind { None, Scalar, PerChannel };
    Kind kind = Kind::None;
    double seconds = 0.0;
    std::array<std::optional<double>, 3> per_channel;
    std::optional<double> for_channel(int ch) const;  // override_for:1917
};

struct FrameArg {
    std::string path;
    ExposureOverride override_value;
};

// raw_to_exr_personal.py:1895 parse_frame_arg.
FrameArg parse_frame_arg(const std::string& arg);
// raw_to_exr_personal.py:2657 parse_shutter_input.
double parse_shutter_input(const std::string& text);
// raw_to_exr_personal.py:1780 valid_seconds on a metadata JSON value.
double valid_seconds(const JsonValue& value, const std::string& label);

struct ExifRecord {
    std::optional<double> exposure_s;
    std::optional<double> iso;
    std::optional<double> f_number;
};

// Looks up EXIF exposure seconds for a raw capture (None when absent).
using ExifProvider = std::function<std::optional<double>(const std::string& path)>;

// raw_to_exr_personal.py:2704 missing_exposures.
struct MissingExposure {
    int index = 0;
    std::optional<int> channel;  // nullopt: a raw file (channel None)
    std::string path;
};
std::vector<MissingExposure> missing_exposures(const std::vector<std::string>& frame_args,
                                               const ExifProvider& exif = {});

// raw_to_exr_personal.py:2740 ensure_exposures; ask returns a shutter string
// or nullopt for a cancelled dialog.
std::optional<std::vector<std::string>> ensure_exposures(
    const std::string& name, const std::optional<std::vector<std::string>>& frame_args,
    const std::function<std::optional<std::string>(const std::string& label)>& ask,
    const ExifProvider& exif = {});

// --------------------------------------------------------------- measurement

// raw_to_exr_personal.py:2010 bimodality.
bool bimodality(const std::vector<double>& values, std::size_t max_sample = 50000);

struct RobustStats {
    double mean = 0.0;
    double std = 0.0;
    int n = 0;
    int dropped = 0;  // non-finite values removed
};
// raw_to_exr_personal.py:2050 robust_stats; throws MeasureError::Fatal with
// the SystemExit text when the ROI is too small or collapses.
RobustStats robust_stats(const std::vector<double>& values, const std::string& label);

struct HistVerdict {
    bool valid = false;
    std::array<std::vector<double>, 3> finite;  // R, G, B; empty when invalid
    std::string verdict;
    std::string colour;  // "crimson" or "green"
};
// raw_to_exr_personal.py:2478 hist_verdict.
HistVerdict hist_verdict(const std::array<std::vector<double>, 3>& planes);

using HistPlanes = std::array<std::vector<double>, 3>;
// raw_to_exr_personal.py:2597 frame_hist_planes, merged frame. `cache`, when
// non-null, is reused across ROI updates.
HistPlanes frame_hist_planes(const std::string& merged_arg, const RoiSpec& box,
                             MergedArrays* cache = nullptr);
// Raw capture branch: three R, G, B LED captures (decoded arrays supplied).
HistPlanes frame_hist_planes_raw(const std::vector<std::string>& frame_args,
                                 const std::vector<const MosaicArrays*>& arrays,
                                 const RoiSpec& box);

// One decoded merged frame.
struct RoiFrameView {
    RgbImage image;
    JsonValue meta;
};
struct PreviewU8 {
    std::vector<std::uint8_t> values;  // grey: h*w; rgb: h*w*3
    int height = 0;
    int width = 0;
    int step = kPreviewDownSample;
};
PreviewU8 roi_preview_grey(const RgbImage& image);
PreviewU8 roi_preview_rgb(const RgbImage& image);
// `box` holds raw corner values as the caller
// sent them (floats allowed; invalid boxes yield state "invalid").
JsonValue roi_measure(const RgbImage& image, const std::vector<double>& box);

// raw_to_exr_personal.py:2630 pick_roi_for_frame, non-interactive part:
// preview, frame size and initial box (a valid previous box or central 50%).
struct PickInitial {
    LoadPreviewResult preview;
    int downsample = kPreviewDownSample;
    Box initial_box;
    std::optional<Box> prev_box;  // kept only when valid on this frame
    std::string message;          // note printed for an invalid previous box
};
PickInitial pick_roi_initial(const std::string& name,
                             const std::vector<std::string>& frame_args,
                             const std::optional<std::array<double, 4>>& prev_box);

// Frame statistics (measure_frame output for channels R, G, B).
struct RawFrameInput {
    const MosaicArrays* arrays = nullptr;
    ExifRecord exif;
};
// raw_to_exr_personal.py:2156 measure_frame: single merged file or three raw
// captures (raw payloads and EXIF supplied by the caller).
JsonValue measure_frame(const std::vector<std::string>& args, const RoiSpec& roi = RoiSpec::none(),
                        const std::vector<RawFrameInput>& raws = {});

// raw_to_exr_personal.py:2238 crosstalk_matrix (null when not all raw).
JsonValue crosstalk_matrix(const JsonValue& frame);
// raw_to_exr_personal.py:2265 density.
JsonValue density(const JsonValue& frame, const JsonValue& reference,
                  const std::string& reference_name = "plain-light");
// raw_to_exr_personal.py:2287 density_exr_scale.
JsonValue density_exr_scale(const JsonValue& frame);
// raw_to_exr_personal.py:2296 patch_snr.
JsonValue patch_snr(const JsonValue& frame);

// raw_to_exr_personal.py:2307 require_one_input_kind; frame_sets preserves
// dict order, each value is the frame-arg list or nullopt.
void require_one_input_kind(
    const std::vector<std::pair<std::string, std::optional<std::vector<std::string>>>>&
        frame_sets);

// ROI validation; sizes preserves frame order.
std::map<std::string, Box> validate_rois(
    const JsonValue& answer,
    const std::vector<std::pair<std::string, std::pair<int, int>>>& sizes);

// Per-frame record read from a merged file
// (dimensions and missing exposures).
struct PreparedFrame {
    std::string path;
    int height = 0;
    int width = 0;
    std::vector<std::string> missing;
};
PreparedFrame inspect_merged_frame(const std::string& path);

// raw_to_exr_personal.py:2327 run_extraction. FrameSetInput::raw, when
// non-empty, supplies decoded raw captures and EXIF for non-merged arguments.
struct FrameSetInput {
    bool present = false;
    std::vector<std::string> args;
    std::vector<RawFrameInput> raw;
};
struct ExtractionInput {
    FrameSetInput plain;
    FrameSetInput dmin;
    FrameSetInput dmax;
    std::string roll_id;
    std::string out_path;  // empty: do not write a file
    std::map<std::string, RoiSpec> rois;  // "plain", "dmin", "dmax"
    std::string film_family = "reversal";
};
// Returns the record; writes json.dumps(record, indent=1) to out_path when set.
JsonValue run_extraction(const ExtractionInput& input);

// raw_to_exr_personal.py:815 FAMILY_PATCHES.
std::pair<std::string, std::string> family_patches(const std::string& film_family);

}  // namespace scancore
