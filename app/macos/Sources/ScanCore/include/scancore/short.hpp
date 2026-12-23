#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace scancore {

// ---------------------------------------------------------------- addressing
// The raw fields the short merge reads from one already-unpacked capture.

// Raw image size margins.
struct RawGeometry {
    int top_margin = 0;
    int left_margin = 0;
    int crop_left_margin = 0;
    int crop_top_margin = 0;
    int crop_width = 0;
    int crop_height = 0;
};

// image is raw_image_visible, the first sample of a row-major uint16 buffer.
// A pixel-shift quad stack has planes == 4 (shape H x W x 4, planes ordered
// R, G1, B, G2) and colours == raw.num_colors. A Bayer mosaic has planes ==
// 0 (shape H x W) and a 2x2 pattern. row_stride_bytes is the distance between
// rows in bytes; 0 means contiguous (width x planes x 2).
struct RawCapture {
    const std::uint16_t* image = nullptr;
    int height = 0;
    int width = 0;
    int planes = 0;
    int colours = 1;
    std::ptrdiff_t row_stride_bytes = 0;
    int black_level_per_channel[4] = {0, 0, 0, 0};
    int white_level = 0;
    bool has_pattern = true;
    int pattern[2][2] = {{0, 1}, {1, 2}};
    RawGeometry geometry;
};

// Float32 black levels and channel ranges
// (white minus black floored at 1, the green one from the mean of the two
// green black levels). bl holds (R, G1, G2, B) for (ri, g1i, g2i, bi); den
// holds (R, G, B).
struct Levels {
    float bl[4] = {0.f, 0.f, 0.f, 0.f};
    float den[3] = {0.f, 0.f, 0.f};
};
Levels merge_levels(const int black[4], int white_level, int ri, int g1i, int g2i,
                    int bi);

// The cropped, even-sized view of a Bayer
// mosaic and its margins. base points to the view origin, row_stride_bytes
// is the original image row length in bytes (a crop keeps its parent's
// stride), y0/x0 are the margins after the crop (their parity selects the CFA
// site offsets). error is "unsupported raw layout" when the stride is too
// small for the cropped row.
struct MosaicView {
    const std::uint16_t* base = nullptr;
    int height = 0;
    int width = 0;
    std::ptrdiff_t row_stride_bytes = 0;
    int y0 = 0;
    int x0 = 0;
    std::string error;
};
MosaicView crop_view(const RawCapture& raw);

// What the merge consumes: sample pointers, row strides
// in bytes between output rows, step in samples between output pixels (4 for
// a quad stack, 2 for a Bayer mosaic), output size and levels. error is empty
// on success, else the _quad_inputs/_bayer_inputs reason.
struct MergeSpec {
    int height = 0;
    int width = 0;
    int step = 0;
    const std::uint16_t* r = nullptr;
    const std::uint16_t* g1 = nullptr;
    const std::uint16_t* g2 = nullptr;
    const std::uint16_t* b = nullptr;
    std::ptrdiff_t r_stride = 0;
    std::ptrdiff_t g_stride = 0;
    std::ptrdiff_t b_stride = 0;
    float bl[4] = {0.f, 0.f, 0.f, 0.f};  // r_bl, g_bl1, g_bl2, b_bl
    float den[3] = {0.f, 0.f, 0.f};      // r_den, g_den, b_den
    std::string error;
};
// Merge spec for three pixel-shift quad stacks.
MergeSpec quad_inputs(const RawCapture raws[3]);
// Merge spec for three single-shot Bayer mosaics.
MergeSpec bayer_inputs(const RawCapture raws[3]);

// ----------------------------------------------------------------- orientation
// Orientation (mirror, turns clockwise by 90 degrees); turns is
// taken modulo 4.
struct MergeOrientation {
    bool mirror = true;
    int turns = 0;
};
bool needs_turn(const MergeOrientation& orientation, bool rotate_180);

// ---------------------------------------------------------------- merge kernel
// The merge arithmetic of raw_to_exr_personal.py, equal operation
// for operation to stack_rgb01 / superpixel_rgb01, apply_anchor, the flat
// gain and the horizontal flip plus optional 180-degree rotation. flat, when
// not null, is height x width x 3 float32 in the source (unflipped)
// orientation; anchor_gain, when not null, is three float32 gains R, G, B.
struct MergeOptions {
    const float* flat = nullptr;
    const float* anchor_gain = nullptr;
    bool rotate_180 = false;
    MergeOrientation orientation;
};

// Source-orientation float32 RGB output (stack_rgb01/superpixel_rgb01 times
// flat then anchor). Returns 2 when step is not 4 or 2 (nothing written).
int merge_rgb_f32(const MergeSpec& spec, const float* flat,
                  const float* anchor_gain, float* rgb);

