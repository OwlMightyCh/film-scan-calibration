#include "scancore/fit.hpp"

#ifndef ACCELERATE_NEW_LAPACK
#define ACCELERATE_NEW_LAPACK
#endif
#ifndef ACCELERATE_LAPACK_ILP64
#define ACCELERATE_LAPACK_ILP64
#endif

#include <Accelerate/Accelerate.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <limits>
#include <stdexcept>
#include <utility>
#include <vector>

// scipy.optimize._lsq least_squares (SciPy 1.18.1) along the path
// colorchecker_calibration.py:258 takes: method 'trf' with callable jac and
// bounds (trf_bounds), a scalar x_scale, linear loss, exact trust-region
// subproblem through LAPACK dgesdd, Accelerate BLAS and numpy's summation
// orders.

namespace scancore {
namespace {

constexpr double kEps = 2.220446049250313e-16;  // numpy finfo(float).eps
constexpr double kSqrtEps = 1.4901161193847656e-08;  // sqrt(kEps)
constexpr double kTrustRtol = 0.01;             // SciPy solve_lsq_trust_region rtol
constexpr int kTrustMaxIter = 10;               // SciPy solve_lsq_trust_region max iterations
constexpr double kThetaFloor = 0.995;           // SciPy trf theta floor

// numpy pairwise summation (loops.c pairwise_sum_DOUBLE).
double pairwise_sum(const double* a, std::size_t n) {
    if (n < 8) {
        double res = 0.0;
        for (std::size_t i = 0; i < n; ++i) res += a[i];
        return res;
    }
    if (n <= 128) {
        double r[8];
        for (int i = 0; i < 8; ++i) r[i] = a[i];
        std::size_t i = 8;
        for (; i < n - (n % 8); i += 8) {
            for (int k = 0; k < 8; ++k) r[k] += a[i + static_cast<std::size_t>(k)];
        }
        double res = ((r[0] + r[1]) + (r[2] + r[3])) +
                     ((r[4] + r[5]) + (r[6] + r[7]));
        for (; i < n; ++i) res += a[i];
        return res;
    }
    std::size_t n2 = n / 2;
    n2 -= n2 % 8;
    return pairwise_sum(a, n2) + pairwise_sum(a + n2, n - n2);
}

// np.dot on two 1-D contiguous float64 arrays: Accelerate cblas_ddot.
double np_dot(const double* a, const double* b, std::size_t n) {
    if (n == 0) return 0.0;
    return cblas_ddot(static_cast<__LAPACK_int>(n), a, 1, b, 1);
}

// np.linalg.norm on a 1-D real array: numpy's fast path is
// sqrt(x.dot(x)), an Accelerate ddot.
double np_norm(const double* x, std::size_t n, double* tmp) {
    (void)tmp;
    if (n == 0) return 0.0;
    return std::sqrt(np_dot(x, x, n));
}

// ndarray ** 0.5 goes through the ufunc sqrt path; a numpy float64 scalar
// ** 0.5 calls libm pow.
double np_sqrt(double x) { return std::sqrt(x); }
double np_scalar_pow_half(double x) {
    // Keep the exponent non-constant so clang calls libm pow rather than
    // turning it into sqrt.
    volatile double half = 0.5;
    return std::pow(x, static_cast<double>(half));
}
// numpy array ** 3 is libm pow(x, 3.0), not x*x*x.
double np_pow3(double x) { return std::pow(x, 3.0); }

double np_maximum(double a, double b) {
    if (std::isnan(a)) return a;
    if (std::isnan(b)) return b;
    return a >= b ? a : b;
}

// numpy matrix-vector product on a C-ordered matrix (cblas_dgemv row-major).
void matvec_row(const double* A, std::size_t rows, std::size_t cols, bool trans,
                const double* x, double* y) {
    const std::size_t out_len = trans ? cols : rows;
    if (rows == 0 || cols == 0) {
        for (std::size_t i = 0; i < out_len; ++i) y[i] = 0.0;
        return;
    }
    cblas_dgemv(CblasRowMajor, trans ? CblasTrans : CblasNoTrans,
                static_cast<__LAPACK_int>(rows),
                static_cast<__LAPACK_int>(cols), 1.0, A,
                static_cast<__LAPACK_int>(cols), x, 1, 0.0, y, 1);
}

// LAPACK dgesdd for an M x n row-major matrix (M >= n), full_matrices=False:
// returns U (M x n row-major), s (n) and VT (n x n row-major).
class SvdWorkspace {
public:
    SvdWorkspace() = default;
    void init(std::size_t M, std::size_t n) {
        M_ = M;
        n_ = n;
        af_.assign(M * n, 0.0);
        s_.assign(n, 0.0);
        uf_.assign(M * n, 0.0);
        vtf_.assign(n * n, 0.0);
        __LAPACK_int mm = static_cast<__LAPACK_int>(M);
        __LAPACK_int nn = static_cast<__LAPACK_int>(n);
        __LAPACK_int lda = static_cast<__LAPACK_int>(std::max<std::size_t>(1, M));
        __LAPACK_int info = 0;
        __LAPACK_int lwork = -1;
        double workq = 0.0;
        char jobz = 'S';
        dgesdd_(&jobz, &mm, &nn, af_.data(), &lda, s_.data(), uf_.data(), &mm,
                vtf_.data(), &nn, &workq, &lwork, nullptr, &info);
        if (info != 0) throw std::runtime_error("SVD did not converge");
        lwork = static_cast<__LAPACK_int>(workq);
        work_.assign(static_cast<std::size_t>(std::max<__LAPACK_int>(1, lwork)), 0.0);
        iwork_.assign(static_cast<std::size_t>(std::max<std::size_t>(1, 8 * n)), 0);
    }
    void compute(const double* Arow, double* Urow, double* VTrow, double* s) {
        const std::size_t M = M_, n = n_;
        for (std::size_t i = 0; i < M; ++i) {
            for (std::size_t j = 0; j < n; ++j) {
                af_[j * M + i] = Arow[i * n + j];
            }
        }
        char jobz = 'S';
        __LAPACK_int mm = static_cast<__LAPACK_int>(M);
        __LAPACK_int nn = static_cast<__LAPACK_int>(n);
        __LAPACK_int lda = static_cast<__LAPACK_int>(std::max<std::size_t>(1, M));
        __LAPACK_int lwork = static_cast<__LAPACK_int>(work_.size());
        __LAPACK_int info = 0;
        dgesdd_(&jobz, &mm, &nn, af_.data(), &lda, s_.data(), uf_.data(), &mm,
                vtf_.data(), &nn, work_.data(), &lwork, iwork_.data(), &info);
        if (info != 0) throw std::runtime_error("SVD did not converge");
        for (std::size_t i = 0; i < M; ++i) {
            for (std::size_t j = 0; j < n; ++j) {
                Urow[i * n + j] = uf_[j * M + i];
            }
        }
        for (std::size_t i = 0; i < n; ++i) {
            for (std::size_t j = 0; j < n; ++j) {
                VTrow[i * n + j] = vtf_[i + j * n];
            }
        }
        for (std::size_t i = 0; i < n; ++i) s[i] = s_[i];
    }

private:
    std::size_t M_ = 0, n_ = 0;
    std::vector<double> af_, s_, uf_, vtf_, work_;
    std::vector<__LAPACK_int> iwork_;
};

double inf_norm(const double* a, std::size_t n) {
    double m = 0.0;
    if (n == 0) return m;
    m = std::fabs(a[0]);
    for (std::size_t i = 1; i < n; ++i) {
        const double v = std::fabs(a[i]);
        if (std::isnan(v)) return v;
        if (std::isnan(m)) return m;
        if (v > m) m = v;
    }
    return m;
}

bool in_bounds(const std::vector<double>& x, const std::vector<double>& lb,
               const std::vector<double>& ub) {
    for (std::size_t i = 0; i < x.size(); ++i) {
        if (!(x[i] >= lb[i] && x[i] <= ub[i])) return false;
    }
    return true;
}

void find_active_constraints(const std::vector<double>& x,
                             const std::vector<double>& lb,
                             const std::vector<double>& ub, double rtol,
                             std::vector<int>& active) {
    const std::size_t n = x.size();
    active.assign(n, 0);
    if (rtol == 0.0) {
        for (std::size_t i = 0; i < n; ++i) {
            if (x[i] <= lb[i]) active[i] = -1;
            if (x[i] >= ub[i]) active[i] = 1;
        }
        return;
    }
    for (std::size_t i = 0; i < n; ++i) {
        const double lower_dist = x[i] - lb[i];
        const double upper_dist = ub[i] - x[i];
        const double lower_threshold = rtol * std::max(1.0, std::fabs(lb[i]));
        const double upper_threshold = rtol * std::max(1.0, std::fabs(ub[i]));
        const bool lower_active =
            std::isfinite(lb[i]) &&
            (lower_dist <= std::min(upper_dist, lower_threshold));
        if (lower_active) active[i] = -1;
        const bool upper_active =
            std::isfinite(ub[i]) &&
            (upper_dist <= std::min(lower_dist, upper_threshold));
        if (upper_active) active[i] = 1;
    }
}

void make_strictly_feasible(const std::vector<double>& x,
                            const std::vector<double>& lb,
                            const std::vector<double>& ub, double rstep,
                            std::vector<double>& out) {
    const std::size_t n = x.size();
    std::vector<int> active;
    find_active_constraints(x, lb, ub, rstep, active);
    out = x;
    for (std::size_t i = 0; i < n; ++i) {
        if (active[i] == -1) {
            if (rstep == 0.0) {
                out[i] = std::nextafter(lb[i], ub[i]);
            } else {
                out[i] = lb[i] + rstep * std::max(1.0, std::fabs(lb[i]));
            }
        } else if (active[i] == 1) {
            if (rstep == 0.0) {
                out[i] = std::nextafter(ub[i], lb[i]);
            } else {
                out[i] = ub[i] - rstep * std::max(1.0, std::fabs(ub[i]));
            }
        }
    }
    for (std::size_t i = 0; i < n; ++i) {
        if (out[i] < lb[i] || out[i] > ub[i]) out[i] = 0.5 * (lb[i] + ub[i]);
    }
}

void cl_scaling_vector(const std::vector<double>& x,
                       const std::vector<double>& g,
                       const std::vector<double>& lb,
                       const std::vector<double>& ub, std::vector<double>& v,
                       std::vector<double>& dv) {
    const std::size_t n = x.size();
    v.assign(n, 1.0);
    dv.assign(n, 0.0);
    for (std::size_t i = 0; i < n; ++i) {
        if (g[i] < 0.0 && std::isfinite(ub[i])) {
            v[i] = ub[i] - x[i];
            dv[i] = -1.0;
        }
    }
    for (std::size_t i = 0; i < n; ++i) {
        if (g[i] > 0.0 && std::isfinite(lb[i])) {
            v[i] = x[i] - lb[i];
            dv[i] = 1.0;
        }
    }
}

void step_size_to_bound(const std::vector<double>& x,
                        const std::vector<double>& s,
                        const std::vector<double>& lb,
                        const std::vector<double>& ub, double& min_step,
                        std::vector<int>& hits) {
    const std::size_t n = x.size();
    std::vector<double> steps(n, std::numeric_limits<double>::infinity());
    for (std::size_t i = 0; i < n; ++i) {
        if (s[i] != 0.0) {
            const double a = (lb[i] - x[i]) / s[i];
            const double b = (ub[i] - x[i]) / s[i];
            steps[i] = np_maximum(a, b);
        }
    }
    min_step = steps.empty() ? std::numeric_limits<double>::infinity()
                             : steps[0];
    for (std::size_t i = 1; i < n; ++i) {
        if (std::isnan(steps[i])) {
            min_step = steps[i];
            break;
        }
        if (steps[i] < min_step) min_step = steps[i];
    }
    hits.assign(n, 0);
    for (std::size_t i = 0; i < n; ++i) {
        if (steps[i] == min_step) {
            const int sign = s[i] > 0.0 ? 1 : (s[i] < 0.0 ? -1 : 0);
            hits[i] = sign;
        }
    }
}

std::pair<double, double> intersect_trust_region(const std::vector<double>& x,
                                                 const std::vector<double>& s,
                                                 double delta) {
    const std::size_t n = x.size();
    const double a = np_dot(s.data(), s.data(), n);
    if (a == 0.0) throw std::runtime_error("`s` is zero.");
    const double b = np_dot(x.data(), s.data(), n);
    const double c = np_dot(x.data(), x.data(), n) - delta * delta;
    if (c > 0.0) throw std::runtime_error("`x` is not within the trust region.");
    const double d = std::sqrt(b * b - a * c);
    const double q = -(b + std::copysign(d, b));
    const double t1 = q / a;
    const double t2 = c / q;
    if (t1 < t2) return {t1, t2};
    return {t2, t1};
}

std::pair<double, double> minimize_quadratic_1d(double a, double b, double lb,
                                                double ub, double c = 0.0) {
    double t[3] = {lb, ub, 0.0};
    int count = 2;
    if (a != 0.0) {
        const double extremum = -0.5 * b / a;
        if (lb < extremum && extremum < ub) t[count++] = extremum;
    }
    double best_t = t[0];
    double best_y = t[0] * (a * t[0] + b) + c;
    for (int k = 1; k < count; ++k) {
        const double y = t[k] * (a * t[k] + b) + c;
        if (y < best_y) {
            best_y = y;
            best_t = t[k];
        }
    }
    return {best_t, best_y};
}

struct StepChoice {
    std::vector<double> step;
    std::vector<double> step_h;
    double predicted_reduction = 0.0;
};

class Solver {
public:
    Solver(std::size_t m, std::size_t n, const LeastSquaresOptions& options,
           ResidualFunction fun, JacobianFunction jac)
        : m_(m), n_(n), M_(m + n), options_(options), fun_(std::move(fun)),
          jac_(std::move(jac)) {
        norm_tmp_.assign(std::max(m_, n_), 0.0);
        jac_order_tmp_.assign(std::max<std::size_t>(1, m_ * n_), 0.0);
        uf_.assign(n_, 0.0);
        s_.assign(n_, 0.0);
        u_.assign(M_ * n_, 0.0);
        vt_.assign(n_ * n_, 0.0);
        faug_.assign(M_, 0.0);
        jaug_.assign(M_ * n_, 0.0);
        j_.assign(m_ * n_, 0.0);
        svd_.init(M_, n_);
    }

