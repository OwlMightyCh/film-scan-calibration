#include "scancore/spectra.hpp"

#ifndef ACCELERATE_NEW_LAPACK
#define ACCELERATE_NEW_LAPACK
#endif
#ifndef ACCELERATE_LAPACK_ILP64
#define ACCELERATE_LAPACK_ILP64
#endif
#include <Accelerate/Accelerate.h>

#include <algorithm>
#include <charconv>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <limits>
#include <stdexcept>

namespace scancore {
namespace {

std::string fmt(const char* format, ...) {
    char buf[512];
    va_list ap;
    va_start(ap, format);
    std::vsnprintf(buf, sizeof buf, format, ap);
    va_end(ap);
    return std::string(buf);
}

const char* py_bool(bool v) { return v ? "True" : "False"; }

// Python's str(float) (shortest round-trip, fixed for 1e-4 <= |x| < 1e16).
std::string py_float_repr(double x) {
    if (std::isnan(x)) return "nan";
    if (std::isinf(x)) return x > 0.0 ? "inf" : "-inf";
    char buf[64];
    const auto r = std::to_chars(buf, buf + sizeof buf, x, std::chars_format::general);
    std::string s(buf, r.ptr);
    const std::size_t epos = s.find('e');
    if (epos != std::string::npos) {
        const int exp = std::atoi(s.c_str() + epos + 1);
        if (exp >= 0 && exp < 16) {
            const bool neg = s[0] == '-';
            std::string digits;
            for (std::size_t i = neg ? 1 : 0; i < epos; ++i) {
                if (s[i] != '.') digits.push_back(s[i]);
            }
            while (static_cast<int>(digits.size()) <= exp) digits.push_back('0');
            std::string out = neg ? "-" : "";
            out += digits.substr(0, static_cast<std::size_t>(exp) + 1);
            out += '.';
            out += digits.size() > static_cast<std::size_t>(exp) + 1
                       ? digits.substr(static_cast<std::size_t>(exp) + 1)
                       : "0";
            return out;
        }
    }
    if (s.find('.') == std::string::npos && s.find('e') == std::string::npos &&
        s.find("inf") == std::string::npos && s.find("nan") == std::string::npos) {
        s += ".0";
    }
    return s;
}

// np.interp(x, xp, fp) with the default clamped ends.
double interp_clamped(double x, const double* xp, const double* fp, std::size_t n) {
    if (std::isnan(x)) return x;
    if (x <= xp[0]) return fp[0];
    if (x >= xp[n - 1]) return fp[n - 1];
    std::size_t lo = 0, hi = n - 1;
    while (hi - lo > 1) {
        const std::size_t mid = (lo + hi) / 2;
        if (xp[mid] <= x) lo = mid;
        else hi = mid;
    }
    const double slope = (fp[hi] - fp[lo]) / (xp[hi] - xp[lo]);
    // numpy's compiled_interp evaluates slope*(x-xp) + fp with an FMA.
    return std::fma(slope, x - xp[lo], fp[lo]);
}

// numpy's 10.0 ** x goes through libm pow(10.0, x). The volatile base stops
// clang from folding pow(10, x) into an exp10 libcall that differs by 1 ulp.
// (engine/common/spectral.py:127)
double pow10_libm(double x) {
    static volatile double base = 10.0;
    return std::pow(static_cast<double>(base), x);
}

// c41/sheet_model.py:94-96 statusm: clip the scanner density to the unit
// cube, tetrahedral lookup, scale back by DMAX.
void statusm_apply(const Cube& cube, const double* scan, std::size_t n, double* out, double dmax) {
    std::vector<double> pts(n * 3);
    for (std::size_t k = 0; k < n * 3; ++k) {
        double v = scan[k] / dmax;
        if (v < 0.0) v = 0.0;
        if (v > 1.0) v = 1.0;
        pts[k] = v;
    }
    tetralerp_unit(cube, pts.data(), n, out);
    for (std::size_t k = 0; k < n * 3; ++k) out[k] *= dmax;
}

}  // namespace

// Transcription of scipy/optimize/Zeros/brentq.c (BSD-3-Clause). xtol and rtol
// are the Python wrapper's defaults (2e-12, 4*DBL_EPSILON); iter is maxiter.
BrentResult brentq_scipy(const std::function<double(double)>& f, double xa, double xb, double xtol,
                         double rtol, int iter) {
    BrentResult res;
    double xpre = xa, xcur = xb;
    double xblk = 0.0, fblk = 0.0, spre = 0.0, scur = 0.0;
    double fpre = f(xpre);
    double fcur = f(xcur);
    res.funcalls = 2;
    if (fpre == 0.0) {
        res.root = xpre;
        res.converged = true;
        return res;
    }
    if (fcur == 0.0) {
        res.root = xcur;
        res.converged = true;
        return res;
    }
    if (std::signbit(fpre) == std::signbit(fcur)) {
        throw std::invalid_argument("f(a) and f(b) must have different signs");
    }
    for (int i = 0; i < iter; ++i) {
        ++res.iterations;
        if (fpre != 0.0 && fcur != 0.0 && std::signbit(fpre) != std::signbit(fcur)) {
            xblk = xpre;
            fblk = fpre;
            spre = scur = xcur - xpre;
        }
        if (std::fabs(fblk) < std::fabs(fcur)) {
            xpre = xcur;
            xcur = xblk;
            xblk = xpre;
            fpre = fcur;
            fcur = fblk;
            fblk = fpre;
        }
        // SciPy's compiled _brentq contracts three expressions; explicit fma
        // reproduces their single rounding under -ffp-contract=off.
        const double delta = std::fma(rtol, std::fabs(xcur), xtol) / 2.0;
        const double sbis = (xblk - xcur) / 2.0;
        if (fcur == 0.0 || std::fabs(sbis) < delta) {
            res.root = xcur;
            res.converged = true;
            return res;
        }
        if (std::fabs(spre) > delta && std::fabs(fcur) < std::fabs(fpre)) {
            double stry;
            if (xpre == xblk) {
                stry = -fcur * (xcur - xpre) / (fcur - fpre);
            } else {
                const double dpre = (fpre - fcur) / (xpre - xcur);
                const double dblk = (fblk - fcur) / (xblk - xcur);
                const double numer = std::fma(fblk, dblk, dpre * (-fpre));
                stry = -fcur * numer / ((fblk - fpre) * (dblk * dpre));
            }
            const double bound = std::fma(std::fabs(sbis), 3.0, -delta);
            const double shorter = std::fabs(spre) < bound ? std::fabs(spre) : bound;
            if (2.0 * std::fabs(stry) < shorter) {
                spre = scur;
                scur = stry;
            } else {
                spre = sbis;
                scur = sbis;
            }
        } else {
            spre = sbis;
            scur = sbis;
        }
        xpre = xcur;
        fpre = fcur;
        if (std::fabs(scur) > delta) xcur += scur;
        else xcur += (sbis > 0.0 ? delta : -delta);
        fcur = f(xcur);
        ++res.funcalls;
    }
    res.root = xcur;
    return res;
}

ChartModel::ChartModel(ModelPack pack, const std::string& engine_root) : pack_(std::move(pack)) {
    cube_ = read_cube(engine_root + "/" + pack_.cube_path);
    const auto it = pack_.sens_modes.find("prior");
    if (it == pack_.sens_modes.end()) throw std::runtime_error("pack has no prior sensitivity");
    sens_ = it->second;
    const std::size_t sn = pack_.sheet_lh.size();
    amount_cols_.resize(3 * sn);
    for (std::size_t k = 0; k < sn; ++k) {
        for (int c = 0; c < 3; ++c) amount_cols_[static_cast<std::size_t>(c) * sn + k] = pack_.sheet_amounts[k * 3 + c];
    }
}

void ChartModel::set_sens(std::vector<double> sens) {
    if (sens.size() != 3 * pack_.wl.size()) throw std::runtime_error("sensitivity array has the wrong shape");
    sens_ = std::move(sens);
}

void ChartModel::scan(const double* logE3, std::size_t n, double* out) const {
    const std::size_t sn = pack_.sheet_lh.size();
    const std::size_t gn = pack_.grid.size();
    const double* lh = pack_.sheet_lh.data();
    const double* dye = pack_.sheet_dye.data();
    const double* phi = pack_.sheet_phi.data();
    // np.interp per layer (c41/sheet_model.py:81). Each layer's amount series
    // is a contiguous column of the amount table.
    std::vector<double> amt(n * 3);
    for (std::size_t i = 0; i < n; ++i) {
        for (int d = 0; d < 3; ++d) {
            amt[i * 3 + d] =
                interp_clamped(logE3[i * 3 + d], lh, &amount_cols_[static_cast<std::size_t>(d) * sn], sn);
        }
    }
    // engine/common/spectral.py:127-128 density(): -(a @ dye) through cblas
    // dgemm, 10.0 ** x through libm pow, transmission @ phi.T through cblas
    // dgemm, then -np.log10(np.clip(..., 1e-12, None)). Same Accelerate call
    // shapes as numpy's matmul.
    const int ni = static_cast<int>(n);
    const int gni = static_cast<int>(gn);
    std::vector<double> e(n * gn);
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, ni, gni, 3, 1.0, amt.data(), 3, dye, gni, 0.0,
                e.data(), gni);
    std::vector<double> tr(n * gn);
    for (std::size_t k = 0; k < n * gn; ++k) tr[k] = pow10_libm(-e[k]);
    std::vector<double> d(n * 3);
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasTrans, ni, 3, gni, 1.0, tr.data(), gni, phi, gni, 0.0,
                d.data(), 3);
    for (std::size_t k = 0; k < n * 3; ++k) {
        double v = d[k];
        // engine/common/spectral.py:128 np.clip(v, 1e-12, None).
        if (v < 1e-12) v = 1e-12;
        out[k] = -std::log10(v);
    }
}

