#include "scancore/calibrate.hpp"

#include <Accelerate/Accelerate.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <charconv>
#include <cmath>
#include <cstdarg>
#include <cstddef>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <limits>
#include <map>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

#include "scancore/colour_matrix.hpp"
#include "scancore/film.hpp"

// Native colorchecker_calibration.py analysis_main for the C-41 route: the
// frame-to-target steps (analysis_main:1134-1230), the route extras around
// calibration_pass (route_c41.py:327 stage_extras, :335 target_outside, :339
// recommended_flags), and step 12's compiled check replaced by a comparison
// between the fit's double chain and the export renderer's film.hpp nodes.

namespace scancore {

namespace {

// colorchecker_calibration.py:91 QUADRANT_SPREAD_D.
constexpr double kQuadrantSpreadD = 0.02;

std::string fmt(const char* format, ...) __attribute__((format(printf, 1, 2)));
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

// Python repr(float), used where CC formats a rounded value with %s or
// %s.tolist() (route_c41.py:327-352 flags, Residuals orientation_check).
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

// Python repr(str) for the parse_corners error text.
std::string py_str_repr(const std::string& s) {
    const bool has_single = s.find('\'') != std::string::npos;
    const bool has_double = s.find('"') != std::string::npos;
    const char quote = (has_single && !has_double) ? '"' : '\'';
    std::string out(1, quote);
    for (char ch : s) {
        const unsigned char u = static_cast<unsigned char>(ch);
        if (ch == quote) {
            out.push_back('\\');
            out.push_back(quote);
        } else if (ch == '\\') {
            out += "\\\\";
        } else if (ch == '\n') {
            out += "\\n";
        } else if (ch == '\r') {
            out += "\\r";
        } else if (ch == '\t') {
            out += "\\t";
        } else if (u < 0x20 || u == 0x7f) {
            char buf[8];
            std::snprintf(buf, sizeof buf, "\\x%02x", u);
            out += buf;
        } else {
            out.push_back(ch);
        }
    }
    out.push_back(quote);
    return out;
}

// Python float(token) on one corner component (surrounding whitespace ignored).
bool parse_py_float(const std::string& token, double& out) {
    std::size_t a = 0, b = token.size();
    while (a < b && std::isspace(static_cast<unsigned char>(token[a]))) ++a;
    while (b > a && std::isspace(static_cast<unsigned char>(token[b - 1]))) --b;
    if (a == b) return false;
    const std::string trimmed = token.substr(a, b - a);
    if (trimmed.find('_') != std::string::npos) return false;
    char* end = nullptr;
    const double v = std::strtod(trimmed.c_str(), &end);
    if (end != trimmed.c_str() + trimmed.size()) return false;
    out = v;
    return true;
}

// numpy pairwise summation (loops.c pairwise_sum_DOUBLE), as np.mean sums.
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
        double res = ((r[0] + r[1]) + (r[2] + r[3])) + ((r[4] + r[5]) + (r[6] + r[7]));
        for (; i < n; ++i) res += a[i];
        return res;
    }
    std::size_t n2 = n / 2;
    n2 -= n2 % 8;
    return pairwise_sum(a, n2) + pairwise_sum(a + n2, n - n2);
}

// np.round(v, decimals).tolist() printed by Python str(list): rint(a * 10^k) /
// 10^k per element (numpy's npy_around scaling), then Python float repr.
std::string round_list(const double* v, std::size_t n, int decimals) {
    double factor = 1.0;
    for (int i = 0; i < decimals; ++i) factor *= 10.0;
    std::string out = "[";
    for (std::size_t i = 0; i < n; ++i) {
        if (i > 0) out += ", ";
        const double rounded = std::rint(v[i] * factor) / factor;
        out += py_float_repr(rounded);
    }
    out += "]";
    return out;
}

// np.nanmax of three values: NaN only when all are NaN.
double nanmax3(const double* v) {
    bool any = false;
    double m = 0.0;
    for (int i = 0; i < 3; ++i) {
        if (std::isnan(v[i])) continue;
        if (!any || v[i] > m) m = v[i];
        any = true;
    }
    return any ? m : std::numeric_limits<double>::quiet_NaN();
}

double clip_d(double x, double lo, double hi) {
    if (x < lo) return lo;
    if (x > hi) return hi;
    return x;
}

// np.interp on sorted knots (linear interpolation, endpoints clamped, FMA as
// numpy's compiled kernel), as Residuals.cpp.
double interp1(double h, const double* xp, const double* fp, int n) {
    if (std::isnan(h)) return std::numeric_limits<double>::quiet_NaN();
    if (h <= xp[0]) return fp[0];
    if (h >= xp[n - 1]) return fp[n - 1];
    int lo = 0, hi = n - 1;
    while (hi - lo > 1) {
        const int mid = lo + ((hi - lo) >> 1);
        if (xp[mid] <= h) lo = mid;
        else hi = mid;
    }
    const double slope = (fp[hi] - fp[lo]) / (xp[hi] - xp[lo]);
    return std::fma(slope, h - xp[lo], fp[lo]);
}