    LeastSquaresResult run(const double* x0in, const double* lbin,
                           const double* ubin) {
        if (n_ == 0) throw std::invalid_argument("x0 must not be empty");
        std::vector<double> lb(lbin, lbin + n_);
        std::vector<double> ub(ubin, ubin + n_);
        for (std::size_t i = 0; i < n_; ++i) {
            if (lb[i] >= ub[i]) {
                throw std::invalid_argument(
                    "Each lower bound must be strictly less than each upper "
                    "bound.");
            }
        }
        std::vector<double> x0(x0in, x0in + n_);
        if (!in_bounds(x0, lb, ub)) {
            throw std::invalid_argument(
                "Initial guess is outside of provided bounds");
        }
        std::vector<double> x_start;
        make_strictly_feasible(x0, lb, ub, 1e-10, x_start);

        std::vector<double> x = x_start;
        std::vector<double> f(m_);
        fun_(x.data(), f.data());
        for (std::size_t i = 0; i < m_; ++i) {
            if (!std::isfinite(f[i])) {
                throw std::invalid_argument(
                    "Residuals are not finite in the initial point.");
            }
        }
        std::vector<double> f_true = f;
        std::size_t nfev = 1;
        jac_(x.data(), j_.data());
        std::size_t njev = 1;

        double cost = 0.5 * np_dot(f.data(), f.data(), m_);
        std::vector<double> g(n_, 0.0);
        compute_grad(j_.data(), f.data(), g.data());

        std::vector<double> v, dv;
        cl_scaling_vector(x, g, lb, ub, v, dv);
        // SciPy trf: scale, scale_inv = x_scale, 1 / x_scale; v is multiplied
        // by scale_inv on its active entries before Delta. SciPy replaces x0
        // by make_strictly_feasible(x0) before trf_bounds, so the initial
        // Delta uses that adjusted x_start.
        const double scale = options_.x_scale;
        if (!(scale > 0.0) || !std::isfinite(scale)) {
            throw std::invalid_argument(
                "`x_scale` must be 'jac' or array_like with positive finite values.");
        }
        const double scale_inv = 1.0 / scale;
        if (scale != 1.0) {
            for (std::size_t i = 0; i < n_; ++i) {
                if (dv[i] != 0.0) v[i] *= scale_inv;
            }
        }
        std::vector<double> delta_vec(n_);
        for (std::size_t i = 0; i < n_; ++i) {
            delta_vec[i] = (x_start[i] * scale_inv) / np_sqrt(v[i]);
        }
        double Delta = np_norm(delta_vec.data(), n_, norm_tmp_.data());
        if (Delta == 0.0) Delta = 1.0;
        double g_norm = compute_g_norm(g, v);

        const std::size_t max_nfev =
            options_.max_nfev == 0 ? 100 * n_ : options_.max_nfev;
        double alpha = 0.0;
        bool has_status = false;
        int termination_status = 0;

        std::vector<double> d(n_), diag_h(n_), g_h(n_);
        std::vector<double> p(n_), p_h(n_), x_try(n_), x_new(n_), f_new(m_);
        double step_norm = 0.0;
        double actual_reduction = 0.0;
        double cost_new = 0.0;

        while (true) {
            cl_scaling_vector(x, g, lb, ub, v, dv);
            g_norm = compute_g_norm(g, v);
            if (g_norm < options_.gtol) {
                termination_status = 1;
                has_status = true;
            }
            if (has_status || nfev == max_nfev) break;

            if (scale != 1.0) {
                for (std::size_t i = 0; i < n_; ++i) {
                    if (dv[i] != 0.0) v[i] *= scale_inv;
                }
            }
            for (std::size_t i = 0; i < n_; ++i) {
                d[i] = np_sqrt(v[i]) * scale;
                diag_h[i] = (g[i] * dv[i]) * scale;
                g_h[i] = d[i] * g[i];
            }
            for (std::size_t i = 0; i < m_; ++i) faug_[i] = f[i];
            for (std::size_t i = 0; i < n_; ++i) faug_[m_ + i] = 0.0;
            for (std::size_t i = 0; i < m_; ++i) {
                for (std::size_t j = 0; j < n_; ++j) {
                    jaug_[i * n_ + j] = j_[i * n_ + j] * d[j];
                }
            }
            for (std::size_t i = 0; i < n_; ++i) {
                for (std::size_t j = 0; j < n_; ++j) {
                    jaug_[(m_ + i) * n_ + j] = 0.0;
                }
                jaug_[(m_ + i) * n_ + i] = np_sqrt(diag_h[i]);
            }
            svd_.compute(jaug_.data(), u_.data(), vt_.data(), s_.data());
            // uf = U.T.dot(f_augmented); U is C-order (M x n), U.T is its
            // F-order view over the same buffer.
            if (n_ > 0) {
                cblas_dgemv(CblasColMajor, CblasNoTrans,
                            static_cast<__LAPACK_int>(n_),
                            static_cast<__LAPACK_int>(M_), 1.0, u_.data(),
                            static_cast<__LAPACK_int>(n_), faug_.data(), 1,
                            0.0, uf_.data(), 1);
            }
            const double theta = std::max(kThetaFloor, 1.0 - g_norm);
            actual_reduction = -1.0;
            while (actual_reduction <= 0.0 && nfev < max_nfev) {
                double new_alpha = 0.0;
                solve_lsq_trust_region(Delta, alpha, p_h, new_alpha);
                alpha = new_alpha;
                for (std::size_t i = 0; i < n_; ++i) p[i] = d[i] * p_h[i];
                StepChoice choice =
                    select_step(x, jaug_.data(), diag_h, g_h, p, p_h, d, Delta,
                                lb, ub, theta);
                for (std::size_t i = 0; i < n_; ++i) {
                    x_try[i] = x[i] + choice.step[i];
                }
                make_strictly_feasible(x_try, lb, ub, 0.0, x_new);
                fun_(x_new.data(), f_new.data());
                ++nfev;
                const double step_h_norm =
                    np_norm(choice.step_h.data(), n_, norm_tmp_.data());
                bool finite = true;
                for (std::size_t i = 0; i < m_; ++i) {
                    if (!std::isfinite(f_new[i])) {
                        finite = false;
                        break;
                    }
                }
                if (!finite) {
                    Delta = 0.25 * step_h_norm;
                    continue;
                }
                cost_new = 0.5 * np_dot(f_new.data(), f_new.data(), m_);
                actual_reduction = cost - cost_new;
                double Delta_new = Delta;
                double ratio = 0.0;
                update_tr_radius(Delta, actual_reduction,
                                 choice.predicted_reduction, step_h_norm,
                                 step_h_norm > 0.95 * Delta, Delta_new, ratio);
                step_norm =
                    np_norm(choice.step.data(), n_, norm_tmp_.data());
                const double x_norm =
                    np_norm(x.data(), n_, norm_tmp_.data());
                const int st =
                    check_termination(actual_reduction, cost, step_norm,
                                      x_norm, ratio, options_.ftol,
                                      options_.xtol);
                if (st >= 0) {
                    termination_status = st;
                    has_status = true;
                } else {
                    has_status = false;
                }
                if (has_status) break;
                alpha *= Delta / Delta_new;
                Delta = Delta_new;
            }
            if (actual_reduction > 0.0) {
                x = x_new;
                f = f_new;
                f_true = f;
                cost = cost_new;
                jac_(x.data(), j_.data());
                ++njev;
                compute_grad(j_.data(), f.data(), g.data());
            } else {
                step_norm = 0.0;
                actual_reduction = 0.0;
            }
        }
        if (!has_status) termination_status = 0;
        LeastSquaresResult result;
        result.x = x;
        result.cost = cost;
        result.fun = f_true;
        result.jac = j_;
        result.grad = g;
        result.optimality = g_norm;
        find_active_constraints(x, lb, ub, options_.xtol, result.active_mask);
        result.nfev = nfev;
        result.njev = njev;
        result.status = termination_status;
        return result;
    }

private:
    double compute_g_norm(const std::vector<double>& g,
                          const std::vector<double>& v) const {
        std::vector<double> gv(n_);
        for (std::size_t i = 0; i < n_; ++i) gv[i] = g[i] * v[i];
        return inf_norm(gv.data(), n_);
    }