void ChartModel::M(const double* logE3, std::size_t n, double* out) const {
    std::vector<double> d(n * 3);
    scan(logE3, n, d.data());
    statusm_apply(cube_, d.data(), n, out, pack_.dmax);
}

void ChartModel::inside(const double* logE, std::size_t n, char* out) const {
    for (std::size_t i = 0; i < n; ++i) {
        bool ok = true;
        for (int c = 0; c < 3; ++c) {
            const double v = logE[i * 3 + c];
            if (!(v >= pack_.lo && v <= pack_.hi)) ok = false;
        }
        out[i] = ok ? 1 : 0;
    }
}

void ChartModel::amounts(const double* logE, std::size_t n, double* out) const {
    const std::size_t sn = pack_.sheet_lh.size();
    const double* lh = pack_.sheet_lh.data();
    for (std::size_t i = 0; i < n; ++i) {
        for (int c = 0; c < 3; ++c) {
            out[i * 3 + c] = interp_clamped(logE[i * 3 + c], lh,
                                            &amount_cols_[static_cast<std::size_t>(c) * sn], sn);
        }
    }
}

ChartModel::Masks ChartModel::masks(const double* logE, std::size_t n) const {
    Masks mk;
    mk.inside.resize(n);
    mk.cube.resize(n);
    mk.scan.resize(n * 3);
    mk.nonneg.resize(n);
    inside(logE, n, mk.inside.data());
    scan(logE, n, mk.scan.data());
    for (std::size_t i = 0; i < n; ++i) {
        bool cub = true;
        for (int c = 0; c < 3; ++c) {
            const double v = mk.scan[i * 3 + c];
            if (!(v >= 0.0 && v <= pack_.dmax)) cub = false;
        }
        mk.cube[i] = cub ? 1 : 0;
    }
    std::vector<double> am(n * 3);
    amounts(logE, n, am.data());
    for (std::size_t i = 0; i < n; ++i) {
        bool pos = true;
        for (int c = 0; c < 3; ++c) {
            if (!(am[i * 3 + c] >= 0.0)) pos = false;
        }
        mk.nonneg[i] = pos ? 1 : 0;
    }
    return mk;
}