// locus_follow_dctl.py:226 Curve.s_ext / Line.s_ext, via RouteSetup's curve.
void curve_s_ext(const RouteSetup& setup, double x, double out[3]) {
    if (setup.curve_kind() == 2) {
        const std::vector<double>& f = setup.line_f();
        const double kmid = setup.curve_kmid();
        out[0] = kmid + (x - kmid) * f[0];
        out[1] = kmid + (x - kmid) * f[1];
        out[2] = kmid + (x - kmid) * f[2];
        return;
    }
    const std::vector<double>& g = setup.curve_g();
    const std::vector<double>& R = setup.curve_r();
    const std::vector<double>& B = setup.curve_b();
    const int n = static_cast<int>(g.size());
    const double h = clip_d(x, g.front(), g.back());
    const double r = interp1(h, g.data(), R.data(), n);
    const double bb = interp1(h, g.data(), B.data(), n);
    out[0] = x + r - h;
    out[1] = x;
    out[2] = x + bb - h;
}

RouteBasis basis_of(const RouteStage& stage) {
    return stage.basis == "stock" ? RouteBasis::Stock : RouteBasis::Identity;
}

std::size_t param_index(const RouteSetup& setup, const char* name) {
    const std::vector<std::string>& params = setup.params();
    for (std::size_t i = 0; i < params.size(); ++i) {
        if (params[i] == name) return i;
    }
    throw std::out_of_range(std::string("unknown parameter: ") + name);
}

// route_c41.py:480 node2a_k: PIVOT + (K - PIVOT) @ (Sn @ C @ N).T, with
// numpy's two cblas_dgemm products (Residuals.cpp stage_de).
void node2a_k(const RouteSetup& setup, const double* K, std::size_t n, const double* values,
              RouteBasis basis, double* out) {
    static const char* const names[9] = {"cRR", "cRG", "cRB", "cGR", "cGG",
                                         "cGB", "cBR", "cBG", "cBB"};
    double C[9];
    for (std::size_t i = 0; i < 9; ++i) C[i] = values[param_index(setup, names[i])];
    static const double kIdentity[9] = {1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0};
    const double* S = (basis == RouteBasis::Stock) ? setup.basis_sn().data() : kIdentity;
    const double* N = (basis == RouteBasis::Stock) ? setup.basis_n().data() : kIdentity;
    double m1[9];
    double M[9];
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, 3, 3, 3, 1.0, S, 3, C, 3, 0.0, m1, 3);
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, 3, 3, 3, 1.0, m1, 3, N, 3, 0.0, M, 3);
    const double pivot = setup.pivot();
    std::vector<double> din(3 * n);
    for (std::size_t i = 0; i < 3 * n; ++i) din[i] = K[i] - pivot;
    std::vector<double> tmp(3 * n);
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasTrans, static_cast<int>(n), 3, 3, 1.0,
                din.data(), 3, M, 3, 0.0, tmp.data(), 3);
    for (std::size_t i = 0; i < 3 * n; ++i) out[i] = pivot + tmp[i];
}

// locus_follow_dctl.py:251 transform for one k row, master = RouteSetup's
// curve, gamma and gain, with stage trims and optional clip (Residuals.cpp
// transform_row with clip=False support, used by chain_k clip=False).
void transform_row(const RouteSetup& setup, const double* kin, const double* trim,
                   double gamma, bool clip, double* out) {
    const double gain = setup.gain();
    const double pivot = setup.pivot();
    const bool fast = (gamma == 1.0) && (gain == 0.0) && (trim[0] == 0.0) &&
                      (trim[1] == 0.0) && (trim[2] == 0.0);
    if (fast) {
        for (int c = 0; c < 3; ++c) out[c] = kin[c];
        return;
    }
    double pre[3];
    if (setup.curve_kind() == 0) {
        for (int c = 0; c < 3; ++c) {
            pre[c] = (pivot + (kin[c] - pivot) * gamma) + gain;
        }
    } else {
        const double g = kin[1];
        const double gout = (pivot + gamma * (g - pivot)) + gain;
        double s_out[3];
        double s_in[3];
        curve_s_ext(setup, gout, s_out);
        curve_s_ext(setup, g, s_in);
        for (int c = 0; c < 3; ++c) pre[c] = s_out[c] + gamma * (kin[c] - s_in[c]);
    }
    for (int c = 0; c < 3; ++c) {
        const double v = pre[c] + trim[c];
        out[c] = clip ? clip_d(v, 0.0, 1.0) : v;
    }
}

// route_c41.py:487 chain_k: node 2a then node 3 master with gain trims.
void chain_k(const RouteSetup& setup, const double* K, std::size_t n, const double* values,
             RouteBasis basis, bool clip, double* out) {
    std::vector<double> k2(3 * n);
    node2a_k(setup, K, n, values, basis, k2.data());
    const double trim[3] = {values[param_index(setup, "gainR")],
                            values[param_index(setup, "gainG")],
                            values[param_index(setup, "gainB")]};
    const double gamma = setup.gamma();
    for (std::size_t r = 0; r < n; ++r) {
        transform_row(setup, k2.data() + 3 * r, trim, gamma, clip, out + 3 * r);
    }
}

// route_c41.py:497 master_k: target through node 3's master without trims;
// non-finite rows stay NaN.
void master_k(const RouteSetup& setup, const double* T, std::size_t n, bool clip, double* out) {
    const double zero_trim[3] = {0.0, 0.0, 0.0};
    const double gamma = setup.target_gamma();
    for (std::size_t r = 0; r < n; ++r) {
        const double* row = T + 3 * r;
        double* dst = out + 3 * r;
        const bool ok = std::isfinite(row[0]) && std::isfinite(row[1]) && std::isfinite(row[2]);
        if (!ok) {
            for (int c = 0; c < 3; ++c) dst[c] = std::numeric_limits<double>::quiet_NaN();
            continue;
        }
        transform_row(setup, row, zero_trim, gamma, clip, dst);
    }
}

