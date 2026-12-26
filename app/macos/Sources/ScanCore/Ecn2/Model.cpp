#include "scancore/ecn2.hpp"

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

double pow10_libm(double x) {
    static volatile double base = 10.0;
    return std::pow(static_cast<double>(base), x);
}

double clip_d(double x, double lo, double hi) {
    if (x < lo) return lo;
    if (x > hi) return hi;
    return x;
}

const char* py_bool(bool v) { return v ? "True" : "False"; }

std::string fmt(const char* format, ...) {
    va_list ap;
    va_start(ap, format);
    char stack[512];
    va_list copy;
    va_copy(copy, ap);
    const int need = std::vsnprintf(stack, sizeof stack, format, ap);
    va_end(ap);
    std::string out;
    if (need < static_cast<int>(sizeof stack)) {
        if (need > 0) out.assign(stack, static_cast<std::size_t>(need));
    } else {
        std::vector<char> buf(static_cast<std::size_t>(need) + 1);
        std::vsnprintf(buf.data(), buf.size(), format, copy);
        out.assign(buf.data(), static_cast<std::size_t>(need));
    }
    va_end(copy);
    return out;
}

std::string py_float_repr(double x) {
    if (std::isnan(x)) return "nan";
    if (std::isinf(x)) return x < 0 ? "-inf" : "inf";
    if (x == 0.0) return std::signbit(x) ? "-0.0" : "0.0";
    char buf[64];
    const auto result = std::to_chars(buf, buf + sizeof buf, x, std::chars_format::scientific);
    const std::string sci(buf, result.ptr);
    bool negative = false;
    std::size_t pos = 0;
    if (sci[pos] == '-') {
        negative = true;
        ++pos;
    }
    const std::size_t epos = sci.find('e');
    const std::string mantissa = sci.substr(pos, epos - pos);
    const int exponent = std::atoi(sci.c_str() + epos + 1);
    std::string digits;
    for (char c : mantissa) {
        if (c != '.') digits.push_back(c);
    }
    std::string out = negative ? "-" : "";
    if (exponent < -4 || exponent >= 16) {
        out += digits.substr(0, 1);
        if (digits.size() > 1) out += "." + digits.substr(1);
        out += "e";
        out += exponent < 0 ? "-" : "+";
        const int mag = exponent < 0 ? -exponent : exponent;
        if (mag < 10) out += "0";
        out += std::to_string(mag);
    } else if (exponent >= 0) {
        std::string intpart = digits.substr(
            0, std::min<std::size_t>(digits.size(), static_cast<std::size_t>(exponent) + 1));
        while (intpart.size() < static_cast<std::size_t>(exponent) + 1) intpart.push_back('0');
        const std::string frac = digits.size() > static_cast<std::size_t>(exponent) + 1
                                     ? digits.substr(static_cast<std::size_t>(exponent) + 1)
                                     : "0";
        out += intpart + "." + frac;
    } else {
        out += "0.";
        out.append(static_cast<std::size_t>(-exponent - 1), '0');
        out += digits;
    }
    return out;
}

// np.interp on ascending knots (clamped ends) with FMA.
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
    return std::fma(slope, x - xp[lo], fp[lo]);
}

// engine/common/spectral.py interp_lin: terminal-slope linear extension.
double interp_lin(double x, const double* xp, const double* fp, std::size_t n) {
    const double y = interp_clamped(x, xp, fp, n);
    const double s0 = (fp[1] - fp[0]) / (xp[1] - xp[0]);
    const double s1 = (fp[n - 1] - fp[n - 2]) / (xp[n - 1] - xp[n - 2]);
    if (x < xp[0]) return fp[0] + s0 * (x - xp[0]);
    if (x > xp[n - 1]) return fp[n - 1] + s1 * (x - xp[n - 1]);
    return y;
}

}  // namespace

Ecn2Model::Ecn2Model(const Ecn2Pack& pack, const Cube& cube) : pack_(&pack), cube_(&cube) {
    sens_ = pack.sens_traced;
    for (int l = 0; l < 3; ++l) {
        lo_l_[l] = pack.layers[static_cast<std::size_t>(l)].logh.front();
        hi_l_[l] = pack.layers[static_cast<std::size_t>(l)].logh.back();
    }
}