// Output size after rotate_180 and orientation (odd turns swap height and
// width when the orientation is applied).
void short_output_size(const MergeSpec& spec, const MergeOptions& options,
                       int& height, int& width);

// Oriented float32 (H' x W' x 3); returns 2 for an unsupported step.
int merge_short_f32(const MergeSpec& spec, const MergeOptions& options, float* out);

// Oriented half bits (H' x W' x 3): the merge, then the orientation, then the
// conversion to half float. Returns 0 when every half is finite, 1 when
// some value does not fit half float (inf or NaN; bits are still written), 2 for an unsupported step (nothing written).
int merge_short_half(const MergeSpec& spec, const MergeOptions& options,
                     std::uint16_t* out_half);

// ---------------------------------------------------------------- half
// float32 -> binary16 round to nearest even, subnormals included, overflow to
// infinity; NaN payload top bits and sign preserved as the hardware
// conversion (__fp16) and numpy astype(float16) produce. Equal to
// native/convert.c:56 half_from_float.
std::uint16_t half_from_float(float value);

// to_half (raw_to_exr_personal.py:1056): convert count values. Returns 0 when
// every half is finite, 1 when some value is inf or NaN (bits still written);
// the Python refusal is `not np.isfinite(half).all()`.
int to_half(const float* values, std::size_t count, std::uint16_t* out);

// ---------------------------------------------------------------- flat models
// fit_flat_model (raw_to_exr_personal.py:348) returns the polynomial
// coefficients and degree: columns ordered i outer (0..degree), j inner
// (0..degree-i), term xn^i * yn^j, least squares in double.
struct FlatModel {
    std::vector<double> coeffs;
    int degree = 4;
};

// flat2d is height x width double (fit_flat_model casts its input with
// .astype(np.float64); a float32 plane converts exactly).
FlatModel fit_flat_model(const double* flat2d, int height, int width, int degree = 4,
                         int subsample = 4, int robust_iters = 1,
                         double clip_sigma = 3.0);

// eval_flat_gain (raw_to_exr_personal.py:371): float32 design and
// coefficients, row-chunked, gain = 1 / clip(model / peak, 1/max_gain, 1).
// Throws std::runtime_error when the model peak is not positive or every
// value is NaN (nanmax without a value).
void eval_flat_gain(const double* coeffs, int degree, int height, int width,
                    float* out, double max_gain = 3.0, int chunk_rows = 256);
void eval_flat_gain(const FlatModel& model, int height, int width, float* out,
                    double max_gain = 3.0, int chunk_rows = 256);

// build_flat_models (raw_to_exr_personal.py:402) over the three given
// float32 channel planes: flats[0] is the R channel of the R flat, flats[1]
// the G channel of the G flat, flats[2] the B channel of the B flat.
std::vector<FlatModel> build_flat_models(const float* const flats[3], int height,
                                         int width, int degree = 4, int subsample = 4,
                                         int robust_iters = 1, double clip_sigma = 3.0);

// The height x width x 3 float32 gain array merge_triplet stacks from three
// models (channel order R, G, B).
void eval_flat_gain_rgb(const FlatModel models[3], int height, int width, float* rgb,
                        double max_gain = 3.0, int chunk_rows = 256);

// ---------------------------------------------------------------- triplet
enum class ShortMode { PixelShift, Superpixel };

struct ShortMergeRequest {
    ShortMode mode = ShortMode::PixelShift;
    RawCapture raw[3];                  // R, G, B captures, already unpacked
    const float* flat_rgb = nullptr;    // optional H x W x 3 float32 gains
    const float* anchor_gain = nullptr; // optional 3 float32 gains R, G, B
    bool rotate_180 = false;
    MergeOrientation orientation;
    std::string out_path;               // empty: merge only, no file written
    std::string capture_metadata;       // OpenEXR capture_metadata attribute
    int exr_threads = 1;                // block compression workers
};

struct ShortMergeResult {
    int status = 0;       // 0 ok; 1 half overflow (nothing written); 2 layout/step error
    std::string error;    // reason when status != 0
    int height = 0;       // oriented output height
    int width = 0;        // oriented output width
};

// One short triplet end to end: mode selects quad_inputs or bayer_inputs,
// merge_short_half does the merge, orientation and half conversion, and
// write_exr_half_rgb writes out_path when non-empty. Status 1 returns
// error "half-float overflow" without writing the file, matching the
// engine's to_half refusal; status 2 carries the layout reason.
ShortMergeResult merge_short_triplet(const ShortMergeRequest& request);

}  // namespace scancore