// route_c41.py:191 Setup.basis_label via the setup pack's basis control.
std::string basis_label(const RouteSetup& setup, const std::string& stem, const std::string& basis) {
    const RouteControl& c = setup.control("basis");
    if (basis != "stock") return c.labels.empty() ? std::string() : c.labels[0];
    std::string ident = "LB_";
    for (char ch : stem) ident.push_back(static_cast<char>(std::toupper(static_cast<unsigned char>(ch))));
    for (std::size_t i = 0; i < c.ids.size(); ++i) {
        if (c.ids[i] == ident) {
            if (i < c.labels.size()) return c.labels[i];
            break;
        }
    }
    throw std::runtime_error("layer basis " + ident + " absent from the basis control");
}

std::string menu_ident_upper(const char* prefix, const std::string& stem) {
    std::string ident = prefix;
    for (char ch : stem) ident.push_back(static_cast<char>(std::toupper(static_cast<unsigned char>(ch))));
    return ident;
}

double menu_index(const RouteControl& control, const std::string& ident) {
    for (std::size_t i = 0; i < control.ids.size(); ++i) {
        if (control.ids[i] == ident) return static_cast<double>(i);
    }
    throw std::runtime_error("menu identifier " + ident + " absent from control " + control.name);
}

// route_c41.py:327 stage_extras.
struct StageExtras {
    double rms_density = 0.0;
    double rms_density_before = 0.0;
    int n_outside = 0;
};

StageExtras stage_extras(const RouteSetup& setup, const double* Kfill,
                         const std::vector<double>& values, RouteBasis basis,
                         const std::vector<char>& usable, const double* Tm0, const double* Tm0u) {
    constexpr std::size_t kRows = kRoutePatches;
    std::vector<double> kc(3 * kRows);
    std::vector<double> ku(3 * kRows);
    chain_k(setup, Kfill, kRows, values.data(), basis, true, kc.data());
    chain_k(setup, Kfill, kRows, values.data(), basis, false, ku.data());
    const double dmax = setup.dmax();
    std::vector<double> sq, squ;
    int outside = 0;
    for (std::size_t p = 0; p < kRows; ++p) {
        if (!usable[p]) continue;
        for (std::size_t c = 0; c < 3; ++c) {
            const std::size_t i = 3 * p + c;
            const double d = (kc[i] - Tm0[i]) * dmax;
            sq.push_back(d * d);
            const double du = (ku[i] - Tm0u[i]) * dmax;
            squ.push_back(du * du);
        }
        outside += detail::outside_count(ku.data() + 3 * p);
    }
    StageExtras out;
    if (!sq.empty()) {
        out.rms_density = std::sqrt(pairwise_sum(sq.data(), sq.size()) /
                                    static_cast<double>(sq.size()));
        out.rms_density_before = std::sqrt(pairwise_sum(squ.data(), squ.size()) /
                                           static_cast<double>(squ.size()));
    }
    out.n_outside = outside;
    return out;
}

// route_c41.py:335 target_outside.
int target_outside(const double* Tm0u, const std::vector<char>& usable) {
    int count = 0;
    for (std::size_t p = 0; p < kRoutePatches; ++p) {
        if (!usable[p]) continue;
        for (std::size_t c = 0; c < 3; ++c) {
            const double v = Tm0u[3 * p + c];
            if (v < -1e-9 || v > 1.0 + 1e-9) ++count;
        }
    }
    return count;
}