void Ecn2Model::set_sens(std::vector<double> sens) {
    if (sens.size() != 3 * pack_->wn) throw std::runtime_error("sensitivity array has the wrong shape");
    sens_ = std::move(sens);
}

void Ecn2Model::amounts(const double* logH, std::size_t n, double* out) const {
    for (std::size_t i = 0; i < n; ++i) {
        for (int l = 0; l < 3; ++l) {
            const Ecn2Pack::Layer& lay = pack_->layers[static_cast<std::size_t>(l)];
            out[i * 3 + static_cast<std::size_t>(l)] =
                interp_lin(logH[i * 3 + static_cast<std::size_t>(l)], lay.logh.data(),
                           lay.amount.data(), lay.logh.size());
        }
    }
}

void Ecn2Model::scan(const double* logH, std::size_t n, double* out) const {
    // Ecn2Model.scan: L = 10 ** (logH - logH_mid), then L_to_scan_norm(L):
    // logH2 = log10(clip(L, 1e-12)) + logH_mid, amounts via interp_lin, and
    // density(PHI_n, dye, DYE) / DMAX (v3_scene_engine.L_to_scan_norm).
    const double mid = pack_->logH_mid;
    std::vector<double> amt(3 * n);
    for (std::size_t i = 0; i < n; ++i) {
        for (int l = 0; l < 3; ++l) {
            const double lh = logH[i * 3 + static_cast<std::size_t>(l)];
            double L;
            if (std::isnan(lh) || std::isnan(mid)) {
                L = std::numeric_limits<double>::quiet_NaN();
            } else {
                L = pow10_libm(lh - mid);
                if (L < 1e-12) L = 1e-12;  // np.clip(L, 1e-12, None)
            }
            const double lh2 = std::log10(L) + mid;
            const Ecn2Pack::Layer& lay = pack_->layers[static_cast<std::size_t>(l)];
            amt[i * 3 + static_cast<std::size_t>(l)] =
                interp_lin(lh2, lay.logh.data(), lay.amount.data(), lay.logh.size());
        }
    }
    const std::size_t nd = pack_->dye_grid.size();
    const int ni = static_cast<int>(n);
    const int ndi = static_cast<int>(nd);
    std::vector<double> e(n * nd);
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, ni, ndi, 3, 1.0, amt.data(), 3,
                pack_->dye.data(), ndi, 0.0, e.data(), ndi);
    std::vector<double> tr(n * nd);
    for (std::size_t k = 0; k < n * nd; ++k) tr[k] = pow10_libm(-e[k]);
    std::vector<double> d(n * 3);
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasTrans, ni, 3, ndi, 1.0, tr.data(), ndi,
                pack_->phi.data(), ndi, 0.0, d.data(), 3);
    for (std::size_t k = 0; k < n * 3; ++k) {
        double v = d[k];
        if (v < 1e-12) v = 1e-12;  // np.clip(v, 1e-12, None); NaN stays NaN
        out[k] = -std::log10(v) / pack_->divide;
    }
}

void Ecn2Model::cv(const double* scan, std::size_t n, double* out) const {
    std::vector<double> pts(3 * n);
    for (std::size_t i = 0; i < 3 * n; ++i) {
        pts[i] = (scan[i] >= 0.0 && scan[i] <= 1.0) ? scan[i] : clip_d(scan[i], 0.0, 1.0);
    }
    tetralerp_unit(*cube_, pts.data(), n, out);
    for (std::size_t p = 0; p < n; ++p) {
        if (!std::isfinite(scan[3 * p]) || !std::isfinite(scan[3 * p + 1]) ||
            !std::isfinite(scan[3 * p + 2])) {
            for (int c = 0; c < 3; ++c) out[3 * p + static_cast<std::size_t>(c)] =
                std::numeric_limits<double>::quiet_NaN();
        }
    }
}