    // J is the m x n Jacobian written row-major by jac_. numpy's J.T.dot(f)
    // differs bitwise between a C-ordered and an F-ordered NumPy array; see
    // LeastSquaresOptions::jacobian_f_order.
    void compute_grad(const double* J, const double* f, double* g) {
        if (n_ == 0) return;
        if (m_ == 0) {
            for (std::size_t i = 0; i < n_; ++i) g[i] = 0.0;
            return;
        }
        if (options_.jacobian_f_order) {
            for (std::size_t i = 0; i < m_; ++i) {
                for (std::size_t j = 0; j < n_; ++j) {
                    jac_order_tmp_[j * m_ + i] = J[i * n_ + j];
                }
            }
            cblas_dgemv(CblasRowMajor, CblasNoTrans,
                        static_cast<__LAPACK_int>(n_),
                        static_cast<__LAPACK_int>(m_), 1.0,
                        jac_order_tmp_.data(),
                        static_cast<__LAPACK_int>(m_), f, 1, 0.0, g, 1);
        } else {
            cblas_dgemv(CblasRowMajor, CblasTrans,
                        static_cast<__LAPACK_int>(m_),
                        static_cast<__LAPACK_int>(n_), 1.0, J,
                        static_cast<__LAPACK_int>(n_), f, 1, 0.0, g, 1);
        }
    }

