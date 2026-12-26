#pragma once

#include <cstddef>
#include <functional>
#include <limits>
#include <map>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

#include "scancore/cube.hpp"

namespace scancore {

// One light case of the chart model: reference spectrum name, light name and
// cut wavelength (chart_model.py:50 CASES entries).
struct LightCase {
    std::string reference;
    std::string light;
    double cut = 0.0;
};

// colorchecker_calibration.py:642.
std::string case_label(const LightCase& light_case);

// Result of the scipy.optimize.brentq C kernel (iterations counts loop passes,
// funcalls counts f evaluations including the two endpoints).
struct BrentResult {
    double root = 0.0;
    int iterations = 0;
    int funcalls = 0;
    bool converged = false;
};

// scipy.optimize.brentq Python wrapper defaults.
inline constexpr double kBrentqXtol = 2e-12;
inline constexpr double kBrentqRtol = 4.0 * std::numeric_limits<double>::epsilon();
inline constexpr int kBrentqMaxiter = 100;

// Transcription of the C kernel behind scipy.optimize.brentq
// (scipy/optimize/Zeros/brentq.c, BSD-3-Clause): f is called at xa and xb,
// then once per iteration. Throws std::invalid_argument with SciPy's ValueError
// text when the endpoints have the same sign. When iter passes without
// convergence converged is false and root is the last iterate (SciPy raises
// RuntimeError in its Python wrapper).
BrentResult brentq_scipy(const std::function<double(double)>& f, double xa, double xb,
                         double xtol = kBrentqXtol, double rtol = kBrentqRtol,
                         int iter = kBrentqMaxiter);

// Band description of one layer under one sensitivity fill mode
// (chart_model.py:184 extend_sens info).
struct BandInfo {
    double first_traced_nm = 0.0;
    std::string mode;
    std::vector<std::string> references;
    double ratio_median = 0.0;
    double ratio_min = 0.0;
    double ratio_max = 0.0;
};

// chart_model.py:217 tail_fill entry for one layer.
struct TailFill {
    std::string layer;
    double edge = 0.0;
    std::vector<double> fill;
    std::vector<std::string> references;
};

// route_c41.py:270 alternatives(): one sensitivity variant and its optional
// extra exposure (24 x 3) of the below-grid light.
struct AlternativeSpec {
    std::string group;
    std::string name;
    std::vector<double> sens;
    bool has_extra = false;
    std::vector<double> extra;
};

struct AlternativeResult {
    std::string group;
    std::string name;
    bool has_target = false;
    std::vector<double> T;  // 24 x 3, NaN where no target
    double s = 0.0;
    std::string error;  // target's ValueError text when !has_target
};

// route_c41.py:577 sensitivity_bands unmeasured entry.
struct UntracedBand {
    double first_traced_nm = 0.0;
    double held_share = 0.0;
    double prior_share = 0.0;
    std::vector<std::string> references;
    double ratio_median = 0.0;
    double ratio_min = 0.0;
    double ratio_max = 0.0;
};

// route_c41.py:541 sensitivity_bands result.
struct SensitivityBands {
    std::map<std::string, double> below;
    std::map<std::string, double> above;
    std::map<std::string, UntracedBand> unmeasured;
};

// route_c41.py:260 target_flags row.
struct TargetFlag {
    int patch = 0;  // 0-based patch index
    std::string flag;
    std::string detail;
};

struct TargetFlags {
    std::vector<TargetFlag> flags;
    SensitivityBands bands;
};

// Inputs evaluated from the engine's Python objects by calib_model_pack.
struct ModelPack {
    std::string folder;
    std::string stock;
    std::string sensor;
    std::string light;  // light spec ("daylight", "P:3200")
    std::string stem;
    std::string light_label;
    double dmax = 0.0;
    int n5 = 0;
    double k_mid = 0.0;
    double lo = 0.0;
    double hi = 0.0;
    std::vector<double> wl;
    std::vector<double> grid;           // sheet wavelength grid (400..700 nm)
    std::vector<double> sheet_lh;       // n
    std::vector<double> sheet_amounts;  // n x 3
    std::vector<double> sheet_phi;      // 3 x grid
    std::vector<double> sheet_dye;      // 3 x grid
    std::vector<double> sens_traced;    // 3 x wl
    std::map<std::string, std::vector<double>> sens_modes;  // mode -> 3 x wl
    std::map<std::string, std::map<std::string, BandInfo>> band_info;  // mode -> layer
    std::map<std::string, std::pair<std::vector<double>, std::vector<double>>> traced;  // layer -> (wl, val)
    std::map<std::string, std::vector<double>> spds;         // light name -> wl
    std::map<std::string, std::vector<double>> light_low;    // light name -> 300..380
    std::map<std::string, std::vector<double>> light_high;   // light name -> 700..830
    std::map<std::string, std::vector<double>> refs;         // name -> 24 x wl
    bool has_light_below_contrib = false;
    std::vector<double> light_below_contrib;  // 3
    std::vector<TailFill> short_tails;
    std::vector<TailFill> long_tails;
    std::vector<LightCase> cases;
    int central_index = 0;
    std::string cube_path;  // relative to the engine root
    std::string cube_sha256;
};

// Loads manifest.json and every array file of a pack folder. Verifies each
// array file against its manifest sha256 and throws std::runtime_error naming
// the file on a mismatch.
ModelPack load_model_pack(const std::string& folder);

// Pack reference spectrum (chart_model.py:77) and light SPD (chart_model.py:241).
const std::vector<double>& pack_reference(const ModelPack& pack, const std::string& name);
const std::vector<double>& pack_spd(const ModelPack& pack, const std::string& light_name);

// The C-41 chart model with the pack's sheet, Status M cube and sensitivities
// (route_c41.py:584 ChartModel). engine_root resolves the cube path recorded
// in the manifest.
class ChartModel {
public:
    ChartModel(ModelPack pack, const std::string& engine_root);