// route_c41.py:339 recommended_flags: INPUT_CLIP, LOCUS_FALLBACK and
// UNMEASURED_BAND rows in that order, appended to flag_rows and (for the
// first two) to flags_by_patch.
void recommended_flags(const RouteSetup& setup, const std::string& stem, const double* Kfill,
                       const double* T0, const double* values, const RouteStage& rec_stage,
                       const std::string& rec_name, const std::vector<char>& usable,
                       const SensitivityBands& bands, std::vector<FlagRow>& flag_rows,
                       std::array<std::vector<std::string>, kRoutePatches>& flags_by_patch) {
    constexpr std::size_t kRows = kRoutePatches;
    const RouteBasis basis = basis_of(rec_stage);
    // route_c41.py:382 recommended_flags: the greys method flags a diagonal
    // slope at its limit before the INPUT_CLIP rows.
    if (setup.density_route()) {
        // route_c41.py:408 recommended_flags: shared contrast carried by Gamma
        // comes before SLOPE_LIMIT. The text is route_c41.py:59 CONTRAST_TEXT.
        if (setup.gamma() != setup.target_gamma()) {
            FlagRow flag;
            flag.flag = "CONTRAST_IN_GAMMA";
            flag.where = rec_name;
            flag.detail = fmt(
                "the film has more contrast than the film model in at least one layer, so Gamma "
                "carries part of it: %.2f in place of %.2f. The print keeps the contrast of Gamma "
                "%.2f. Start every frame of the roll from this Gamma. A shadow on the dark patches "
                "of the chart looks the same: check that the light is even",
                setup.gamma(), setup.target_gamma(), setup.target_gamma());
            flag_rows.push_back(std::move(flag));
        }
        const std::vector<double> vals(values, values + setup.params().size());
        const std::vector<std::string> lim = at_limit_ids(setup, rec_stage, vals);
        bool slope = false;
        for (const std::string& name : lim) {
            if (name == "cRR" || name == "cGG" || name == "cBB") {
                slope = true;
                break;
            }
        }
        if (slope) {
            FlagRow flag;
            flag.flag = "SLOPE_LIMIT";
            flag.where = rec_name;
            flag.detail = setup.slope_warning();
            flag_rows.push_back(std::move(flag));
        }
    }
    std::vector<double> kc(3 * kRows);
    chain_k(setup, Kfill, kRows, values, basis, false, kc.data());
    for (std::size_t p = 0; p < kRows; ++p) {
        if (!usable[p]) continue;
        if (!detail::input_clip(kc.data() + 3 * p)) continue;
        FlagRow row;
        row.flag = "INPUT_CLIP";
        row.where = fmt("%s, patch %d (%s)", rec_name.c_str(), static_cast<int>(p) + 1,
                        patch_name(p).c_str());
        row.detail = "corrected k " + round_list(kc.data() + 3 * p, 3, 4) + " leaves [0, 1]";
        flag_rows.push_back(std::move(row));
        flags_by_patch[p].push_back("INPUT_CLIP");
    }
    if (setup.locus() &&
        (setup.gamma() != 1.0 || setup.target_gamma() != 1.0 || setup.gain() != 0.0)) {
        if (setup.curve_kind() == 2) {
            throw std::runtime_error("LOCUS_FALLBACK: the Locus line curve has no support interval");
        }
        const std::vector<double>& g = setup.curve_g();
        const double gain = setup.gain();
        const double pivot = 0.22;  // route_c41.py:50 PIVOT
        std::vector<double> k3(3 * kRows);
        node2a_k(setup, Kfill, kRows, values, basis, k3.data());
        const char* which_names[2] = {"measurement", "target"};
        const double* sources[2] = {k3.data(), T0};
        for (int w = 0; w < 2; ++w) {
            const double* X = sources[w];
            const double gamma = w == 0 ? setup.gamma() : setup.target_gamma();
            for (std::size_t p = 0; p < kRows; ++p) {
                if (!usable[p]) continue;
                const double gv = X[3 * p + 1];
                const double dest = (pivot + gamma * (gv - pivot)) + gain;
                std::vector<std::string> ends;
                if (!(gv >= g.front() && gv <= g.back())) ends.push_back("input");
                if (!(dest >= g.front() && dest <= g.back())) ends.push_back("destination");
                if (ends.empty()) continue;
                std::string joined;
                for (std::size_t i = 0; i < ends.size(); ++i) {
                    if (i > 0) joined += " and ";
                    joined += ends[i];
                }
                FlagRow row;
                row.flag = "LOCUS_FALLBACK";
                row.where = fmt("patch %d (%s)", static_cast<int>(p) + 1, patch_name(p).c_str());
                row.detail = fmt("%s green %s outside the Locus curve support %.4f-%.4f k; "
                                 "the departure is held constant",
                                 which_names[w], joined.c_str(), g.front(), g.back());
                flag_rows.push_back(std::move(row));
                std::vector<std::string>& list = flags_by_patch[p];
                if (std::find(list.begin(), list.end(), "LOCUS_FALLBACK") == list.end()) {
                    list.push_back("LOCUS_FALLBACK");
                }
            }
        }
    }
    for (const auto& kv : bands.unmeasured) {
        FlagRow row;
        row.flag = "UNMEASURED_BAND";
        row.where = kv.first;
        row.detail = band_text(kv.second);
        flag_rows.push_back(std::move(row));
    }
    (void)stem;
}

Controls film_controls(const RouteSetup& setup, const std::string& file) {
    Controls out;
    for (const RouteControl& rc : setup.controls()) {
        if (rc.file != file) continue;
        out.names.push_back(rc.name);
        Control c;
        c.label = rc.label;
        if (rc.kind == RouteControl::Kind::Slider) {
            c.type = Control::Type::SliderFloat;
            c.default_value = rc.default_value;
            c.min_value = rc.min;
            c.max_value = rc.max;
            c.step = rc.step;
        } else if (rc.kind == RouteControl::Kind::CheckBox) {
            c.type = Control::Type::CheckBox;
            c.default_value = rc.default_value;
        } else {
            c.type = Control::Type::Combo;
            c.default_value = rc.default_value;
            c.ids = rc.ids;
            c.labels = rc.labels;
        }
        out.items.push_back(std::move(c));
    }
    return out;
}