    double evaluate_quadratic(const double* Jh, const double* gh,
                              const double* s, const double* diag_h) const {
        std::vector<double> js(m_);
        matvec_row(Jh, m_, n_, false, s, js.data());
        double q = np_dot(js.data(), js.data(), m_);
        std::vector<double> sd(n_);
        for (std::size_t i = 0; i < n_; ++i) sd[i] = s[i] * diag_h[i];
        q = q + np_dot(sd.data(), s, n_);
        const double l = np_dot(s, gh, n_);
        return 0.5 * q + l;
    }

    std::array<double, 3> build_quadratic_1d(const double* Jh,
                                             const double* gh, const double* s,
                                             const double* diag_h,
                                             const double* s0) const {
        std::vector<double> v(m_);
        matvec_row(Jh, m_, n_, false, s, v.data());
        double a = np_dot(v.data(), v.data(), m_);
        std::vector<double> sd(n_);
        for (std::size_t i = 0; i < n_; ++i) sd[i] = s[i] * diag_h[i];
        a = a + np_dot(sd.data(), s, n_);
        a = a * 0.5;
        double b = np_dot(gh, s, n_);
        if (s0 == nullptr) return {a, b, 0.0};
        std::vector<double> u(m_);
        matvec_row(Jh, m_, n_, false, s0, u.data());
        b = b + np_dot(u.data(), v.data(), m_);
        double c = 0.5 * np_dot(u.data(), u.data(), m_) +
                   np_dot(gh, s0, n_);
        std::vector<double> s0d(n_);
        for (std::size_t i = 0; i < n_; ++i) s0d[i] = s0[i] * diag_h[i];
        b = b + np_dot(s0d.data(), s, n_);
        c = c + 0.5 * np_dot(s0d.data(), s0, n_);
        return {a, b, c};
    }

