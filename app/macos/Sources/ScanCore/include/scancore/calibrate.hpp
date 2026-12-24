#pragma once

#include <array>
#include <functional>
#include <limits>
#include <stdexcept>
#include <string>
#include <vector>

#include "scancore/chart.hpp"
#include "scancore/fit_stages.hpp"
#include "scancore/residuals.hpp"
#include "scancore/spectra.hpp"

namespace scancore {

// colorchecker_calibration.py:95 COMPILED_TOL.
inline constexpr double kCompiledTol = 1e-5;

// The caller's chart frame and analysis arguments (analysis_main's C-41
// inputs). rgb is height x width x 3 float32, RGB interleaved, row-major.
struct ChartInput {
    int width = 0;
    int height = 0;
    const float* rgb = nullptr;
    std::string frame_name;          // chart.name (progress text and messages)
    bool has_roll_anchor = true;     // capture_metadata carries a non-empty roll_anchor
    std::string roll_anchor;         // roll_anchor text
    std::vector<Vec2> corners;       // pixel centres of patches 1, 6, 19, 24
    double window = kGridWindow;     // --window (0.45)
    std::vector<int> exclude;        // --exclude, 1-based patch numbers
};

// Thrown when the cancel flag is set at a progress call or between work
// phases. Distinct from engine errors (ChartError, RouteAbort, ...).
class CalibrationCancelled : public std::runtime_error {
public:
    CalibrationCancelled() : std::runtime_error("calibration cancelled") {}
};

// colorchecker_calibration.py:1056 parse_corners: "X,Y" strings to pixel
// centres. Throws ChartError::Kind::Fail with the Python SystemExit text
// ("ABORT: corner ... is not X,Y") for a malformed item.
std::vector<Vec2> parse_corners(const std::vector<std::string>& items);

// One colorchecker_calibration.py:121 progress(k, n, text, step) call.
struct ProgressEvent {
    int k = 0;
    int n = 0;
    std::string text;
    bool step = true;  // true: '[k/n] text' line, false: '  (k/n) text' counter
};

// One entry of report.json stages_out (analysis_main:1365-1373).
struct StageReport {
    std::string name;
    std::string text;
    std::string basis_label;
    double rms_density = 0.0;
    double rms_density_before = 0.0;
    int n_outside = 0;
    std::size_t n_params = 0;
    bool eligible = true;
    std::vector<std::string> at_limit;
    std::vector<double> values;
    BlockStats in_block;  // "in"
    double loo_mean = std::numeric_limits<double>::quiet_NaN();
    double loo_colours = std::numeric_limits<double>::quiet_NaN();
    double loo_greys = std::numeric_limits<double>::quiet_NaN();
    double loo_max = std::numeric_limits<double>::quiet_NaN();
    std::vector<double> loo;
    std::vector<double> de;
};

// analysis_main:1381 recommended (name, text, basis_label).
struct RecommendedStage {
    std::string name;
    std::string text;
    std::string basis_label;
};

// analysis_main step 12 compiled check.
struct CompiledCheck {
    double max_dk = 0.0;
    std::string text;
};

// analysis_main's C-41 report fields the app reads (report.json).
struct ChartReport {
    RecommendedStage recommended;
    std::vector<StageReport> stages;
    std::vector<FlagRow> flags;  // flag, where, detail in Python's order
    CompiledCheck compiled_check;
    int exit_code = 0;           // 0 or 3 (compiled check failed)
    double exposure_central = 0.0;
    int target_outside = 0;
    Bracket bracket;
    std::vector<AlternativeRow> alternatives;
    std::vector<ProgressEvent> progress;
    std::array<std::vector<std::string>, kRoutePatches> flags_by_patch;
};

// analysis_main steps 1-12 for the C-41 route (colorchecker_calibration.py:1086).
// Steps 1-3 and 5: corner homography, 24-patch extraction, flags, N5 anchor,
// model targets and flags, usable mask, central Lab and Kfill. Steps 4-11:
// calibration_pass plus the route's stage_extras, basis_label, target_outside
// and recommended_flags. Step 12: native compiled check, max |dk| over the
// usable K rows between the fit's chain emulation and film.hpp
// density_crosstalk + print_adjustment with Route control_values. Each CC
// fail() throws ChartError::Kind::Fail (or RouteAbort from RouteSetup) with
// the "ABORT: ..." SystemExit text. on_progress receives every progress()
// call in order on the caller. The cancel predicate may run concurrently on
// multiple workers. A true result throws CalibrationCancelled on the caller
// after joining the workers.
ChartReport analyse_chart(const ChartInput& input, const ChartModel& model,
                          const RouteSetup& setup, std::size_t threads,
                          const ProgressCallback& on_progress = ProgressCallback(),
                          const std::function<bool()>& cancel = std::function<bool()>());

// Same, building the ChartModel from the model pack and the engine checkout
// root (the folder holding builds/ and dctl/).
ChartReport analyse_chart(const ChartInput& input, const ModelPack& model_pack,
                          const RouteSetup& setup, const std::string& engine_root,
                          std::size_t threads,
                          const ProgressCallback& on_progress = ProgressCallback(),
                          const std::function<bool()>& cancel = std::function<bool()>());

// Route helpers shared with the complete-result driver (Calibrate/Full.cpp).
struct C41StageExtras {
    double rms_density = 0.0;
    double rms_density_before = 0.0;
    int n_outside = 0;
};
void c41_master_k(const RouteSetup& setup, const double* T, std::size_t n, bool clip, double* out);
void c41_chain_k(const RouteSetup& setup, const double* K, std::size_t n, const double* values,
                 RouteBasis basis, bool clip, double* out);
C41StageExtras c41_stage_extras(const RouteSetup& setup, const double* Kfill,
                                const std::vector<double>& values, RouteBasis basis,
                                const std::vector<char>& usable, const double* Tm0,
                                const double* Tm0u);
int c41_target_outside(const double* Tm0u, const std::vector<char>& usable);
void c41_recommended_flags(const RouteSetup& setup, const double* Kfill, const double* T0,
                           const double* values, const RouteStage& rec_stage,
                           const std::string& rec_name, const std::vector<char>& usable,
                           const SensitivityBands& bands, std::vector<FlagRow>& flag_rows,
                           std::array<std::vector<std::string>, kRoutePatches>& flags_by_patch);
double c41_compiled_dk(const RouteSetup& setup, const double* K, std::size_t n,
                       const double* values, RouteBasis basis);

namespace detail {
int outside_count(const double* rgb);
bool input_clip(const double* rgb);
bool check_quadrant(double qmax);
void set_compiled_check(ChartReport& report, double dk, std::size_t n_usable);
}  // namespace detail

}  // namespace scancore