std::vector<double> ChartModel::deltas_with_sens(const std::vector<double>& sens, const std::vector<double>& R,
                                                 const std::vector<double>& S, double cut,
                                                 const std::vector<double>* extra) const {
    const std::size_t wn = pack_.wl.size();
    if (R.size() != 24 * wn || S.size() != wn) {
        throw std::runtime_error("deltas: reference or SPD has the wrong shape");
    }
    if (extra && extra->size() != 24 * 3) throw std::runtime_error("deltas: extra has the wrong shape");
    std::vector<double> w(wn);
    for (std::size_t j = 0; j < wn; ++j) w[j] = pack_.wl[j] >= cut ? S[j] : 0.0;
    // chart_model.py:249 X = R @ (sens * w).T through cblas dgemm.
    std::vector<double> sw(3 * wn);
    for (int l = 0; l < 3; ++l) {
        for (std::size_t j = 0; j < wn; ++j) {
            sw[static_cast<std::size_t>(l) * wn + j] = sens[static_cast<std::size_t>(l) * wn + j] * w[j];
        }
    }
    const int wni = static_cast<int>(wn);
    std::vector<double> X(24 * 3);
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasTrans, 24, 3, wni, 1.0, R.data(), wni, sw.data(), wni, 0.0,
                X.data(), 3);
    std::vector<double> E(24 * 3);
    for (std::size_t p = 0; p < 24; ++p) {
        for (int l = 0; l < 3; ++l) {
            double x = X[p * 3 + l];
            if (extra) x += (*extra)[p * 3 + l];
            E[p * 3 + l] = std::log10(x);
        }
    }
    std::vector<double> D(24 * 3);
    for (std::size_t p = 0; p < 24; ++p) {
        for (int l = 0; l < 3; ++l) {
            D[p * 3 + l] = E[p * 3 + l] - E[static_cast<std::size_t>(pack_.n5) * 3 + l];
        }
    }
    return D;
}

