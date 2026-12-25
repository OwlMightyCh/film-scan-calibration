#pragma once

#include <array>
#include <cstddef>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "scancore/residuals.hpp"
#include "scancore/spectra.hpp"

namespace scancore {

class RouteWorkspace;

// ECN-2 ADX16 calibration route data and model (engine/colorchecker/route_ecn2.py).
// Constants: DMAX = 3.30, ST 2065-3 k = (1.00, 0.92, 0.95), CV0 = 1520/65535.
inline constexpr double kEcn2Dmax = 3.30;
inline constexpr double kEcn2Cv0 = 1520.0 / 65535.0;

// Precomputed ECN-2 model pack (packaging/calibration_packs/calib_ecn2_pack.py):
// one Vision3 stock on one camera folder. Arrays are little-endian float64.
struct Ecn2Pack {
    std::string folder, stock, camera, display_name, stem;
    std::string cube_path, cube_sha256;
    double logH_mid = 0.0;
    int n5 = 21;
    double divide = 3.30;
    std::size_t wn = 0;
    std::vector<double> wl;
    std::map<std::string, std::vector<double>> refs;  // 24 x wn
    std::vector<double> sens_traced;                  // 3 x wn
    struct Layer {
        std::vector<double> traced_wl, traced_val;    // cp.traced_sensitivity
        std::vector<double> uv_wl, uv_val;            // finite samples of log_sensitivity
        std::vector<double> amount, logh;             // neutral_tab[l]: amount asc, logH asc
    };
    std::array<Layer, 3> layers;                      // cyan, magenta, yellow
    std::vector<double> dye_grid, dye, phi;           // DYE (3 x nd), PHI_n (3 x nd)
    std::vector<TailFill> short_tails, long_tails;
    std::vector<std::string> warnings;
    std::vector<double> illum_wl;
    std::map<std::string, std::vector<double>> illums;
    std::vector<double> daylight_basis_wl, s0, s1, s2;
    std::array<double, 9> p3_xyz_to_rgb{}, aces_rgb_to_xyz{}, aces_cat_d65{};
    bool has_sn_inv = false;
    std::array<double, 9> sn_inv{};
    std::array<double, 3> d65_wp{};
};

Ecn2Pack load_ecn2_pack(const std::string& folder);

// One DCTL control parsed like colorchecker_calibration.py:137 parse_controls.
struct Ecn2Control {
    enum class Kind { Slider, CheckBox, ComboBox };
    std::string name, label, type;
    Kind kind = Kind::Slider;
    double default_value = 0.0, min = 0.0, max = 0.0, step = 0.0;
    std::vector<std::string> ids, labels;
};

std::vector<Ecn2Control> ecn2_parse_controls(const std::string& path);

// Locus curve of Printer Lights ADX16.dctl (parse_printer_lights): Curve(g, R, B).
struct Ecn2Curve {
    std::vector<double> g, R, B;
    void s_ext(double x, double out[3]) const;
    bool supported(double x) const { return x >= g.front() && x <= g.back(); }
};

struct Ecn2Segment {
    bool has_upper = false;
    double upper = 0.0, r0 = 0.0, gi = 0.0, sr = 0.0, b0 = 0.0, sb = 0.0;
};

struct Ecn2StockTable {
    Ecn2Curve curve;
    std::array<double, 3> grey{};
    std::string id;
    double clamp_lo = 0.0, clamp_hi = 0.0;
    std::vector<Ecn2Segment> segs;
};

// parse_printer_lights(path): keyed by stock key (50D, 250D, 200T, 500T).
std::map<std::string, Ecn2StockTable> ecn2_parse_printer_lights(const std::string& path);

struct Ecn2CrosstalkTable {
    std::array<double, 3> P{}, t{};
    double Sn[3][3]{};
    double N[3][3]{};
    std::string id;
};

std::map<std::string, Ecn2CrosstalkTable> ecn2_parse_crosstalk(const std::string& path);

// Light set of colorchecker_calibration.light_set for an ECN-2 route.
struct Ecn2LightSet {
    std::string label;
    std::vector<LightCase> cases;
    int central_index = 0;
    std::map<std::string, std::vector<double>> spds;
};
Ecn2LightSet ecn2_light_set(const Ecn2Pack& pack, const std::string& spec);

// route_ecn2.uv_weight entries in layer order (cyan, magenta, yellow).
struct Ecn2UvEntry {
    std::string layer;
    bool traced = true;  // false: Python None (no traced sample below 380 nm)
    double share = 0.0;
};
// colorchecker_calibration.light_on for the ECN-2 named lights: fills out on
// wl (ascending 1 nm steps); returns false where Python returns None.
bool ecn2_light_on(const Ecn2Pack& pack, const std::string& light_name,
                   const std::vector<double>& wl, std::vector<double>& out);
// colorchecker_calibration.light_below_exposure for the ECN-2 traced curves.
bool ecn2_light_below_exposure(const Ecn2Pack& pack, const std::string& light_name,
                               const std::vector<double>& spd_wl,
                               std::vector<double>& out);

std::vector<Ecn2UvEntry> ecn2_uv_weight(const Ecn2Pack& pack, const std::string& light_name,
                                        const std::vector<double>& spd_wl);

// route_ecn2.Ecn2Model: the scene engine's forward model on the pack arrays.
class Ecn2Model {
public:
    Ecn2Model(const Ecn2Pack& pack, const Cube& cube);

