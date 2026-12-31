#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <map>
#include <stdexcept>
#include <string>
#include <vector>

#include "scancore/cube.hpp"

namespace scancore {

// C-41 ColorChecker calibration route: measurement, render-to-Lab and batched
// dE2000 residuals. Reference: engine/colorchecker/route_c41.py,
// engine/colorchecker/colorchecker_calibration.py and
// engine/c41/locus_follow_dctl.py (colour-science 0.4.7 XYZ_to_Lab and
// delta_E CIE 2000). Constants and arrays come from a setup pack.

// ColorChecker Classic patches in chart order (colorchecker_calibration.py:100).
inline constexpr std::size_t kRoutePatches = 24;
// Zero-based Neutral 5 patch index (chart_model.py:59).
inline constexpr int kN5Patch = 21;

// route_c41.Setup.basis_for: "stock" selects (Sn, N); "off"/"identity" uses
// the identity basis.
enum class RouteBasis { Stock, Identity };

// One control parsed from the two DCTLs by colorchecker_calibration.py:137
// parse_controls.
struct RouteControl {
    enum class Kind { Slider, CheckBox, ComboBox };
    std::string file;   // "xt" (Density Crosstalk.dctl) or "pa" (Print Adjustment.dctl)
    std::string name;
    std::string label;
    std::string type;   // DCTLUI_SLIDER_FLOAT, DCTLUI_CHECK_BOX or DCTLUI_COMBO_BOX
    Kind kind = Kind::Slider;
    double default_value = 0.0;
    double min = 0.0;
    double max = 0.0;
    double step = 0.0;
    std::vector<std::string> ids;
    std::vector<std::string> labels;
};

// One entry of route_c41.STAGES (and GREY_STAGE's extra fields).
struct RouteStage {
    std::string name;
    std::vector<std::string> params;
    std::string fit;
    std::string basis;
    std::string text;
    // route_c41.py:55 GREY_STAGE: zero-based patches of a "greys" fit
    // (empty = the greys 19..24) and objective "density" (empty = dE2000).
    std::vector<std::size_t> patches{};
    std::string objective{};
};

// route_c41.Setup.bound (route_c41.py:185).
struct RouteBound {
    double min = 0.0;
    double max = 0.0;
    double step = 0.0;
};

// route_c41.measured_k (route_c41.py:508). Rows are patch-major (24 x 3).
struct RouteMeasure {
    std::array<double, 3 * kRoutePatches> kin{};
    std::array<double, 3 * kRoutePatches> K{};
    std::array<bool, kRoutePatches> clipped{};
};

// Python SystemExit (colorchecker_calibration.py:130 fail): what() carries the
// full text, including the leading "ABORT: ".
class RouteAbort : public std::runtime_error {
public:
    explicit RouteAbort(const std::string& message) : std::runtime_error(message) {}
};

class RouteWorkspace;
class RouteSetup;
class Ecn2Route;
class Ecn2Model;

// Route-neutral interface shared by the C-41 RouteSetup and the ECN-2
// Ecn2Route, so the bounded least-squares fit, stages, leave-one-out folds,
// scenario bracket and alternatives pass run on either route.
class CalibRoute {
public:
    virtual ~CalibRoute() = default;
    virtual const std::vector<std::string>& params() const = 0;
    virtual const std::vector<double>& defaults() const = 0;
    virtual const std::vector<RouteStage>& stages() const = 0;
    virtual const RouteControl& control(const std::string& name) const = 0;
    virtual RouteBound bound(const std::string& name) const = 0;
    virtual double round_value(const std::string& name, double v) const = 0;
    virtual double bracket_limit(const std::string& name) const = 0;
    virtual double dmax() const = 0;
    virtual std::string stage_desc(const RouteStage& stage) const = 0;
    virtual void stage_de(const double* K, const double* tlab, std::size_t rows_total,
                          const std::size_t* rows, std::size_t row_count,
                          const double* values, RouteBasis basis, double* out,
                          RouteWorkspace& workspace) const = 0;
    virtual void target_lab(const double* T, double* out, RouteWorkspace& workspace) const = 0;
    virtual void batch_residuals(const double* K, const double* tlab, std::size_t n,
                                 const double* P, std::size_t m,
                                 const std::vector<std::size_t>& slots, RouteBasis basis,
                                 double* out, RouteWorkspace& workspace) const = 0;