    void update_tr_radius(double delta, double actual_reduction,
                          double predicted_reduction, double step_norm,
                          bool bound_hit, double& delta_new, double& ratio) const {
        if (predicted_reduction > 0.0) {
            ratio = actual_reduction / predicted_reduction;
        } else if (predicted_reduction == actual_reduction &&
                   predicted_reduction == 0.0) {
            ratio = 1.0;
        } else {
            ratio = 0.0;
        }
        delta_new = delta;
        if (ratio < 0.25) {
            delta_new = 0.25 * step_norm;
        } else if (ratio > 0.75 && bound_hit) {
            delta_new = delta * 2.0;
        }
    }

    static int check_termination(double d_f, double cost, double dx_norm,
                                 double x_norm, double ratio, double ftol,
                                 double xtol) {
        const bool ftol_satisfied = d_f < ftol * cost && ratio > 0.25;
        const bool xtol_satisfied = dx_norm < xtol * (xtol + x_norm);
        if (ftol_satisfied && xtol_satisfied) return 4;
        if (ftol_satisfied) return 2;
        if (xtol_satisfied) return 3;
        return -1;
    }

    void solve_lsq_trust_region(double Delta, double initial_alpha,
                                std::vector<double>& p_out, double& alpha_out) {
        std::vector<double> suf(n_);
        for (std::size_t j = 0; j < n_; ++j) suf[j] = s_[j] * uf_[j];
        bool full_rank = false;
        if (m_ >= n_) {
            const double threshold =
                kEps * static_cast<double>(m_) * s_[0];
            full_rank = s_[n_ - 1] > threshold;
        }
        auto vdot = [&](const std::vector<double>& coef,
                        std::vector<double>& out) {
            out.assign(n_, 0.0);
            if (n_ == 0) return;
            // V = VT.T is numpy's F-order view of the VT buffer; VT_ holds
            // the VT values row-major, the same buffer numpy's VT uses.
            cblas_dgemv(CblasColMajor, CblasNoTrans,
                        static_cast<__LAPACK_int>(n_),
                        static_cast<__LAPACK_int>(n_), 1.0, vt_.data(),
                        static_cast<__LAPACK_int>(n_), coef.data(), 1, 0.0,
                        out.data(), 1);
        };
        if (full_rank) {
            std::vector<double> coef(n_);
            for (std::size_t j = 0; j < n_; ++j) coef[j] = uf_[j] / s_[j];
            std::vector<double> p;
            vdot(coef, p);
            for (std::size_t j = 0; j < n_; ++j) p[j] = -p[j];
            if (np_norm(p.data(), n_, norm_tmp_.data()) <= Delta) {
                p_out = p;
                alpha_out = 0.0;
                return;
            }
        }
        double alpha_upper =
            np_norm(suf.data(), n_, norm_tmp_.data()) / Delta;
        auto phi_and_derivative = [&](double alpha, double& phi,
                                      double& phi_prime) {
            std::vector<double> denom(n_), r(n_), sq(n_);
            for (std::size_t j = 0; j < n_; ++j) {
                denom[j] = s_[j] * s_[j] + alpha;
            }
            for (std::size_t j = 0; j < n_; ++j) r[j] = suf[j] / denom[j];
            const double p_norm =
                np_norm(r.data(), n_, norm_tmp_.data());
            phi = p_norm - Delta;
            for (std::size_t j = 0; j < n_; ++j) {
                sq[j] = (suf[j] * suf[j]) / np_pow3(denom[j]);
            }
            const double sum = pairwise_sum(sq.data(), n_);
            phi_prime = -sum / p_norm;
        };
        double alpha_lower = 0.0;
        if (full_rank) {
            double phi = 0.0, phi_prime = 0.0;
            phi_and_derivative(0.0, phi, phi_prime);
            alpha_lower = -phi / phi_prime;
        }
        double alpha;
        if (!full_rank && initial_alpha == 0.0) {
            alpha = std::max(0.001 * alpha_upper,
                             np_scalar_pow_half(alpha_lower * alpha_upper));
        } else {
            alpha = initial_alpha;
        }
        for (int it = 0; it < kTrustMaxIter; ++it) {
            if (alpha < alpha_lower || alpha > alpha_upper) {
                alpha = std::max(0.001 * alpha_upper,
                                 np_scalar_pow_half(alpha_lower * alpha_upper));
            }
            double phi = 0.0, phi_prime = 0.0;
            phi_and_derivative(alpha, phi, phi_prime);
            if (phi < 0.0) alpha_upper = alpha;
            const double ratio = phi / phi_prime;
            alpha_lower = std::max(alpha_lower, alpha - ratio);
            alpha -= (phi + Delta) * ratio / Delta;
            if (std::fabs(phi) < kTrustRtol * Delta) break;
        }
        std::vector<double> coef(n_);
        for (std::size_t j = 0; j < n_; ++j) {
            coef[j] = suf[j] / (s_[j] * s_[j] + alpha);
        }
        std::vector<double> p;
        vdot(coef, p);
        for (std::size_t j = 0; j < n_; ++j) p[j] = -p[j];
        const double p_norm = np_norm(p.data(), n_, norm_tmp_.data());
        for (std::size_t j = 0; j < n_; ++j) p[j] *= Delta / p_norm;
        p_out = p;
        alpha_out = alpha;
    }