    const ModelPack& pack() const { return pack_; }
    const Cube& cube() const { return cube_; }

    // Current sensitivity (3 x wl); starts at band mode "prior".
    const std::vector<double>& sens() const { return sens_; }
    void set_sens(std::vector<double> sens);

    // sheet_model.py:81 Sheet.scan and route_c41.py:595 ChartModel.M.
    void scan(const double* logE3, std::size_t n, double* out) const;
    void M(const double* logE3, std::size_t n, double* out) const;
    // route_c41.py:598 inside.
    void inside(const double* logE, std::size_t n, char* out) const;
    // route_c41.py:601 amounts.
    void amounts(const double* logE, std::size_t n, double* out) const;
    // route_c41.py:606 masks.
    struct Masks {
        std::vector<char> inside;
        std::vector<char> cube;
        std::vector<double> scan;  // n x 3
        std::vector<char> nonneg;
    };
    Masks masks(const double* logE, std::size_t n) const;

    // chart_model.py:246 deltas. R is 24 x wl, S is wl, extra is 24 x 3 or null.
    std::vector<double> deltas(const std::vector<double>& R, const std::vector<double>& S, double cut,
                               const std::vector<double>* extra = nullptr) const;

    struct TargetResult {
        bool ok = false;
        std::vector<double> T;  // 24 x 3, NaN outside support; empty when !ok
        double s = 0.0;
        std::string error;  // ValueError text when !ok
    };
    // route_c41.py:614 target.
    TargetResult target(const std::vector<double>& R, const std::vector<double>& S, double cut,
                        double n5_g_density, const std::vector<double>* extra = nullptr) const;
    // target with an explicit sensitivity array (route_c41.py:270 alternatives).
    TargetResult target_with_sens(const std::vector<double>& sens, const std::vector<double>& R,
                                  const std::vector<double>& S, double cut, double n5_g_density,
                                  const std::vector<double>* extra) const;
    // route_c41.py:634 reasons.
    std::vector<std::string> reasons(const std::vector<double>& R, const std::vector<double>& S, double cut,
                                     double s, const std::vector<double>* extra = nullptr) const;

private:
    std::vector<double> deltas_with_sens(const std::vector<double>& sens, const std::vector<double>& R,
                                         const std::vector<double>& S, double cut,
                                         const std::vector<double>* extra) const;

    ModelPack pack_;
    Cube cube_;
    std::vector<double> sens_;
    std::vector<double> amount_cols_;  // 3 x sheet_lh samples, column-major input to np.interp
};

// colorchecker_calibration.py:646 build_targets over the pack's cases.
struct BuildTarget {
    bool ok = false;
    std::vector<double> T;
    double s = 0.0;
    std::string error;
};
std::vector<BuildTarget> build_targets(const ChartModel& model, double n5_g_density);

// route_c41.py:541 sensitivity_bands.
SensitivityBands sensitivity_bands(const ModelPack& pack, const std::string& light_name);

// route_c41.py:529 band_text.
std::string band_text(const UntracedBand& band);

// route_c41.py:260 target_flags; also reports the sensitivity bands it computes.
TargetFlags target_flags(const ChartModel& model, const ModelPack& pack, const LightCase& light_case,
                         double s0);

// route_c41.py:270 alternatives: the sensitivity variants and the model-level
// target of each (target_lab through the print chain is not part of this layer).
std::vector<AlternativeSpec> alternative_specs(const ChartModel& model, const ModelPack& pack,
                                               const LightCase& light_case);
std::vector<AlternativeResult> chart_alternatives(const ChartModel& model, const ModelPack& pack,
                                                  const LightCase& light_case, double n5_g_density);

}  // namespace scancore