    // route_c41.py: the C-41 route's single density stage G1 (no method
    // choice): the fixed recommendation and the SLOPE_LIMIT flag, with
    // target Lab carrying target k after node 2.
    virtual bool density_route() const { return false; }
    // route_c41.py: target_lab's tail for the C-41 density stage:
    // master_k(T, clip=False), rows x 3 row-major, NaN rows stay NaN. Other
    // routes carry no density objective.
    virtual void target_k(const double* T, double* out, RouteWorkspace& workspace) const {
        (void)T;
        (void)out;
        (void)workspace;
        throw std::logic_error("target_k: this route has no density objective");
    }
    // route_c41.py:535 chain_k with clip=False (a density-objective stage).
    virtual void chain_k_unclipped(const double* K, std::size_t n, const double* values,
                                   RouteBasis basis, double* out,
                                   RouteWorkspace& workspace) const {
        (void)K;
        (void)n;
        (void)values;
        (void)basis;
        (void)out;
        (void)workspace;
        throw std::logic_error("chain_k_unclipped: this route has no density objective");
    }
};

// Per-caller scratch for RouteSetup residuals. Reusable and not thread-safe;
// one workspace per thread. Buffers only grow, so a reserved workspace makes
// batch_residuals and stage_de allocation-free.
class RouteWorkspace {
public:
    RouteWorkspace() = default;
    // Preallocates for batch_residuals with m parameter sets over n patches.
    void reserve(std::size_t m, std::size_t n);

private:
    friend class RouteSetup;
    std::vector<double> kout_;
    std::vector<double> kclip_;
    std::vector<double> rgb_;
    std::vector<double> lin_;
    std::vector<double> xyz_;
    std::vector<double> lab_;
    std::vector<double> ksel_;
    std::vector<double> tsel_;
    std::vector<double> din_;
    std::vector<double> n2a_tmp_;
    std::vector<std::size_t> slots_;
    // ECN-2 scratch (same reusable-buffer contract).
    std::vector<double> ec_cv_;
    std::vector<double> ec_aux_;
    std::vector<double> ec_amt_;
    std::vector<double> ec_scan_;
    std::vector<double> ec_lab_;
    std::vector<double> ec_xyz_;
    std::vector<double> ec_mat_;
    std::vector<double> ec_sel_;
    friend class Ecn2Route;
    friend class Ecn2Model;
};

// The C-41 route setup loaded from a pack. Immutable after load, so a const
// RouteSetup is safe to share across threads; each thread owns a
// RouteWorkspace.
class RouteSetup : public CalibRoute {
public:
    static constexpr int kPackVersion = 3;

    // Loads pack_dir/manifest.json and the arrays it names, and reads the
    // Status M and print cubes from engine_root + the manifest's relative cube
    // paths with scancore::read_cube. Verifies the manifest's sha256 for every
    // array file and both cube files. Throws std::runtime_error for an
    // unreadable or malformed pack, array, hash or cube, and
    // std::invalid_argument for an unsupported parameter layout.
    static RouteSetup load(const std::string& pack_dir, const std::string& engine_root);

    // Pack metadata.
    const std::string& stock() const { return stock_; }
    const std::string& sensor() const { return sensor_; }
    const std::string& paper() const { return paper_; }
    bool locus() const { return locus_; }
    double gamma() const { return gamma_; }
    // route_c41.py:198 Setup.target_gamma: node 2's Gamma of the target; it
    // differs from gamma() only where shared_contrast moved film contrast into
    // Gamma.
    double target_gamma() const { return target_gamma_; }
    double gain() const { return gain_; }
    double pivot() const { return pivot_; }
    double dmax() const override { return dmax_; }
    double bracket_limit(const std::string& name) const override;
    std::string stage_desc(const RouteStage& stage) const override;
    const std::string& stem() const { return stem_; }
    const std::string& prefix() const { return prefix_; }
    const std::string& engine_root() const { return engine_root_; }
    // Applies the runtime locus, gamma and gain options over the pack scalars.
    // target_gamma starts equal to gamma (route_c41.py:198).
    void configure_options(bool locus, double gamma, double gain);
    // Changes the measurement Gamma of node 2 (route_c41.Setup.shared_contrast
    // in analysis_main: setup.gamma = gamma); the target keeps target_gamma().
    void set_measurement_gamma(double gamma) { gamma_ = gamma; }
    void set_target_gamma(double gamma) { target_gamma_ = gamma; }
    // Replaces the pack's print cube by the same stock's cube for another
    // paper. Throws std::runtime_error when that cube does not exist.
    void use_paper(const std::string& paper, const std::string& engine_root);
    bool density_route() const override { return true; }
    // route_c41.py:66 SLOPE_WARNING from the pack's greys object.
    const std::string& slope_warning() const { return slope_warning_; }
    int n5() const { return n5_; }
    int curve_kind() const { return curve_kind_; }
    double curve_kmid() const { return curve_kmid_; }
    int curve_nknots() const { return static_cast<int>(curve_g_.size()); }
    const std::vector<double>& curve_g() const { return curve_g_; }
    const std::vector<double>& curve_r() const { return curve_R_; }
    const std::vector<double>& curve_b() const { return curve_B_; }
    const std::vector<double>& line_f() const { return line_f_; }
    const std::array<double, 3>& wp_xyz() const { return wp_xyz_; }
    const std::array<double, 9>& rgb_matrix() const { return rgb_matrix_; }
    const std::array<double, 9>& basis_sn() const { return basis_sn_; }
    const std::array<double, 9>& basis_n() const { return basis_n_; }
    const Cube& statusm_cube() const { return sm_cube_; }
    const Cube& print_cube() const { return print_cube_; }