// analysis_main step 12: max |dk| over the usable K rows between chain_k (the
// fit's emulation, Residuals' arithmetic) and film.hpp density_crosstalk then
// print_adjustment fed route_c41.control_values for the recommended stage.
double native_compiled_dk(const RouteSetup& setup, const std::string& stem, const double* K,
                          std::size_t n, const double* values, RouteBasis basis) {
    std::vector<double> emulated(3 * n);
    chain_k(setup, K, n, values, basis, true, emulated.data());

    const Controls xt_controls = film_controls(setup, "xt");
    const Controls pa_controls = film_controls(setup, "pa");
    std::map<std::string, Basis> bases;
    {
        Basis b{};
        for (int r = 0; r < 3; ++r) {
            for (int c = 0; c < 3; ++c) {
                b.sn[r][c] = setup.basis_sn()[static_cast<std::size_t>(r * 3 + c)];
                b.n[r][c] = setup.basis_n()[static_cast<std::size_t>(r * 3 + c)];
            }
        }
        bases[menu_ident_upper("LB_", stem)] = b;
    }
    std::map<std::string, Curve> curves;
    if (setup.curve_kind() == 1) {
        Curve cv;
        cv.g = setup.curve_g();
        cv.r = setup.curve_r();
        cv.b = setup.curve_b();
        curves[stem] = std::move(cv);
    } else if (setup.curve_kind() == 2) {
        throw std::runtime_error("compiled check: Locus line curve is not supported by film.hpp");
    }

    static const char* const c_names[9] = {"cRR", "cRG", "cRB", "cGR", "cGG",
                                           "cGB", "cBR", "cBG", "cBB"};
    ControlValues xtv;
    for (const char* name : c_names) xtv[name] = values[param_index(setup, name)];
    xtv["hold"] = 0.0;
    xtv["basis"] = basis == RouteBasis::Stock
                       ? menu_index(setup.control("basis"), menu_ident_upper("LB_", stem))
                       : 0.0;
    ControlValues pav;
    pav["gamma"] = setup.gamma();
    pav["gain"] = setup.gain();
    pav["pivot"] = 0.22;  // route_c41.py:50 PIVOT
    pav["gainR"] = values[param_index(setup, "gainR")];
    pav["gainG"] = values[param_index(setup, "gainG")];
    pav["gainB"] = values[param_index(setup, "gainB")];
    pav["literal"] = 0.0;
    pav["stock"] = setup.locus()
                       ? menu_index(setup.control("stock"), menu_ident_upper("LS_", stem))
                       : 0.0;

    std::vector<double> k1(3 * n);
    std::vector<double> k2(3 * n);
    density_crosstalk(K, n, xtv, xt_controls, bases, stem, k1.data());
    print_adjustment(k1.data(), n, pav, pa_controls, curves, stem, k2.data());
    double dk = 0.0;
    for (std::size_t i = 0; i < 3 * n; ++i) {
        const double d = std::fabs(k2[i] - emulated[i]);
        if (d > dk) dk = d;
    }
    return dk;
}

}  // namespace

// route_c41.py:327-346, stage_extras and recommended_flags use the same margin.
int detail::outside_count(const double* rgb) {
    return static_cast<int>(std::count_if(rgb, rgb + 3, [](double v) {
        return v < -1e-9 || v > 1.0 + 1e-9;
    }));
}

bool detail::input_clip(const double* rgb) {
    return std::any_of(rgb, rgb + 3, [](double v) {
        return v < -1e-9 || v > 1.0 + 1e-9;
    });
}

bool detail::check_quadrant(double qmax) {
    return qmax > kQuadrantSpreadD;
}

void detail::set_compiled_check(ChartReport& report, double dk, std::size_t n_usable) {
    report.compiled_check.max_dk = dk;
    if (dk > kCompiledTol) {
        report.exit_code = 3;
        report.compiled_check.text = fmt(
            "FAIL: max |dk| %.3g exceeds %.0e between the compiled DCTLs and the Python emulation.",
            dk, kCompiledTol);
    } else {
        report.exit_code = 0;
        report.compiled_check.text = fmt(
            "PASS: max |dk| %.3g (limit %.0e) over %d usable patches through both compiled DCTLs.",
            dk, kCompiledTol, static_cast<int>(n_usable));
    }
}

std::vector<Vec2> parse_corners(const std::vector<std::string>& items) {
    std::vector<Vec2> out;
    out.reserve(items.size());
    for (const std::string& s : items) {
        const std::size_t comma = s.find(',');
        double x = 0.0, y = 0.0;
        bool ok = comma != std::string::npos && s.find(',', comma + 1) == std::string::npos;
        if (ok) {
            ok = parse_py_float(s.substr(0, comma), x) &&
                 parse_py_float(s.substr(comma + 1), y);
        }
        if (!ok) {
            throw ChartError(ChartError::Kind::Fail,
                             "ABORT: corner " + py_str_repr(s) + " is not X,Y");
        }
        out.push_back({x, y});
    }
    return out;
}