    const std::vector<double>& sens() const { return sens_; }
    void set_sens(std::vector<double> sens);

    // Per-layer log exposure (n, 3) -> normalised scanner density (n, 3).
    void scan(const double* logH, std::size_t n, double* out) const;
    // cv: tetralerp_unit(cube, clip(scan, 0, 1)).
    void cv(const double* scan, std::size_t n, double* out) const;
    // Per-layer dye amounts of the forward model at log exposure logH.
    void amounts(const double* logH, std::size_t n, double* out) const;
    struct Masks {
        std::vector<char> support, cube, nonneg;
        std::vector<double> scan;
    };
    Masks masks(const double* L, std::size_t n) const;

    struct TargetResult {
        bool ok = false;
        std::vector<double> T;  // 24 x 3 CV, NaN outside support/cube/amounts
        double s = 0.0;
        std::string error;
    };
    TargetResult target(const std::vector<double>& R, const std::vector<double>& S, double cut,
                        double n5_apd_g, const std::vector<double>* extra = nullptr) const;
    TargetResult target_with_sens(const std::vector<double>& sens, const std::vector<double>& R,
                                  const std::vector<double>& S, double cut, double n5_apd_g,
                                  const std::vector<double>* extra) const;
    std::vector<std::string> reasons(const std::vector<double>& R, const std::vector<double>& S,
                                     double cut, double s, const std::vector<double>* extra = nullptr) const;
    std::vector<double> deltas(const std::vector<double>& R, const std::vector<double>& S,
                               double cut, const std::vector<double>* extra = nullptr) const;

    const Ecn2Pack& pack() const { return *pack_; }
    double logH_mid() const { return pack_->logH_mid; }
    const std::vector<double>& env_amount(std::size_t layer) const { return pack_->layers[layer].amount; }
    const std::vector<double>& env_logh(std::size_t layer) const { return pack_->layers[layer].logh; }

private:
    std::vector<double> deltas_with_sens(const std::vector<double>& sens, const std::vector<double>& R,
                                         const std::vector<double>& S, double cut,
                                         const std::vector<double>* extra) const;
    const Ecn2Pack* pack_;
    const Cube* cube_;
    std::vector<double> sens_;
    double lo_l_[3]{}, hi_l_[3]{};
};

// The ECN-2 route object (route_ecn2.Ecn2Route): DCTL controls and tables,
// ADX16 cube, chain emulation, measure and residual evaluation.
class Ecn2Route : public CalibRoute {
public:
    static constexpr double kBracketSpreadMax = 0.02;