std::vector<double> ChartModel::deltas(const std::vector<double>& R, const std::vector<double>& S, double cut,
                                       const std::vector<double>* extra) const {
    return deltas_with_sens(sens_, R, S, cut, extra);
}

ChartModel::TargetResult ChartModel::target_with_sens(const std::vector<double>& sens,
                                                      const std::vector<double>& R, const std::vector<double>& S,
                                                      double cut, double n5_g_density,
                                                      const std::vector<double>* extra) const {
    TargetResult res;
    const std::vector<double> D = deltas_with_sens(sens, R, S, cut, extra);
    const std::size_t n5 = static_cast<std::size_t>(pack_.n5);
    auto f_raw = [&](double s) {
        double logE[3] = {s + D[n5 * 3 + 0], s + D[n5 * 3 + 1], s + D[n5 * 3 + 2]};
        double m[3];
        M(logE, 1, m);
        return m[1] - n5_g_density;
    };
    auto f_checked = [&](double s) {
        const double v = f_raw(s);
        if (std::isnan(v)) {
            // scipy.optimize._zeros_py._wrap_nan_raise.
            throw std::invalid_argument(
                fmt("The function value at x=%s is NaN; solver cannot continue.", py_float_repr(s).c_str()));
        }
        return v;
    };
    // route_c41.py:620-624; scipy.optimize.brentq wrapper defaults
    // (kBrentqXtol, kBrentqRtol, kBrentqMaxiter in spectra.hpp).
    const double a = pack_.lo + 0.01;
    const double b = pack_.hi - 0.01;
    const double fa = f_raw(a);
    const double fb = f_raw(b);
    if (fa * fb > 0.0) {
        res.error = fmt("measured Neutral 5 green Status M D %.3f lies outside the model's range %.3f..%.3f",
                        n5_g_density, fa + n5_g_density, fb + n5_g_density);
        return res;
    }
    BrentResult br;
    try {
        br = brentq_scipy(f_checked, a, b);
    } catch (const std::invalid_argument& e) {
        res.error = e.what();
        return res;
    }
    if (!br.converged) {
        // scipy.optimize._zeros_py.results_c / brentq: RuntimeError.
        throw std::runtime_error(fmt("Failed to converge after %d iterations.", br.iterations));
    }
    const double s = br.root;
    std::vector<double> L(24 * 3);
    for (std::size_t p = 0; p < 24; ++p) {
        for (int l = 0; l < 3; ++l) L[p * 3 + l] = s + D[p * 3 + l];
    }
    Masks mk = masks(L.data(), 24);
    if (!(mk.inside[n5] && mk.cube[n5] && mk.nonneg[n5])) {
        res.error = fmt("the model's Neutral 5 at the solved exposure %.3f log10 is not admissible "
                        "(support %s, cube domain %s, non-negative amounts %s)",
                        s, py_bool(mk.inside[n5]), py_bool(mk.cube[n5]), py_bool(mk.nonneg[n5]));
        return res;
    }
    // route_c41.py:614-632 target(): statusm(sc, path) / DMAX.
    res.T.assign(24 * 3, 0.0);
    statusm_apply(cube_, mk.scan.data(), 24, res.T.data(), pack_.dmax);
    for (std::size_t k = 0; k < 24 * 3; ++k) res.T[k] = res.T[k] / pack_.dmax;
    for (std::size_t p = 0; p < 24; ++p) {
        if (!(mk.inside[p] && mk.cube[p] && mk.nonneg[p])) {
            for (int l = 0; l < 3; ++l) res.T[p * 3 + l] = std::numeric_limits<double>::quiet_NaN();
        }
    }
    res.ok = true;
    res.s = s;
    return res;
}