    // The matrix object of a setup pack (colour_matrix.py): the print tables
    // with cubes on disk, the viewing targets and the margin. A pack without
    // it (or with no table) loads; a run then gives no matrix.
    struct MatrixTable {
        std::string key;         // own, sp3000 or premier
        std::string token;       // the print table: Minilab, MinilabSP3000, PortraEndura, EnduraPremier or the paper
        std::string cube_path;   // relative to the engine root
    };
    bool has_matrix() const { return has_matrix_; }
    const std::vector<MatrixTable>& matrix_tables() const { return matrix_tables_; }
    // The table with this key, or nullptr.
    const MatrixTable* matrix_table(const std::string& key) const;
    const std::vector<std::string>& matrix_targets() const { return matrix_targets_; }
    double matrix_margin() const { return matrix_margin_; }
    const std::vector<double>& matrix_target_lab() const { return matrix_target_lab_; }
    // The table's cube, read and verified on first use (not thread-safe; make
    // the call before threads share the setup). Throws std::runtime_error for
    // an unknown table key and for an unreadable cube or a failed size or
    // sha256 check.
    const Cube& matrix_cube(const std::string& key) const;
    // locus_follow_dctl.py:302 lf.lab through a colour matrix table's cube:
    // clip k to [0, 1], cube, clip RGB, sRGB decode, Display P3 XYZ and
    // CIELAB. krows is rows x 3 row-major; out is rows x 3.
    void lab_of_matrix_cube(const Cube& cube, const double* krows, std::size_t rows,
                            double* out, RouteWorkspace& workspace) const;

    // Route.PARAMS order, defaults in the same order, STAGES, both DCTLs'
    // controls in file order (xt then pa).
    const std::vector<std::string>& params() const override { return params_; }
    const std::vector<double>& defaults() const override { return defaults_; }
    const std::vector<RouteStage>& stages() const override { return stages_; }
    const std::vector<RouteControl>& controls() const { return controls_; }

    // Lookup in the merged control table ({**xt, **pa}).
    const RouteControl* find_control(const std::string& name) const;
    // Throws std::out_of_range for an unknown name.
    const RouteControl& control(const std::string& name) const override;
    // Throws std::out_of_range for an unknown name and std::invalid_argument
    // when the control is not a slider.
    RouteBound bound(const std::string& name) const override;
    RouteBound bound(std::size_t param_index) const;
    double round_value(const std::string& name, double v) const override;
    double round_value(std::size_t param_index, double v) const;

    // route_c41.py:508 measured_k: D row-major 24 x 3 densities. kin is the
    // clipped D/DMAX, K goes through the Status M cube, clipped marks rows
    // with a raw value <= 0 or >= 1. NaN rows stay NaN.
    RouteMeasure measure(const double* D) const;

    // route_c41.py:520 orientation_check: Status M green of patches 19..24
    // (K rows 18..23) must strictly decrease and be finite. Throws RouteAbort
    // with the Python SystemExit text on failure.
    void orientation_check(const double* K) const;

    // route_c41.py:248 n5_anchor: K[N5, 1] * DMAX.
    double n5_anchor(const double* K) const;

    // route_c41.py:642 target_lab: T row-major 24 x 3 normalized Status M
    // densities through the master (Gamma, Gain, Locus) and the print cube to
    // CIELAB. Rows with a non-finite value stay NaN.
    void target_lab(const double* T, double* out) const;
    void target_lab(const double* T, double* out, RouteWorkspace& workspace) const override;