    // Throws RouteAbort with the Python SystemExit text for every fail() the
    // constructor reaches, and std::runtime_error for pack/cube read errors.
    static std::unique_ptr<Ecn2Route> load(const std::string& stock, const std::string& camera,
                                           double master, bool locus, bool crosstalk,
                                           const std::string& pack_dir,
                                           const std::string& project_root);

    const Ecn2Pack& pack() const { return pack_; }
    const Cube& cube() const { return cube_; }
    const std::string& stock() const { return stock_; }
    const std::string& camera() const { return camera_; }
    const std::string& display_name() const { return pack_.display_name; }
    bool locus() const { return locus_; }
    bool crosstalk() const { return crosstalk_; }
    double master() const { return master_; }
    const std::array<double, 3>& grey() const { return grey_; }
    const std::vector<double>& curve_g() const { return curve_.g; }
    const std::vector<double>& curve_r() const { return curve_.R; }
    const std::vector<double>& curve_b() const { return curve_.B; }
    bool has_curve() const { return has_curve_; }
    const Ecn2CrosstalkTable& xp() const { return xp_; }
    const std::string& project_root() const { return project_root_; }
    const std::string& pl_dctl_path() const { return pl_dctl_; }
    const std::vector<Ecn2Segment>& dctl_segments() const { return segs_; }
    double clamp_lo() const { return clamp_lo_; }
    double clamp_hi() const { return clamp_hi_; }
    const std::string& xt_dctl_path() const { return xt_dctl_; }

    // Control tables: printer lights file order and crosstalk file order.
    const std::vector<Ecn2Control>& pl_controls() const { return pl_controls_; }
    const std::vector<Ecn2Control>& xt_controls() const { return xt_controls_; }
    const std::vector<std::string>& pl_names() const { return pl_names_; }
    const std::vector<std::string>& xt_names() const { return xt_names_; }
    const Ecn2Control& control_by_name(const std::string& name) const;
    double menu_index_value(const std::string& control, const std::string& ident) const;
    std::string menu_label_value(const std::string& control, const std::string& ident) const;
    std::string locus_label() const;
    std::string fval(const std::string& name, double value) const;
    std::string xt_fval(const std::string& name, double value) const;

    // CalibRoute.
    const std::vector<std::string>& params() const override { return params_; }
    const std::vector<double>& defaults() const override { return defaults_; }
    const std::vector<RouteStage>& stages() const override { return stages_; }
    const RouteControl& control(const std::string& name) const override;
    RouteBound bound(const std::string& name) const override;
    double round_value(const std::string& name, double v) const override;
    double bracket_limit(const std::string& name) const override { (void)name; return kBracketSpreadMax; }
    double dmax() const override { return kEcn2Dmax; }
    std::string stage_desc(const RouteStage& stage) const override { return stage.text; }
    void stage_de(const double* K, const double* tlab, std::size_t rows_total,
                  const std::size_t* rows, std::size_t row_count, const double* values,
                  RouteBasis basis, double* out, RouteWorkspace& workspace) const override;
    void target_lab(const double* T, double* out, RouteWorkspace& workspace) const override;
    void batch_residuals(const double* K, const double* tlab, std::size_t n,
                         const double* P, std::size_t m,
                         const std::vector<std::string>& names, RouteBasis basis,
                         double* out, RouteWorkspace& workspace) const;
    void batch_residuals(const double* K, const double* tlab, std::size_t n,
                         const double* P, std::size_t m,
                         const std::vector<std::size_t>& slots, RouteBasis basis,
                         double* out, RouteWorkspace& workspace) const override;