ChartModel::TargetResult ChartModel::target(const std::vector<double>& R, const std::vector<double>& S,
                                            double cut, double n5_g_density,
                                            const std::vector<double>* extra) const {
    return target_with_sens(sens_, R, S, cut, n5_g_density, extra);
}

std::vector<std::string> ChartModel::reasons(const std::vector<double>& R, const std::vector<double>& S,
                                             double cut, double s, const std::vector<double>* extra) const {
    const std::vector<double> D = deltas_with_sens(sens_, R, S, cut, extra);
    std::vector<double> L(24 * 3);
    for (std::size_t p = 0; p < 24; ++p) {
        for (int l = 0; l < 3; ++l) L[p * 3 + l] = s + D[p * 3 + l];
    }
    const Masks mk = masks(L.data(), 24);
    std::vector<std::string> out(24);
    for (std::size_t p = 0; p < 24; ++p) {
        if (mk.inside[p] && mk.cube[p] && mk.nonneg[p]) out[p] = "";
        else if (!mk.inside[p]) out[p] = "OUTSIDE_SUPPORT";
        else if (!mk.cube[p]) out[p] = "OUTSIDE_CUBE";
        else out[p] = "NEGATIVE_AMOUNT";
    }
    return out;
}

std::vector<BuildTarget> build_targets(const ChartModel& model, double n5_g_density) {
    const ModelPack& pack = model.pack();
    std::vector<BuildTarget> out;
    out.reserve(pack.cases.size());
    for (const LightCase& c : pack.cases) {
        const ChartModel::TargetResult r =
            model.target(pack_reference(pack, c.reference), pack_spd(pack, c.light), c.cut, n5_g_density);
        BuildTarget b;
        b.ok = r.ok;
        b.T = r.T;
        b.s = r.s;
        b.error = r.error;
        out.push_back(std::move(b));
    }
    return out;
}

}  // namespace scancore