Ecn2Model::Masks Ecn2Model::masks(const double* L, std::size_t n) const {
    Masks mk;
    mk.support.resize(n);
    mk.cube.resize(n);
    mk.nonneg.resize(n);
    mk.scan.resize(n * 3);
    for (std::size_t i = 0; i < n; ++i) {
        bool sup = true;
        for (int l = 0; l < 3; ++l) {
            const double v = L[i * 3 + static_cast<std::size_t>(l)];
            if (!(v >= lo_l_[l] && v <= hi_l_[l])) sup = false;
        }
        mk.support[i] = sup ? 1 : 0;
    }
    scan(L, n, mk.scan.data());
    for (std::size_t i = 0; i < n; ++i) {
        bool cub = true;
        for (int c = 0; c < 3; ++c) {
            const double v = mk.scan[i * 3 + static_cast<std::size_t>(c)];
            if (!(v >= 0.0 && v <= 1.0)) cub = false;
        }
        mk.cube[i] = cub ? 1 : 0;
    }
    std::vector<double> am(3 * n);
    amounts(L, n, am.data());
    for (std::size_t i = 0; i < n; ++i) {
        bool pos = true;
        for (int l = 0; l < 3; ++l) {
            if (!(am[i * 3 + static_cast<std::size_t>(l)] >= 0.0)) pos = false;
        }
        mk.nonneg[i] = pos ? 1 : 0;
    }
    return mk;
}

std::vector<double> Ecn2Model::deltas_with_sens(const std::vector<double>& sens,
                                                const std::vector<double>& R,
                                                const std::vector<double>& S, double cut,
                                                const std::vector<double>* extra) const {
    const std::size_t wn = pack_->wn;
    if (R.size() != 24 * wn || S.size() != wn) {
        throw std::runtime_error("deltas: reference or SPD has the wrong shape");
    }
    if (extra && extra->size() != 24 * 3) throw std::runtime_error("deltas: extra has the wrong shape");
    std::vector<double> w(wn);
    for (std::size_t j = 0; j < wn; ++j) w[j] = pack_->wl[j] >= cut ? S[j] : 0.0;
    std::vector<double> sw(3 * wn);
    for (int l = 0; l < 3; ++l) {
        for (std::size_t j = 0; j < wn; ++j) {
            sw[static_cast<std::size_t>(l) * wn + j] =
                sens[static_cast<std::size_t>(l) * wn + j] * w[j];
        }
    }
    const int wni = static_cast<int>(wn);
    std::vector<double> X(24 * 3);
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasTrans, 24, 3, wni, 1.0, R.data(), wni,
                sw.data(), wni, 0.0, X.data(), 3);
    std::vector<double> E(24 * 3);
    for (std::size_t p = 0; p < 24; ++p) {
        for (int l = 0; l < 3; ++l) {
            double x = X[p * 3 + static_cast<std::size_t>(l)];
            if (extra) x += (*extra)[p * 3 + static_cast<std::size_t>(l)];
            E[p * 3 + static_cast<std::size_t>(l)] = std::log10(x);
        }
    }
    std::vector<double> D(24 * 3);
    for (std::size_t p = 0; p < 24; ++p) {
        for (int l = 0; l < 3; ++l) {
            D[p * 3 + static_cast<std::size_t>(l)] =
                E[p * 3 + static_cast<std::size_t>(l)] - E[static_cast<std::size_t>(pack_->n5) * 3 +
                                                           static_cast<std::size_t>(l)];
        }
    }
    return D;
}

std::vector<double> Ecn2Model::deltas(const std::vector<double>& R, const std::vector<double>& S,
                                      double cut, const std::vector<double>* extra) const {
    return deltas_with_sens(sens_, R, S, cut, extra);
}