    // route_c41.py:217 Setup.stage_de -> chain_k (route_c41.py:487) ->
    // node2a_k (route_c41.py:480): PIVOT + (K - PIVOT) @ (Sn @ C @ N).T with
    // numpy matmul order, then lf.transform and lab_of. K and tlab are
    // rows_total x 3 row-major; values holds params().size() control values in
    // params() order (gainR..gainB are the trims); rows selects row indices
    // (nullptr selects all rows_total, row_count is then ignored); out holds
    // row_count residuals, or rows_total when rows is nullptr. Per-patch
    // dE2000.
    void stage_de(const double* K, const double* tlab, std::size_t rows_total,
                  const std::size_t* rows, std::size_t row_count,
                  const double* values, RouteBasis basis,
                  double* out, RouteWorkspace& workspace) const override;

    // colorchecker_calibration.py:215 batch residuals. P is m x
    // names.size() row-major (may be nullptr
    // when names is empty); parameters not named stay at defaults(); K and
    // tlab are n x 3 row-major; out is m x n row-major dE2000. A name absent
    // from params() throws std::out_of_range. m == 0 or n == 0 writes nothing.
    void batch_residuals(const double* K, const double* tlab, std::size_t n,
                         const double* P, std::size_t m,
                         const std::vector<std::string>& names, RouteBasis basis,
                         double* out, RouteWorkspace& workspace) const;
    // Same, with parameter names given as indices into params().
    void batch_residuals(const double* K, const double* tlab, std::size_t n,
                         const double* P, std::size_t m,
                         const std::vector<std::size_t>& slots, RouteBasis basis,
                         double* out, RouteWorkspace& workspace) const override;

    // route_c41.py:361 target_lab's tail: master_k(T, clip=False) rows x 3.
    void target_k(const double* T, double* out, RouteWorkspace& workspace) const override;
    // route_c41.py:535 chain_k with clip=False.
    void chain_k_unclipped(const double* K, std::size_t n, const double* values,
                           RouteBasis basis, double* out,
                           RouteWorkspace& workspace) const override;
    // chain_k clip=False with a chosen node 2 Gamma (route_c41.Setup.
    // shared_contrast's candidate fit); the gain is the setup's.
    void chain_k_unclipped_at(const double* K, std::size_t n, const double* values,
                              RouteBasis basis, double gamma, double* out,
                              RouteWorkspace& workspace) const;

private:
    RouteSetup() = default;

    void transform_row(const double* kin, const double* trim, double* out) const;
    void transform_row_gamma(const double* kin, const double* trim, double gamma,
                             double* out) const;
    void lab_of_rows_into(const Cube& cube, const double* krows, std::size_t rows,
                          RouteWorkspace& ws) const;
    void compute_core(const double* K, const double* tlab, std::size_t n,
                      const double* P, std::size_t m, const std::size_t* slots,
                      std::size_t q, RouteBasis basis, double* out,
                      RouteWorkspace& ws) const;

    std::string stock_, sensor_, paper_, stem_, prefix_, engine_root_, print_path_;
    bool locus_ = true;
    double gamma_ = 1.0, target_gamma_ = 1.0, gain_ = 0.0, pivot_ = 0.22, dmax_ = 3.30;
    int n5_ = kN5Patch;
    int curve_kind_ = 0;
    double curve_kmid_ = 0.0;
    std::vector<double> curve_g_, curve_R_, curve_B_, line_f_;
    std::vector<std::string> params_;
    std::vector<double> defaults_;
    std::vector<RouteStage> stages_;
    std::string slope_warning_;
    std::vector<RouteControl> controls_;
    std::array<double, 3> wp_xyz_{};
    std::array<double, 9> rgb_matrix_{};
    std::array<double, 9> basis_sn_{};
    std::array<double, 9> basis_n_{};
    Cube sm_cube_, print_cube_;
    std::vector<MatrixTable> matrix_tables_;
    std::vector<std::string> matrix_targets_;
    double matrix_margin_ = 0.0;
    std::vector<double> matrix_target_lab_;
    bool has_matrix_ = false;
    struct MatrixCubeSpec {
        std::string full;
        std::string sha256;
        std::uint64_t bytes = 0;
        bool has_bytes = false;
    };
    std::map<std::string, MatrixCubeSpec> matrix_cube_specs_;
    mutable std::map<std::string, Cube> matrix_cubes_;
    std::array<std::size_t, 3> trim_idx_{};
    std::array<std::size_t, 9> mat_idx_{};
    int pack_curve_kind_ = 0;
};

// colour.difference.delta_E_CIE2000 (colour-science 0.4.7) on two Lab rows.
double c41_delta_e_2000(const double lab1[3], const double lab2[3]);

}  // namespace scancore
