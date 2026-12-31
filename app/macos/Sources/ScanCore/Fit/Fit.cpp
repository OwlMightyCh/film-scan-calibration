#include "scancore/fit.hpp"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

// colorchecker_calibration.py:220 batch_jac and :233 fit_one for the C-41
// route, on top of RouteSetup::batch_residuals.

namespace scancore {

struct FitAccess {
    static RouteWorkspace& route(FitWorkspace& w) { return w.route_; }
    static std::vector<double>& k_fit(FitWorkspace& w) { return w.k_fit_; }
    static std::vector<double>& tlab_fit(FitWorkspace& w) { return w.tlab_fit_; }
    static std::vector<double>& batch_p(FitWorkspace& w) { return w.batch_p_; }
    static std::vector<double>& batch_r(FitWorkspace& w) { return w.batch_r_; }
    static std::vector<double>& xs(FitWorkspace& w) { return w.xs_; }
    static std::vector<double>& r0(FitWorkspace& w) { return w.r0_; }
};

namespace {

constexpr double kSqrtEps = 1.4901161193847656e-08;  // sqrt(np.finfo(float).eps)

double np_maximum(double a, double b) {
    if (std::isnan(a)) return a;
    if (std::isnan(b)) return b;
    return a >= b ? a : b;
}

double np_clip(double x, double lo, double hi) {
    if (x < lo) return lo;
    if (x > hi) return hi;
    return x;
}

void batch_jac_into(const CalibRoute& setup, const double* K, const double* tlab,
                    std::size_t rows, const double* x,
                    const std::vector<std::size_t>& slots, RouteBasis basis,
                    const double* lo, const double* hi, double* jac,
                    double* r0, std::vector<double>& P, std::vector<double>& R,
                    std::vector<double>& xs, RouteWorkspace& route_ws) {
    const std::size_t q = slots.size();
    xs.resize(q);
    P.assign((q + 1) * q, 0.0);
    R.resize((q + 1) * rows);
    for (std::size_t j = 0; j < q; ++j) {
        const double sign = x[j] >= 0.0 ? 1.0 : -1.0;
        double h = (kSqrtEps * sign) *
                   np_maximum(1.0, std::fabs(x[j]));
        const double xp = x[j] + h;
        if (xp > hi[j] || xp < lo[j]) h = -h;
        xs[j] = x[j] + h;
    }
    for (std::size_t k = 0; k < q; ++k) P[k] = x[k];
    for (std::size_t r = 0; r < q; ++r) {
        double* row = P.data() + (r + 1) * q;
        for (std::size_t k = 0; k < q; ++k) row[k] = x[k];
        row[r] = xs[r];
    }
    setup.batch_residuals(K, tlab, rows, q == 0 ? nullptr : P.data(), q + 1,
                          slots, basis, R.data(), route_ws);
    for (std::size_t patch = 0; patch < rows; ++patch) {
        const double base = R[patch];
        if (r0 != nullptr) r0[patch] = base;
        for (std::size_t j = 0; j < q; ++j) {
            const double dx = xs[j] - x[j];
            jac[patch * q + j] =
                (R[(j + 1) * rows + patch] - base) / dx;
        }
    }
}

void resolve_names(const CalibRoute& setup,
                   const std::vector<std::string>& names,
                   std::vector<std::size_t>& slots) {
    const std::vector<std::string>& params = setup.params();
    slots.resize(names.size());
    for (std::size_t j = 0; j < names.size(); ++j) {
        std::size_t found = params.size();
        for (std::size_t i = 0; i < params.size(); ++i) {
            if (params[i] == names[j]) {
                found = i;
                break;
            }
        }
        if (found >= params.size()) {
            throw std::out_of_range("unknown parameter: " + names[j]);
        }
        slots[j] = found;
    }
}

// route_c41.py:265 density_fit's fun(x) on gathered rows: k after node 3
// without its clamp minus the target k, times DMAX, over 3 channels per
// patch.
void density_eval(const CalibRoute& setup, const double* krows, const double* tkrows,
                  std::size_t rows, const std::vector<std::size_t>& slots,
                  const std::vector<double>& defaults, RouteBasis basis,
                  const double* x, double* values, double* out,
                  RouteWorkspace& route_ws) {
    for (std::size_t i = 0; i < defaults.size(); ++i) values[i] = defaults[i];
    for (std::size_t j = 0; j < slots.size(); ++j) values[slots[j]] = x[j];
    setup.chain_k_unclipped(krows, rows, values, basis, out, route_ws);
    const double dmax = setup.dmax();
    for (std::size_t i = 0; i < 3 * rows; ++i) out[i] = (out[i] - tkrows[i]) * dmax;
}

void density_slots(const CalibRoute& setup, const RouteStage& stage,
                   std::vector<std::size_t>& slots) {
    const std::vector<std::string>& params = setup.params();
    slots.resize(stage.params.size());
    for (std::size_t j = 0; j < stage.params.size(); ++j) {
        std::size_t found = params.size();
        for (std::size_t i = 0; i < params.size(); ++i) {
            if (params[i] == stage.params[j]) {
                found = i;
                break;
            }
        }
        if (found >= params.size()) {
            throw std::out_of_range("unknown parameter: " + stage.params[j]);
        }
        slots[j] = found;
    }
}

}  // namespace

void FitWorkspace::reserve(std::size_t rows, std::size_t nparams) {
    route_.reserve(nparams + 1, rows);
    k_fit_.reserve(rows * 3);
    tlab_fit_.reserve(rows * 3);
    batch_p_.reserve((nparams + 1) * nparams);
    batch_r_.reserve((nparams + 1) * rows);
    jac_.reserve(rows * nparams);
    r0_.reserve(rows);
    xs_.reserve(nparams);
    lo_.reserve(nparams);
    hi_.reserve(nparams);
    start_buf_.reserve(nparams);
    slots_.reserve(nparams);
    fun_buf_.reserve(rows);
    jac_out_.reserve(rows * nparams);
}

void batch_jac(const CalibRoute& setup, const double* K, const double* tlab,
               std::size_t rows, const double* x,
               const std::vector<std::string>& names, RouteBasis basis,
               const double* lo, const double* hi, double* jac, double* r0,
               RouteWorkspace& workspace) {
    std::vector<std::size_t> slots;
    resolve_names(setup, names, slots);
    std::vector<double> P, R, xs;
    batch_jac_into(setup, K, tlab, rows, x, slots, basis, lo, hi, jac, r0, P,
                   R, xs, workspace);
}

void batch_jac(const CalibRoute& setup, const double* K, const double* tlab,
               std::size_t rows, const double* x,
               const std::vector<std::size_t>& slots, RouteBasis basis,
               const double* lo, const double* hi, double* jac, double* r0,
               RouteWorkspace& workspace) {
    for (std::size_t slot : slots) {
        if (slot >= setup.params().size()) {
            throw std::out_of_range("parameter index");
        }
    }
    std::vector<double> P, R, xs;
    batch_jac_into(setup, K, tlab, rows, x, slots, basis, lo, hi, jac, r0, P,
                   R, xs, workspace);
}

void density_residuals(const CalibRoute& setup, const double* K, const double* target_k,
                       std::size_t rows_total, const std::vector<std::size_t>& idx,
                       const RouteStage& stage, const double* x, double* out,
                       FitWorkspace& workspace) {
    if (x == nullptr || out == nullptr) {
        throw std::invalid_argument("density residual input is null");
    }
    if (target_k == nullptr) {
        throw std::invalid_argument("density stage needs target k");
    }
    const std::size_t rows = idx.size();
    if (rows == 0) return;
    if (K == nullptr) throw std::invalid_argument("density residual input is null");
    std::vector<std::size_t> slots;
    density_slots(setup, stage, slots);
    const std::vector<double>& defaults = setup.defaults();
    std::vector<double> krows(3 * rows), tkrows(3 * rows), values(defaults.size());
    for (std::size_t r = 0; r < rows; ++r) {
        if (idx[r] >= rows_total) throw std::out_of_range("patch index");
        for (int c = 0; c < 3; ++c) {
            krows[3 * r + static_cast<std::size_t>(c)] =
                K[3 * idx[r] + static_cast<std::size_t>(c)];
            tkrows[3 * r + static_cast<std::size_t>(c)] =
                target_k[3 * idx[r] + static_cast<std::size_t>(c)];
        }
    }
    const RouteBasis basis =
        stage.basis == "stock" ? RouteBasis::Stock : RouteBasis::Identity;
    density_eval(setup, krows.data(), tkrows.data(), rows, slots, defaults, basis, x,
                 values.data(), out, FitAccess::route(workspace));
}

FitOneResult density_fit(const CalibRoute& setup, const double* K, const double* target_k,
                         std::size_t rows_total, const std::vector<std::size_t>& idx,
                         const RouteStage& stage, FitWorkspace& workspace,
                         const std::function<void()>& check_cancel) {
    FitOneResult out;
    out.values = setup.defaults();
    out.unrounded = setup.defaults();
    if (stage.params.empty()) return out;
    if (target_k == nullptr) {
        throw std::invalid_argument("density stage needs target k");
    }
    if (check_cancel) check_cancel();
    const std::size_t q = stage.params.size();
    const std::size_t rows = idx.size();
    const std::size_t m = 3 * rows;
    if (rows > 0 && K == nullptr) throw std::invalid_argument("density input is null");
    std::vector<std::size_t> slots;
    density_slots(setup, stage, slots);
    std::vector<double> lo(q), hi(q), x0(q);
    for (std::size_t j = 0; j < q; ++j) {
        const RouteBound b = setup.bound(stage.params[j]);
        lo[j] = b.min;
        hi[j] = b.max;
        x0[j] = setup.defaults()[slots[j]];
    }
    std::vector<double> krows(m), tkrows(m);
    for (std::size_t r = 0; r < rows; ++r) {
        if (idx[r] >= rows_total) throw std::out_of_range("patch index");
        for (int c = 0; c < 3; ++c) {
            krows[3 * r + static_cast<std::size_t>(c)] =
                K[3 * idx[r] + static_cast<std::size_t>(c)];
            tkrows[3 * r + static_cast<std::size_t>(c)] =
                target_k[3 * idx[r] + static_cast<std::size_t>(c)];
        }
    }
    const RouteBasis basis =
        stage.basis == "stock" ? RouteBasis::Stock : RouteBasis::Identity;
    const std::vector<double>& defaults = setup.defaults();
    std::vector<double> values(defaults.size());
    RouteWorkspace& route_ws = FitAccess::route(workspace);
    ResidualFunction fun = [&](const double* x, double* outbuf) {
        if (check_cancel) check_cancel();
        density_eval(setup, krows.data(), tkrows.data(), rows, slots, defaults, basis, x,
                     values.data(), outbuf, route_ws);
    };
    // scipy.optimize._numdiff.approx_derivative with method='2-point':
    // sqrt(eps) steps about max(1, |x|), adjusted to stay inside the bounds
    // (the 1-sided scheme of _adjust_scheme_to_bounds).
    JacobianFunction jac = [&](const double* x, double* outjac) {
        if (check_cancel) check_cancel();
        if (q == 0 || m == 0) return;
        std::vector<double> f0(m), f1(m), x1(q);
        fun(x, f0.data());
        for (std::size_t j = 0; j < q; ++j) {
            const double sign = x[j] >= 0.0 ? 1.0 : -1.0;
            double h = kSqrtEps * sign * std::max(1.0, std::fabs(x[j]));
            const double lower_dist = x[j] - lo[j];
            const double upper_dist = hi[j] - x[j];
            const double xj = x[j] + h;
            const bool violated = xj < lo[j] || xj > hi[j];
            const bool fitting = std::fabs(h) <= std::max(lower_dist, upper_dist);
            if (violated && fitting) h = -h;
            if (!fitting) {
                if (upper_dist >= lower_dist) h = upper_dist;
                else h = -lower_dist;
            }
            for (std::size_t i = 0; i < q; ++i) x1[i] = x[i];
            x1[j] = x[j] + h;
            fun(x1.data(), f1.data());
            const double dx = (x[j] + h) - x[j];
            for (std::size_t i = 0; i < m; ++i) {
                outjac[i * q + j] = (f1[i] - f0[i]) / dx;
            }
        }
    };
    LeastSquaresOptions options;
    options.xtol = 1e-12;
    options.ftol = 1e-12;
    options.gtol = 1e-12;
    options.jacobian_f_order = true;
    LeastSquaresResult r =
        bounded_least_squares_trf(m, q, x0.data(), lo.data(), hi.data(), fun, jac,
                                  options);
    FitSolverResult fs;
    fs.start = x0;
    fs.x = r.x;
    fs.cost = r.cost;
    fs.optimality = r.optimality;
    fs.active_mask = r.active_mask;
    fs.nfev = r.nfev;
    fs.njev = r.njev;
    fs.status = r.status;
    out.solvers.push_back(std::move(fs));
    out.best = 0;
    out.raw = r.x;
    for (std::size_t j = 0; j < q; ++j) {
        const std::size_t slot = slots[j];
        out.values[slot] = setup.round_value(stage.params[j], r.x[j]);
        out.unrounded[slot] = r.x[j];
    }
    return out;
}

FitOneResult fit_one(const CalibRoute& setup, const double* K, const double* tlab,
                     std::size_t rows_total, const std::vector<std::size_t>& idx,
                     const RouteStage& stage,
                     const std::vector<std::vector<double>>& starts,
                     FitWorkspace& workspace,
                     const double* target_k) {
    const std::vector<std::string>& params = setup.params();
    const std::vector<double>& defaults = setup.defaults();
    FitOneResult out;
    out.values = defaults;
    out.unrounded = defaults;
    if (stage.params.empty()) return out;
    if (stage.objective == "density") {
        return density_fit(setup, K, target_k, rows_total, idx, stage, workspace);
    }

    const std::size_t q = stage.params.size();
    std::vector<std::size_t> slots(q);
    std::vector<double> lo(q), hi(q);
    for (std::size_t j = 0; j < q; ++j) {
        std::size_t found = params.size();
        for (std::size_t i = 0; i < params.size(); ++i) {
            if (params[i] == stage.params[j]) {
                found = i;
                break;
            }
        }
        if (found >= params.size()) {
            throw std::out_of_range("unknown parameter: " + stage.params[j]);
        }
        slots[j] = found;
        const RouteBound b = setup.bound(stage.params[j]);
        lo[j] = b.min;
        hi[j] = b.max;
    }
    const RouteBasis basis =
        stage.basis == "stock" ? RouteBasis::Stock : RouteBasis::Identity;

    const std::size_t rows = idx.size();
    std::vector<double>& k_fit = FitAccess::k_fit(workspace);
    std::vector<double>& tlab_fit = FitAccess::tlab_fit(workspace);
    k_fit.resize(rows * 3);
    tlab_fit.resize(rows * 3);
    for (std::size_t r = 0; r < rows; ++r) {
        if (idx[r] >= rows_total) throw std::out_of_range("patch index");
        for (int c = 0; c < 3; ++c) {
            k_fit[r * 3 + static_cast<std::size_t>(c)] =
                K[idx[r] * 3 + static_cast<std::size_t>(c)];
            tlab_fit[r * 3 + static_cast<std::size_t>(c)] =
                tlab[idx[r] * 3 + static_cast<std::size_t>(c)];
        }
    }
    RouteWorkspace& route_ws = FitAccess::route(workspace);
    RouteWorkspace& batch_ws = route_ws;

    auto project = [&](const std::vector<double>& full) {
        std::vector<double> v(q);
        for (std::size_t j = 0; j < q; ++j) v[j] = full[slots[j]];
        return v;
    };
    std::vector<std::vector<double>> candidates;
    candidates.push_back(project(defaults));
    for (const std::vector<double>& s : starts) {
        if (s.empty()) continue;  // Python None
        if (s.size() != params.size()) {
            throw std::invalid_argument(
                "start length does not match params()");
        }
        candidates.push_back(project(s));
    }

    std::vector<std::vector<double>> seen;
    std::vector<double>& r0_buf = FitAccess::r0(workspace);
    if (r0_buf.size() < rows) r0_buf.resize(rows);
    bool has_best = false;
    std::size_t best = 0;
    double best_cost = 0.0;
    for (const std::vector<double>& cand : candidates) {
        std::vector<double> x0(q);
        for (std::size_t j = 0; j < q; ++j) {
            x0[j] = np_clip(cand[j], lo[j], hi[j]);
        }
        bool duplicate = false;
        for (const std::vector<double>& s : seen) {
            bool equal = s.size() == x0.size();
            for (std::size_t j = 0; j < x0.size() && equal; ++j) {
                if (!(s[j] == x0[j])) equal = false;
            }
            if (equal) {
                duplicate = true;
                break;
            }
        }
        if (duplicate) continue;
        seen.push_back(x0);

        ResidualFunction fun = [&](const double* x, double* outbuf) {
            setup.batch_residuals(k_fit.data(), tlab_fit.data(), rows, x, 1,
                                  slots, basis, outbuf, batch_ws);
        };
        JacobianFunction jac = [&](const double* x, double* outjac) {
            batch_jac_into(setup, k_fit.data(), tlab_fit.data(), rows, x,
                           slots, basis, lo.data(), hi.data(), outjac,
                           r0_buf.data(), FitAccess::batch_p(workspace),
                           FitAccess::batch_r(workspace),
                           FitAccess::xs(workspace), batch_ws);
        };
        LeastSquaresOptions options;
        options.jacobian_f_order = true;
        LeastSquaresResult r =
            bounded_least_squares_trf(rows, q, x0.data(), lo.data(), hi.data(),
                                      fun,
                              jac, options);
        FitSolverResult fs;
        fs.start = x0;
        fs.x = r.x;
        fs.cost = r.cost;
        fs.optimality = r.optimality;
        fs.active_mask = r.active_mask;
        fs.nfev = r.nfev;
        fs.njev = r.njev;
        fs.status = r.status;
        out.solvers.push_back(std::move(fs));
        if (!has_best || r.cost < best_cost) {
            has_best = true;
            best_cost = r.cost;
            best = out.solvers.size() - 1;
        }
    }
    out.best = best;
    const std::vector<double>& best_x = out.solvers[best].x;
    out.raw = best_x;
    for (std::size_t j = 0; j < q; ++j) {
        const std::size_t slot = slots[j];
        out.values[slot] = setup.round_value(stage.params[j], best_x[j]);
        out.unrounded[slot] = best_x[j];
    }
    return out;
}

}  // namespace scancore