    // route_ecn2.Ecn2Route chain helpers. chain_cv_rows takes neutral CV rows
    // with trims rows (3 values or n*3 when per_row_trims) and an optional
    // crosstalk (C, basis) applied before Printer Lights.
    void unenc_rows(const double* cv, std::size_t n, double* out) const;
    void lab_rows(const double* cv, std::size_t n, double* out) const;
    void chain_cv_rows(const double* cv, std::size_t n, const double* trims, bool per_row_trims,
                       const double* xt_C, bool xt_layer, double* out,
                       RouteWorkspace& workspace) const;
    void master_cv(const double* T, std::size_t n, double* out, RouteWorkspace& workspace) const;
    void chain_for_values(const double* K, std::size_t n, const double* values, RouteBasis basis,
                          bool clip, double* out, RouteWorkspace& workspace) const;
    void xt_transform_rows(const double* cv, std::size_t n, const double* C, bool layer,
                           double* out) const;

    struct MeasureResult {
        std::vector<double> kin, K;
        std::vector<char> clipped;
    };
    MeasureResult measure(const double* D) const;
    void orientation_check(const double* K) const;
    double n5_anchor(const double* K) const;
    void stage_extras(const double* Kfill, const double* values, RouteBasis basis,
                      const std::vector<char>& usable, const double* ref,
                      double& rms_density) const;

    // route_ecn2.xt_values (control name -> value for the DCTL harness).
    std::map<std::string, double> xt_values(const double* values, RouteBasis basis) const;

    // Compiled DCTL check (route_ecn2.compiled_check): max |dD| in D, or
    // nullopt when cc is not on PATH.
    std::optional<double> compiled_check(const double* K, std::size_t n, const double* values,
                                         RouteBasis basis, const std::string& project_root) const;
    std::string cc_pass_text(double dk, std::size_t n) const;
    std::string cc_fail_text(double dk) const;

    // route_ecn2.render: float32 linear pixels -> 8-bit sRGB-encoded Display P3.
    void render(const float* px, std::size_t n, const double* trims, const double* xt_C,
                bool xt_layer, unsigned char* out) const;
    void aces_to_xyz_d65(const double* cv, std::size_t n, double* xyz, RouteWorkspace& ws) const;
    void adx16_to_aces(const double* cv, std::size_t n, double* ap0) const;

    static constexpr double kCompiledTol = 1e-5;

private:
    Ecn2Route() = default;
    static std::string fval_from_control(const Ecn2Control& c, double value);
    double unenc_channel(double cv, int c) const;
    void init_curve_and_tables(bool crosstalk);
    void transform_row(const double* cv, const double* trims, double* out) const;
    void apply_xt_row(const double* cv, const double* C, bool layer, double* out) const;
    void make_M(const double* C, bool layer, double* M) const;
    void lab_rows_into(const double* cv, std::size_t n, RouteWorkspace& ws) const;
    const double* param_ptr(const double* values, std::size_t slot) const { return values + slot; }
    std::size_t slot_of(const std::string& name) const;

    Ecn2Pack pack_;
    std::string stock_, camera_, project_root_, cube_path_, pl_dctl_, xt_dctl_;
    bool locus_ = true, crosstalk_ = false, has_curve_ = false;
    double master_ = 0.0;
    std::array<double, 3> grey_{0.0, 0.0, 0.0};
    Ecn2Curve curve_;
    std::vector<Ecn2Segment> segs_;
    double clamp_lo_ = 0.0, clamp_hi_ = 0.0;
    Ecn2CrosstalkTable xp_;
    std::vector<Ecn2Control> pl_controls_, xt_controls_, all_controls_;
    std::vector<RouteControl> control_proxies_;
    std::vector<std::string> pl_names_, xt_names_;
    std::vector<std::string> params_;
    std::vector<double> defaults_;
    std::vector<RouteStage> stages_;
    Cube cube_;
    double sn_inv_[3][3]{};
};

}  // namespace scancore