    StepChoice select_step(const std::vector<double>& x, const double* Jh,
                           const std::vector<double>& diag_h,
                           const std::vector<double>& g_h,
                           std::vector<double> p, std::vector<double> p_h,
                           const std::vector<double>& d, double Delta,
                           const std::vector<double>& lb,
                           const std::vector<double>& ub, double theta) {
        std::vector<double> x_plus_p(n_);
        for (std::size_t i = 0; i < n_; ++i) x_plus_p[i] = x[i] + p[i];
        if (in_bounds(x_plus_p, lb, ub)) {
            const double p_value =
                evaluate_quadratic(Jh, g_h.data(), p_h.data(), diag_h.data());
            return {p, p_h, -p_value};
        }
        double p_stride = 0.0;
        std::vector<int> hits;
        step_size_to_bound(x, p, lb, ub, p_stride, hits);
        std::vector<double> r_h = p_h;
        for (std::size_t i = 0; i < n_; ++i) {
            if (hits[i] != 0) r_h[i] = -r_h[i];
        }
        std::vector<double> r(n_);
        for (std::size_t i = 0; i < n_; ++i) r[i] = d[i] * r_h[i];
        for (std::size_t i = 0; i < n_; ++i) p[i] = p[i] * p_stride;
        for (std::size_t i = 0; i < n_; ++i) p_h[i] = p_h[i] * p_stride;
        std::vector<double> x_on_bound(n_);
        for (std::size_t i = 0; i < n_; ++i) x_on_bound[i] = x[i] + p[i];

        const double to_tr = intersect_trust_region(p_h, r_h, Delta).second;
        double to_bound = 0.0;
        std::vector<int> dummy_hits;
        step_size_to_bound(x_on_bound, r, lb, ub, to_bound, dummy_hits);
        double r_stride = std::min(to_bound, to_tr);
        double r_stride_l;
        double r_stride_u;
        if (r_stride > 0.0) {
            r_stride_l = (1.0 - theta) * p_stride / r_stride;
            if (r_stride == to_bound) {
                r_stride_u = theta * to_bound;
            } else {
                r_stride_u = to_tr;
            }
        } else {
            r_stride_l = 0.0;
            r_stride_u = -1.0;
        }
        double r_value;
        if (r_stride_l <= r_stride_u) {
            const auto abc = build_quadratic_1d(Jh, g_h.data(), r_h.data(),
                                                diag_h.data(), p_h.data());
            const auto min1 =
                minimize_quadratic_1d(abc[0], abc[1], r_stride_l, r_stride_u,
                                      abc[2]);
            r_stride = min1.first;
            r_value = min1.second;
            for (std::size_t i = 0; i < n_; ++i) {
                r_h[i] = r_h[i] * r_stride;
                r_h[i] += p_h[i];
            }
            for (std::size_t i = 0; i < n_; ++i) r[i] = r_h[i] * d[i];
        } else {
            r_value = std::numeric_limits<double>::infinity();
        }
        for (std::size_t i = 0; i < n_; ++i) p[i] = p[i] * theta;
        for (std::size_t i = 0; i < n_; ++i) p_h[i] = p_h[i] * theta;
        const double p_value =
            evaluate_quadratic(Jh, g_h.data(), p_h.data(), diag_h.data());

        std::vector<double> ag_h(n_), ag(n_);
        for (std::size_t i = 0; i < n_; ++i) ag_h[i] = -g_h[i];
        for (std::size_t i = 0; i < n_; ++i) ag[i] = d[i] * ag_h[i];
        const double to_tr_g =
            Delta / np_norm(ag_h.data(), n_, norm_tmp_.data());
        double to_bound_g = 0.0;
        std::vector<int> dummy_hits2;
        step_size_to_bound(x, ag, lb, ub, to_bound_g, dummy_hits2);
        double ag_stride;
        if (to_bound_g < to_tr_g) {
            ag_stride = theta * to_bound_g;
        } else {
            ag_stride = to_tr_g;
        }
        const auto ab = build_quadratic_1d(Jh, g_h.data(), ag_h.data(),
                                           diag_h.data(), nullptr);
        const auto min2 = minimize_quadratic_1d(ab[0], ab[1], 0.0, ag_stride);
        ag_stride = min2.first;
        const double ag_value = min2.second;
        for (std::size_t i = 0; i < n_; ++i) ag_h[i] = ag_h[i] * ag_stride;
        for (std::size_t i = 0; i < n_; ++i) ag[i] = ag[i] * ag_stride;
        if (p_value < r_value && p_value < ag_value) {
            return {p, p_h, -p_value};
        }
        if (r_value < p_value && r_value < ag_value) {
            return {r, r_h, -r_value};
        }
        return {ag, ag_h, -ag_value};
    }

