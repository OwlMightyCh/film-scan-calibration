#pragma once

#include <cstddef>
#include <functional>
#include <optional>
#include <string>
#include <vector>

#include "scancore/residuals.hpp"

namespace scancore {

// scipy.optimize.least_squares (SciPy 1.18.1) with method='trf', a callable
// jac and finite bounds. The other arguments take the defaults
// colorchecker_calibration.py:258 passes:
// ftol = xtol = gtol = 1e-8, loss 'linear', tr_solver 'exact',
// max_nfev = 100 * n. The dense trust-region subproblem uses LAPACK dgesdd on
// the augmented Jacobian and Accelerate BLAS for numpy's dot order.
struct LeastSquaresOptions {
    double ftol = 1e-8;
    double xtol = 1e-8;
    double gtol = 1e-8;
    // 0 selects SciPy's None default: 100 * n.
    std::size_t max_nfev = 0;
    // Scalar x_scale (SciPy check_x_scale: positive and finite). 1 leaves
    // the arithmetic as SciPy's x_scale = 1.
    double x_scale = 1.0;
    // numpy's matvec of J.T and f depends on the memory layout of the NumPy
    // array that holds the Jacobian: an F-ordered Jacobian (as returned by
    // colorchecker_calibration.py:220 batch_jac) sums in another BLAS order
    // than a C-ordered one. The callback always writes the logical m x n
    // matrix row-major; set this when the jac callback returns a
    // Fortran-ordered array.
    bool jacobian_f_order = false;
};

struct LeastSquaresResult {
    std::vector<double> x;             // n
    double cost = 0.0;                 // 0.5 * dot(fun, fun)
    std::vector<double> fun;           // m
    std::vector<double> jac;           // m x n row-major
    std::vector<double> grad;          // n
    double optimality = 0.0;           // infinity norm of the scaled gradient
    std::vector<int> active_mask;      // n, -1 lower, 0 free, 1 upper
    std::size_t nfev = 0;
    std::size_t njev = 0;
    int status = 0;
};

// out holds m residuals; out is the Jacobian, m x n row-major.
using ResidualFunction = std::function<void(const double* x, double* out)>;
using JacobianFunction = std::function<void(const double* x, double* out)>;

// Throws std::invalid_argument for invalid bounds, an x0 outside them or
// non-finite residuals at the initial point, and std::runtime_error when
// LAPACK dgesdd does not converge.
LeastSquaresResult bounded_least_squares_trf(std::size_t m, std::size_t n,
                                     const double* x0, const double* lb,
                                     const double* ub,
                                     const ResidualFunction& fun,
                                     const JacobianFunction& jac,
                                     const LeastSquaresOptions& options = {});

// scipy.optimize._numdiff.approx_derivative with method='2-point' as the
// Jacobian of least_squares: fun(x) is f0 and column j is
// (fun(x + h_j e_j) - f0) / ((x_j + h_j) - x_j), m x n row-major (like the
// F-ordered array SciPy returns, so pair with jacobian_f_order). A relative
// step h_j = rel_step * sign(x_j) * |x_j| falls back to the default
// sqrt(eps) * sign(x_j) * max(1, |x_j|) when adding it leaves x_j unchanged;
// without rel_step the default is used. Either is adjusted to the bounds by
// _adjust_scheme_to_bounds (one-sided scheme).
JacobianFunction two_point_jacobian(std::size_t m, std::size_t n,
                                    ResidualFunction fun, const double* lb,
                                    const double* ub,
                                    const std::optional<double>& rel_step = std::nullopt);

// colorchecker_calibration.py:220 batch_jac: forward differences with
// sqrt(eps) step sign by x, flipped when x + h leaves [lo, hi], all n + 1
// parameter sets in one RouteSetup::batch_residuals call. x has x.size() = q
// parameters; jac receives q * rows (rows x q row-major), r0 receives rows.
// names or slots order the parameters as RouteSetup::batch_residuals does.
void batch_jac(const CalibRoute& setup, const double* K, const double* tlab,
               std::size_t rows, const double* x,
               const std::vector<std::string>& names, RouteBasis basis,
               const double* lo, const double* hi, double* jac, double* r0,
               RouteWorkspace& workspace);
void batch_jac(const CalibRoute& setup, const double* K, const double* tlab,
               std::size_t rows, const double* x,
               const std::vector<std::size_t>& slots, RouteBasis basis,
               const double* lo, const double* hi, double* jac, double* r0,
               RouteWorkspace& workspace);

// Per-thread scratch for fit_one and batch_jac. Reusable and not thread-safe;
// one workspace per thread. Buffers only grow.
class FitWorkspace {
public:
    FitWorkspace() = default;
    // Preallocates for rows patch rows and nparams stage parameters.
    void reserve(std::size_t rows, std::size_t nparams);

private:
    friend struct FitAccess;
    RouteWorkspace route_;
    std::vector<double> k_fit_;
    std::vector<double> tlab_fit_;
    std::vector<double> batch_p_;
    std::vector<double> batch_r_;
    std::vector<double> jac_;
    std::vector<double> r0_;
    std::vector<double> xs_;
    std::vector<double> lo_;
    std::vector<double> hi_;
    std::vector<double> start_buf_;
    std::vector<std::size_t> slots_;
    std::vector<double> fun_buf_;
    std::vector<double> jac_out_;
};

// One distinct candidate of colorchecker_calibration.py:233 fit_one.
struct FitSolverResult {
    std::vector<double> start;       // clipped x0 passed to least_squares
    std::vector<double> x;           // unrounded solution
    double cost = 0.0;
    double optimality = 0.0;
    std::vector<int> active_mask;
    std::size_t nfev = 0;
    std::size_t njev = 0;
    int status = 0;
};

// fit_one over RouteSetup::params() order. values holds the rounded slider
// values (defaults for parameters outside the stage, as fit_one returns);
// unrounded holds the same with the winning stage parameters unrounded; raw
// is the winning x in stage parameter order. Stages without parameters return
// the defaults and no solver results. starts holds non-None candidate dicts
// in RouteSetup::params() order; an empty vector is Python None.
struct FitOneResult {
    std::vector<double> values;
    std::vector<double> unrounded;
    std::vector<double> raw;
    std::vector<FitSolverResult> solvers;
    std::size_t best = 0;
};

// colorchecker_calibration.py:233 fit_one on rows idx of K and tlab (both
// rows_total x 3 row-major) for one route stage. target_k is the greys
// method's target k after node 3 (rows_total x 3, unclamped) for a stage
// whose objective is "density". Throws std::out_of_range for an unknown
// parameter or patch index, and std::invalid_argument for a start whose
// length is not params().size().
FitOneResult fit_one(const CalibRoute& setup, const double* K, const double* tlab,
                     std::size_t rows_total, const std::vector<std::size_t>& idx,
                     const RouteStage& stage,
                     const std::vector<std::vector<double>>& starts,
                     FitWorkspace& workspace,
                     const double* target_k = nullptr);

// route_c41.py:265 Setup.density_fit's fun(x): ((k after node 3 without its
// clamp - target_k) * dmax) for the idx patches, 3 residuals per patch in
// patch order. x holds the stage.params values in that order; K and target_k
// are rows_total x 3 row-major.
void density_residuals(const CalibRoute& setup, const double* K, const double* target_k,
                       std::size_t rows_total, const std::vector<std::size_t>& idx,
                       const RouteStage& stage, const double* x, double* out,
                       FitWorkspace& workspace);

// route_c41.py:265 Setup.density_fit: bounded least squares of a
// density-objective stage (the greys method's G1) on the idx patches.
// Starts are the defaults only; bounds are the slider bounds; xtol = ftol =
// gtol = 1e-12 with SciPy's 2-point Jacobian. Values are rounded to the
// slider steps.
FitOneResult density_fit(const CalibRoute& setup, const double* K, const double* target_k,
                         std::size_t rows_total, const std::vector<std::size_t>& idx,
                         const RouteStage& stage, FitWorkspace& workspace,
                         const std::function<void()>& check_cancel = {});

// route_c41.py:280 Setup.shared_contrast: the Gamma of node 2 that brings
// slopes below the slider range back inside it, or nullopt. K and T are
// 24 x 3 row-major; usable is the 24-patch mask. Uses the setup's
// target_gamma() as the first Gamma and the last stage (G1).
std::optional<double> shared_contrast(const RouteSetup& setup, const double* K,
                                      const double* T, const std::vector<char>& usable);

}  // namespace scancore
