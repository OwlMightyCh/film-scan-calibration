#pragma once

#include <array>
#include <complex>
#include <cstddef>
#include <cstdint>
#include <map>
#include <optional>
#include <stdexcept>
#include <string>
#include <vector>

namespace scancore {

// Long-set constants from raw_to_exr_personal.py:110, :113, :114, :1317,
// :1449-:1452.
inline constexpr int kLongSetWorkers = 2;
inline constexpr double kLongClipHi = 0.85;
inline constexpr double kLongBlendLo = 0.60;
inline constexpr const char* kLongPositions[6] = {
    "R", "G", "B", "R long", "G long", "B long"};
inline constexpr double kFitShortMin = 6e-4;
inline constexpr double kRegFmax = 0.25;
inline constexpr int kRegGrid = 4;
inline constexpr double kRegMinPeak = 0.05;

// SystemExit equivalent for the long-set input checks. Warnings holds lines
// printed before raising (check_long_exposures).
class LongCheckError : public std::runtime_error {
public:
    explicit LongCheckError(const std::string& message);
    std::vector<std::string> warnings;
};

// raw_to_exr_personal.py:1320 check_long_count (raises on a partial frame).
int check_long_count(const std::vector<std::string>& files);
// raw_to_exr_personal.py:1335 check_long_tiffs.
void check_long_tiffs(const std::vector<std::string>& files);

struct LongExif {
    std::optional<double> exposure_s;
};
// raw_to_exr_personal.py:1346 check_long_exposures. Returns the WARNING lines
// printed on success; on a bad pair raises LongCheckError carrying the
// warnings emitted before the error.
std::vector<std::string> check_long_exposures(
    const std::vector<std::string>& files,
    const std::map<std::string, LongExif>& exif);

struct LongDftPeak {
    double y = 0.0;
    double x = 0.0;
    double value = 0.0;
};

// raw_to_exr_personal.py:1394 _bin2: 2x2 float32 mean on a crop to even size.
std::vector<float> long_bin2(const float* img, int height, int width,
                             int& out_h, int& out_w);
// raw_to_exr_personal.py:1401 _window: float32 mean removal, then double Hann
// outer product.
std::vector<double> long_window(const float* a, int height, int width);
// raw_to_exr_personal.py:1408 _dft_peak over an h x w complex spectrum.
LongDftPeak long_dft_peak(const std::vector<std::complex<double>>& spectrum,
                          int height, int width, double cy, double cx,
                          double half, double step);

struct LongPhasePeak {
    double sy = 0.0;
    double sx = 0.0;
    double peak = 0.0;
};
// raw_to_exr_personal.py:1423 _phase_peak on prepared h x w double images.
LongPhasePeak long_phase_peak(const double* a, const double* b, int height,
                              int width);

struct LongTileWarp {
    int row = 0;
    int col = 0;
    double sy = 0.0;
    double sx = 0.0;
    double peak = 0.0;
    bool accepted = false;
    double cy = 0.0;  // full-res tile centre
    double cx = 0.0;
    double dy = 0.0;  // -2 * sy, full-res displacement
    double dx = 0.0;
};

struct LongWarp {
    std::array<double, 2> t{{0.0, 0.0}};                 // ty, tx
    std::array<std::array<double, 2>, 2> A{{{0.0, 0.0}, {0.0, 0.0}}};
    std::array<double, 2> centre{{0.0, 0.0}};
    double peak = 0.0;
    int tiles = 0;
    std::optional<double> tile_rms;
    double max_disp = 0.0;
    bool ok = false;
    bool global_phase = false;
    LongPhasePeak global;
    std::vector<LongTileWarp> tile_results;
};

// raw_to_exr_personal.py:1455 estimate_warp.
LongWarp long_estimate_warp(const float* ref, const float* mov, int height,
                            int width, double k0);

// raw_to_exr_personal.py:1522 _lanczos3 in float32.
float long_lanczos3(float x);

// raw_to_exr_personal.py:1552 warp_image. out and valid are height x width.
void long_warp_image(const float* img, int height, int width,
                     const LongWarp& reg, std::vector<float>& out,
                     std::vector<std::uint8_t>& valid);

struct LongRatioFit {
    std::optional<double> k;
    std::optional<double> c;
    int bins = 0;
    std::optional<double> max_resid_pct;
    bool ok = false;
    std::optional<std::string> reason;
};

// raw_to_exr_personal.py:1575 fit_long_ratio.
LongRatioFit long_fit_ratio(const float* short_plane, const float* long_plane,
                            const std::uint8_t* valid, int height, int width,
                            double k0);

// raw_to_exr_personal.py:1667 blend weights: clip((LONG_CLIP_HI - long) /
// (LONG_CLIP_HI - LONG_BLEND_LO), 0, 1) in float32, zero where invalid.
std::vector<float> long_blend_weights(const float* long_warped,
                                      const std::uint8_t* valid, int height,
                                      int width);

struct LongMergeInfo {
    std::optional<double> k0;
    std::optional<double> k;
    std::optional<double> c;
    std::optional<double> offset_short;
    std::optional<std::array<double, 2>> shift_px;
    std::optional<std::array<std::array<double, 2>, 2>> affine;
    std::optional<double> max_disp_px;
    bool shift_applied = false;
    std::optional<double> peak;
    std::optional<int> tiles;
    std::optional<double> tile_rms_px;
    std::optional<int> fit_bins;
    std::optional<double> fit_max_resid_pct;
    double long_fraction = 0.0;
    std::optional<std::string> fallback;
};

// JSON object with every key of the merge_long_channel info dict, in
// insertion order; unset values are null.
std::string long_merge_info_json(const LongMergeInfo& info);

struct LongMergeResult {
    std::vector<float> merged;          // height x width float32
    LongMergeInfo info;
    std::optional<double> k0;           // raw median ratio when computed
    std::optional<LongWarp> reg;        // estimate_warp result when it ran
    std::optional<LongRatioFit> fit;    // fit_long_ratio result when it ran
};

// raw_to_exr_personal.py:1622 merge_long_channel.
LongMergeResult merge_long_channel(const std::vector<float>& short_plane,
                                   const std::vector<float>& long_plane,
                                   int height, int width);

}  // namespace scancore