ChartReport analyse_chart(const ChartInput& input, const ChartModel& model,
                          RouteSetup setup, std::size_t threads,
                          const ProgressCallback& on_progress,
                          const std::function<bool()>& cancel) {
    if (input.width < 1 || input.height < 1 || input.rgb == nullptr) {
        throw std::invalid_argument("analyse_chart: frame pixels are missing");
    }
    ChartReport report;
    std::atomic<bool> stopped{false};
    const auto check_cancel = [&]() {
        if (stopped.load() || (cancel && cancel())) {
            stopped.store(true);
            throw CalibrationCancelled();
        }
    };
    check_cancel();
    const auto emit = [&](int k, int n, const std::string& text, bool step) {
        check_cancel();
        report.progress.push_back(ProgressEvent{k, n, text, step});
        if (on_progress) on_progress(k, n, text, step);
    };

    const ModelPack& pack = model.pack();
    const std::string& stem = pack.stem;
    constexpr std::size_t kRows = kRoutePatches;
    RouteWorkspace route_ws;

    // 1-3. read, extract, orient (analysis_main:1157-1177).
    emit(1, 7, "Reading the chart frame " + input.frame_name, true);
    if (!input.has_roll_anchor || input.roll_anchor.empty()) {
        throw ChartError(ChartError::Kind::Fail,
                         fmt("ABORT: %s carries no roll_anchor in its capture_metadata "
                             "(anchor not baked in)",
                             input.frame_name.c_str()));
    }
    const Mat3 H = grid_homography(input.corners);
    emit(2, 7, fmt("Extracting the 24 patches (window %g of the pitch)", input.window), true);
    const ChartImage image{input.height, input.width, input.rgb};
    const PatchExtraction ex = extract_patches(image, H, input.window);
    double D[3 * kRows];
    for (std::size_t p = 0; p < kRows; ++p) {
        for (std::size_t c = 0; c < 3; ++c) D[3 * p + c] = ex.D[p][c];
    }
    const RouteMeasure measured = setup.measure(D);
    setup.orientation_check(measured.K.data());

    bool nodata[kRows];
    for (std::size_t p = 0; p < kRows; ++p) {
        nodata[p] = !(std::isfinite(ex.D[p][0]) && std::isfinite(ex.D[p][1]) &&
                      std::isfinite(ex.D[p][2]));
    }
    std::array<bool, kRows> excluded{};
    for (int p : input.exclude) {
        if (p < 1 || p > 24) {
            throw ChartError(ChartError::Kind::Fail,
                             fmt("ABORT: --exclude %d is not a patch number", p));
        }
        excluded[static_cast<std::size_t>(p - 1)] = true;
    }

    std::vector<FlagRow> flags;
    const auto add_flag = [&](std::size_t p, const std::string& name, const std::string& detail) {
        report.flags_by_patch[p].push_back(name);
        FlagRow row;
        row.flag = name;
        row.where = fmt("patch %d (%s)", static_cast<int>(p) + 1, patch_name(p).c_str());
        row.detail = detail;
        flags.push_back(std::move(row));
    };
    for (std::size_t p = 0; p < kRows; ++p) {
        if (nodata[p]) add_flag(p, "NO_DATA", "no positive sample in the window");
        if (ex.nonpos[p]) {
            add_flag(p, "NONPOSITIVE",
                     fmt("%d samples <= 0 left out of the medians; patch excluded from every fit",
                         ex.nonpos[p]));
        }
        if (ex.outside[p]) {
            add_flag(p, "WINDOW_OUTSIDE",
                     fmt("a window corner lies more than %.2f grid units from the patch centre",
                         kWindowHalfMax));
        }
        const double qmax = nanmax3(ex.Q[p].data());
        if (detail::check_quadrant(qmax)) {
            add_flag(p, "QUADRANT_SPREAD",
                     "quadrant medians span " + round_list(ex.Q[p].data(), 3, 3) + " D (R G B)");
        }
        if (measured.clipped[p]) {
            add_flag(p, "CLIPPED",
                     "input k " + round_list(measured.kin.data() + 3 * p, 3, 4) + " at 0 or 1");
        }
        if (excluded[p]) add_flag(p, "EXCLUDED", "--exclude");
    }
    {
        const std::vector<std::string>& n5_flags = report.flags_by_patch[kN5Patch];
        if (std::find(n5_flags.begin(), n5_flags.end(), "QUADRANT_SPREAD") != n5_flags.end()) {
            FlagRow row;
            row.flag = "N5_SPREAD";
            row.where = fmt("patch %d (%s)", kN5Patch + 1, patch_name(kN5Patch).c_str());
            row.detail = "quadrant medians span " +
                         round_list(ex.Q[kN5Patch].data(), 3, 3) +
                         fmt(" D (R G B), above %.2f D; Neutral 5 anchors every target and sets "
                             "the exposure",
                             kQuadrantSpreadD);
            flags.push_back(std::move(row));
        }
    }
    const N5Result ok5 = n5_admissible(report.flags_by_patch[kN5Patch]);
    if (!ok5.ok) {
        throw ChartError(ChartError::Kind::Fail, "ABORT: " + ok5.message);
    }

    // 5. targets (analysis_main:1187-1218).
    emit(3, 7, "Building the model targets (light " + pack.light + ")", true);
    if (pack.central_index < 0 ||
        static_cast<std::size_t>(pack.central_index) >= pack.cases.size()) {
        throw std::invalid_argument("model pack has no central light case");
    }
    const std::size_t central = static_cast<std::size_t>(pack.central_index);
    const LightCase& central_case = pack.cases[central];
    const double n5_g = setup.n5_anchor(measured.K.data());
    const std::vector<BuildTarget> tgts = build_targets(model, n5_g);
    if (tgts.size() != pack.cases.size()) {
        throw std::invalid_argument("model pack case count mismatch");
    }
    if (!tgts[central].ok) {
        throw ChartError(ChartError::Kind::Fail,
                         "ABORT: central case: " + tgts[central].error);
    }
    if (tgts[central].T.size() != 3 * kRows) {
        throw std::invalid_argument("central target shape");
    }
    std::vector<double> T0 = tgts[central].T;
    report.exposure_central = tgts[central].s;

    std::vector<char> usable(kRows, 0);
    for (std::size_t p = 0; p < kRows; ++p) {
        bool tfin = std::isfinite(T0[3 * p]) && std::isfinite(T0[3 * p + 1]) &&
                    std::isfinite(T0[3 * p + 2]);
        usable[p] = (!nodata[p] && !measured.clipped[p] && !excluded[p] && ex.nonpos[p] == 0 &&
                     !ex.outside[p] && tfin)
                        ? 1
                        : 0;
    }
    const TargetFlags tf = target_flags(model, pack, central_case, report.exposure_central);
    for (const TargetFlag& f : tf.flags) {
        add_flag(static_cast<std::size_t>(f.patch), f.flag, f.detail);
    }
    for (std::size_t p = 0; p < kRows; ++p) {
        bool tfin = std::isfinite(T0[3 * p]) && std::isfinite(T0[3 * p + 1]) &&
                    std::isfinite(T0[3 * p + 2]);
        if (!tfin) usable[p] = 0;
    }
    {
        int count = 0, greys = 0;
        for (std::size_t p = 0; p < kRows; ++p) {
            if (!usable[p]) continue;
            ++count;
            if (p >= static_cast<std::size_t>(kGreysFirst) &&
                p < static_cast<std::size_t>(kGreysFirst + 6)) {
                ++greys;
            }
        }
        if (count < kMinUsable || greys < 3) {
            throw ChartError(ChartError::Kind::Fail,
                             fmt("ABORT: %d usable patches (%d greys); at least %d and 3 needed",
                                 count, greys, kMinUsable));
        }
    }
    // analysis_main:1236-1240: the C-41 fit needs 4 usable greys (19-23).
    if (setup.density_route()) {
        const RouteStage& grey_stage = setup.stages().back();
        if (!stage_eligible(grey_stage, usable)) {
            throw ChartError(ChartError::Kind::Fail,
                             "ABORT: the C-41 fit needs at least 4 usable patches among "
                             "19-23; usable: " +
                                 greys_usable_text(grey_stage, usable));
        }
    }
    std::vector<double> Kfill(3 * kRows);
    for (std::size_t i = 0; i < 3 * kRows; ++i) {
        Kfill[i] = std::isfinite(measured.K[i]) ? measured.K[i] : 0.5;
    }
    // analysis_main:1248-1253: shared contrast moves into Gamma (node 2).
    if (setup.density_route()) {
        const std::optional<double> moved =
            shared_contrast(setup, Kfill.data(), T0.data(), usable);
        if (moved.has_value()) {
            // The analysis_main say line is not part of sc_analyse_chart's
            // progress events (sc_calibrate reports it).
            setup.set_measurement_gamma(*moved);
        }
    }
    std::vector<double> tlab0(3 * kRows);
    setup.target_lab(T0.data(), tlab0.data(), route_ws);

    // 7. fits: target_ref then calibration_pass (analysis_main:1221-1324).
    std::vector<double> Tm0(3 * kRows);
    std::vector<double> Tm0u(3 * kRows);
    master_k(setup, T0.data(), kRows, true, Tm0.data());
    master_k(setup, T0.data(), kRows, false, Tm0u.data());

    std::vector<ScenarioTarget> scenarios(pack.cases.size());
    for (std::size_t c = 0; c < pack.cases.size(); ++c) {
        ScenarioTarget& sc = scenarios[c];
        sc.light_case = pack.cases[c];
        sc.has_target = tgts[c].ok;
        if (sc.has_target) {
            sc.T = tgts[c].T;
            sc.s = tgts[c].s;
        } else {
            sc.error = tgts[c].error;
        }
    }

    const ProgressCallback emit_cb = [&](int k, int n, const std::string& text, bool step) {
        emit(k, n, text, step);
    };
    const RecommendedFlagsHook hook =
        [&](const StageRow& rec, const RouteStage& rec_stage, std::vector<FlagRow>& out_flags) {
            check_cancel();
            recommended_flags(setup, stem, Kfill.data(), T0.data(), rec.values.data(),
                              rec_stage, rec.name, usable, tf.bands, out_flags,
                              report.flags_by_patch);
        };
    // colorchecker_calibration.stage_route: S0 shows the chart before any
    // correction, so at the first Gamma.
    std::optional<RouteSetup> before;
    if (setup.gamma() != setup.target_gamma()) {
        before = setup;
        before->set_measurement_gamma(setup.target_gamma());
    }
    const CalibrationStagesResult pass =
        calibration_pass(setup, model, measured.K.data(), Kfill.data(), usable, tlab0.data(),
                         scenarios, threads, emit_cb, hook,
                         cancel ? std::function<void()>(check_cancel) : nullptr,
                         before ? &*before : nullptr);

    // Per-stage route extras and the report rows (analysis_main:1238-1250,
    // :1365-1373).
    const std::vector<RouteStage>& stage_table = setup.stages();
    if (pass.stages.size() != stage_table.size()) {
        throw std::runtime_error("calibration_pass stage table size mismatch");
    }
    report.stages.reserve(stage_table.size());
    for (std::size_t i = 0; i < stage_table.size(); ++i) {
        const StageRow& row = pass.stages[i];
        const RouteStage& st = stage_table[i];
        StageReport sr;
        sr.name = row.name;
        sr.text = st.text;
        sr.basis_label = basis_label(setup, stem, st.basis);
        const StageExtras extras =
            stage_extras(before && st.fit == "none" ? *before : setup, Kfill.data(), row.values, basis_of(st), usable, Tm0.data(),
                         Tm0u.data());
        sr.rms_density = extras.rms_density;
        sr.rms_density_before = extras.rms_density_before;
        sr.n_outside = extras.n_outside;
        sr.n_params = row.n_params;
        sr.eligible = row.eligible;
        sr.at_limit = row.at_limit;
        sr.values = row.values;
        sr.in_block = row.in_block;
        sr.loo_mean = row.loo_block.mean;
        sr.loo_colours = row.loo_block.colours;
        sr.loo_greys = row.loo_block.greys;
        sr.loo_max = row.loo_block.max;
        sr.loo = row.loo;
        sr.de = row.de;
        report.stages.push_back(std::move(sr));
    }
    if (pass.recommended >= pass.stages.size()) {
        throw std::runtime_error("calibration_pass recommended index out of range");
    }
    report.target_outside = target_outside(Tm0u.data(), usable);
    report.bracket = pass.bracket;
    report.alternatives = pass.alternatives;

    const StageRow& rec = pass.stages[pass.recommended];
    const RouteStage& rec_stage = stage_table[pass.recommended];
    report.recommended.name = rec.name;
    report.recommended.text = rec_stage.text;
    report.recommended.basis_label = basis_label(setup, stem, rec_stage.basis);

    for (const FlagRow& flag : flags) report.flags.push_back(flag);
    for (const FlagRow& flag : pass.flags) report.flags.push_back(flag);

    // 12. native compiled check (analysis_main:1318-1329).
    emit(7, 7, "Compiled check, roll frames and report", true);
    std::vector<double> Kuse;
    std::size_t n_usable = 0;
    for (std::size_t p = 0; p < kRows; ++p) {
        if (!usable[p]) continue;
        ++n_usable;
        for (std::size_t c = 0; c < 3; ++c) Kuse.push_back(Kfill[3 * p + c]);
    }
    const double dk = native_compiled_dk(setup, stem, Kuse.data(), n_usable, rec.values.data(),
                                         basis_of(rec_stage));
    detail::set_compiled_check(report, dk, n_usable);

    // analysis_main:1401-1452: the colour matrix of each of the paper's print
    // tables; a chart that cannot give one adds MATRIX_UNAVAILABLE.
    if (setup.density_route()) {
        for (const auto& table : colour_matrix_tables(setup)) {
            const std::string& key = table.first;
            const std::string& token = table.second;
            const std::string cube_name =
                setup.prefix() + "_" + token + "_DisplayP3.cube";
            std::error_code ec;
            std::string reason;
            if (!std::filesystem::is_regular_file(
                    std::filesystem::path(setup.engine_root()) / "builds" / "print" /
                        "DisplayP3" / cube_name, ec)) {
                reason = "no print table cube " + cube_name;
            } else {
                ColourMatrixRequest mreq;
                mreq.gamma = setup.gamma();
                if (setup.target_gamma() != setup.gamma()) {
                    mreq.target_gamma = setup.target_gamma();
                    mreq.has_target_gamma = true;
                }
                mreq.strength = 1.0;
                mreq.matrix = "own";
                mreq.table = key;
                mreq.light = model.pack().light;
                mreq.chart = input.frame_name;
                mreq.measured_D.assign(3 * kRows,
                                       std::numeric_limits<double>::quiet_NaN());
                for (std::size_t i = 0; i < 3 * kRows; ++i) {
                    mreq.measured_D[i] = measured.K[i] * setup.dmax();
                }
                mreq.usable = usable;
                bool compiled_ok = true;
                reason = colour_matrix_unavailable_reason(
                    setup, model.pack(), mreq, &compiled_ok,
                    cancel ? std::function<void()>(check_cancel) : nullptr);
                if (reason.empty() && !compiled_ok) report.exit_code = 3;
            }
            if (!reason.empty()) {
                FlagRow flag;
                flag.flag = "MATRIX_UNAVAILABLE";
                flag.where = token;
                flag.detail = reason;
                report.flags.push_back(std::move(flag));
            }
        }
    }
    return report;
}