    std::size_t m_, n_, M_;
    LeastSquaresOptions options_;
    ResidualFunction fun_;
    JacobianFunction jac_;
    std::vector<double> norm_tmp_;
    std::vector<double> jac_order_tmp_;
    std::vector<double> uf_, s_, u_, vt_, faug_, jaug_, j_;
    SvdWorkspace svd_;
};

}  // namespace

LeastSquaresResult bounded_least_squares_trf(std::size_t m, std::size_t n,
                                     const double* x0, const double* lb,
                                     const double* ub,
                                     const ResidualFunction& fun,
                                     const JacobianFunction& jac,
                                     const LeastSquaresOptions& options) {
    Solver solver(m, n, options, fun, jac);
    return solver.run(x0, lb, ub);
}

JacobianFunction two_point_jacobian(std::size_t m, std::size_t n,
                                    ResidualFunction fun, const double* lb,
                                    const double* ub,
                                    const std::optional<double>& rel_step) {
    std::vector<double> lo(lb, lb + n), hi(ub, ub + n);
    return [m, n, fun = std::move(fun), lo = std::move(lo), hi = std::move(hi),
            rel_step](const double* x, double* out) {
        if (m == 0 || n == 0) return;
        std::vector<double> f0(m), f1(m), x1(x, x + n);
        fun(x, f0.data());
        bool unbounded = true;
        for (std::size_t j = 0; j < n; ++j) {
            if (lo[j] != -std::numeric_limits<double>::infinity() ||
                hi[j] != std::numeric_limits<double>::infinity()) {
                unbounded = false;
                break;
            }
        }
        for (std::size_t j = 0; j < n; ++j) {
            const double sign = x[j] >= 0.0 ? 1.0 : -1.0;
            const double default_h = kSqrtEps * sign * std::max(1.0, std::fabs(x[j]));
            double h;
            if (!rel_step.has_value()) {
                h = default_h;
            } else {
                h = (*rel_step * sign) * std::fabs(x[j]);
                if ((x[j] + h) - x[j] == 0.0) h = default_h;
            }
            if (!unbounded) {
                // _adjust_scheme_to_bounds, scheme '1-sided', one step.
                const double lower_dist = x[j] - lo[j];
                const double upper_dist = hi[j] - x[j];
                const bool violated = x[j] + h < lo[j] || x[j] + h > hi[j];
                const bool fitting = std::fabs(h) <= std::max(lower_dist, upper_dist);
                if (violated && fitting) h = -h;
                if (!fitting) {
                    if (upper_dist >= lower_dist) h = upper_dist;
                    else h = -lower_dist;
                }
            }
            for (std::size_t i = 0; i < n; ++i) x1[i] = x[i];
            x1[j] = x[j] + h;
            fun(x1.data(), f1.data());
            const double dx = (x[j] + h) - x[j];
            for (std::size_t i = 0; i < m; ++i) {
                out[i * n + j] = (f1[i] - f0[i]) / dx;
            }
        }
    };
}

}  // namespace scancore