Ecn2Model::TargetResult Ecn2Model::target_with_sens(const std::vector<double>& sens,
                                                    const std::vector<double>& R,
                                                    const std::vector<double>& S, double cut,
                                                    double n5_apd_g,
                                                    const std::vector<double>* extra) const {
    TargetResult res;
    const std::vector<double> D = deltas_with_sens(sens, R, S, cut, extra);
    const std::size_t n5 = static_cast<std::size_t>(pack_->n5);
    auto unenc_g = [](const double* cv) {
        const double scale = 0.92 * 8000.0 / 65535.0;
        return (cv[1] - kEcn2Cv0) / scale;
    };
    auto f_raw = [&](double s) {
        const double logH[3] = {s + D[n5 * 3 + 0], s + D[n5 * 3 + 1], s + D[n5 * 3 + 2]};
        double sc[3];
        scan(logH, 1, sc);
        double cvrow[3];
        cv(sc, 1, cvrow);
        return unenc_g(cvrow) - n5_apd_g;
    };
    auto f_checked = [&](double s) {
        const double v = f_raw(s);
        if (std::isnan(v)) {
            throw std::invalid_argument(
                fmt("The function value at x=%s is NaN; solver cannot continue.", py_float_repr(s).c_str()));
        }
        return v;
    };
    double lo = lo_l_[0], hi = hi_l_[0];
    for (int l = 1; l < 3; ++l) {
        if (lo_l_[l] > lo) lo = lo_l_[l];
        if (hi_l_[l] < hi) hi = hi_l_[l];
    }
    const double a = lo + 0.01, b = hi - 0.01;
    const double fa = f_raw(a), fb = f_raw(b);
    if (fa * fb > 0.0) {
        res.error = fmt("measured Neutral 5 green APD %.3f D lies outside the model's range %.3f..%.3f",
                        n5_apd_g, fa + n5_apd_g, fb + n5_apd_g);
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
        throw std::runtime_error(fmt("Failed to converge after %d iterations.", br.iterations));
    }
    const double s = br.root;
    std::vector<double> L(24 * 3);
    for (std::size_t p = 0; p < 24; ++p) {
        for (int l = 0; l < 3; ++l) L[p * 3 + static_cast<std::size_t>(l)] = s + D[p * 3 + static_cast<std::size_t>(l)];
    }
    Masks mk = masks(L.data(), 24);
    if (!(mk.support[n5] && mk.cube[n5] && mk.nonneg[n5])) {
        res.error = fmt("the model's Neutral 5 at the solved exposure %.3f log10 is not admissible "
                        "(support %s, cube domain %s, non-negative amounts %s)",
                        s, py_bool(mk.support[n5] != 0), py_bool(mk.cube[n5] != 0),
                        py_bool(mk.nonneg[n5] != 0));
        return res;
    }
    res.T.assign(24 * 3, 0.0);
    cv(mk.scan.data(), 24, res.T.data());
    for (std::size_t p = 0; p < 24; ++p) {
        if (!(mk.support[p] && mk.cube[p] && mk.nonneg[p])) {
            for (int l = 0; l < 3; ++l) res.T[p * 3 + static_cast<std::size_t>(l)] =
                std::numeric_limits<double>::quiet_NaN();
        }
    }
    res.ok = true;
    res.s = s;
    return res;
}

Ecn2Model::TargetResult Ecn2Model::target(const std::vector<double>& R, const std::vector<double>& S,
                                          double cut, double n5_apd_g,
                                          const std::vector<double>* extra) const {
    return target_with_sens(sens_, R, S, cut, n5_apd_g, extra);
}

std::vector<std::string> Ecn2Model::reasons(const std::vector<double>& R, const std::vector<double>& S,
                                            double cut, double s,
                                            const std::vector<double>* extra) const {
    const std::vector<double> D = deltas_with_sens(sens_, R, S, cut, extra);
    std::vector<double> L(24 * 3);
    for (std::size_t p = 0; p < 24; ++p) {
        for (int l = 0; l < 3; ++l) L[p * 3 + static_cast<std::size_t>(l)] = s + D[p * 3 + static_cast<std::size_t>(l)];
    }
    const Masks mk = masks(L.data(), 24);
    std::vector<std::string> out(24);
    for (std::size_t p = 0; p < 24; ++p) {
        if (mk.support[p] && mk.cube[p] && mk.nonneg[p]) out[p] = "";
        else if (!mk.support[p]) out[p] = "OUTSIDE_SUPPORT";
        else if (!mk.cube[p]) out[p] = "OUTSIDE_CUBE";
        else out[p] = "NEGATIVE_AMOUNT";
    }
    return out;
}

}  // namespace scancore