ChartReport analyse_chart(const ChartInput& input, const ModelPack& model_pack,
                          const RouteSetup& setup, const std::string& engine_root,
                          std::size_t threads, const ProgressCallback& on_progress,
                          const std::function<bool()>& cancel) {
    const ChartModel model(model_pack, engine_root);
    return analyse_chart(input, model, setup, threads, on_progress, cancel);
}

}  // namespace scancore

namespace scancore {

void c41_master_k(const RouteSetup& setup, const double* T, std::size_t n, bool clip, double* out) {
    master_k(setup, T, n, clip, out);
}

void c41_chain_k(const RouteSetup& setup, const double* K, std::size_t n, const double* values,
                 RouteBasis basis, bool clip, double* out) {
    chain_k(setup, K, n, values, basis, clip, out);
}

C41StageExtras c41_stage_extras(const RouteSetup& setup, const double* Kfill,
                                const std::vector<double>& values, RouteBasis basis,
                                const std::vector<char>& usable, const double* Tm0,
                                const double* Tm0u) {
    const StageExtras e = stage_extras(setup, Kfill, values, basis, usable, Tm0, Tm0u);
    C41StageExtras out;
    out.rms_density = e.rms_density;
    out.rms_density_before = e.rms_density_before;
    out.n_outside = e.n_outside;
    return out;
}

int c41_target_outside(const double* Tm0u, const std::vector<char>& usable) {
    return target_outside(Tm0u, usable);
}

void c41_recommended_flags(const RouteSetup& setup, const double* Kfill, const double* T0,
                           const double* values, const RouteStage& rec_stage,
                           const std::string& rec_name, const std::vector<char>& usable,
                           const SensitivityBands& bands, std::vector<FlagRow>& flag_rows,
                           std::array<std::vector<std::string>, kRoutePatches>& flags_by_patch) {
    recommended_flags(setup, setup.stem(), Kfill, T0, values, rec_stage, rec_name, usable, bands,
                      flag_rows, flags_by_patch);
}

double c41_compiled_dk(const RouteSetup& setup, const double* K, std::size_t n,
                       const double* values, RouteBasis basis) {
    return native_compiled_dk(setup, setup.stem(), K, n, values, basis);
}

}  // namespace scancore
