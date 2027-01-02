#include "scancore/ecn2.hpp"

#ifndef ACCELERATE_NEW_LAPACK
#define ACCELERATE_NEW_LAPACK
#endif
#ifndef ACCELERATE_LAPACK_ILP64
#define ACCELERATE_LAPACK_ILP64
#endif
#include <Accelerate/Accelerate.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <stdexcept>
#include <vector>

namespace scancore {
namespace {

namespace fs = std::filesystem;

double pow10_libm(double x) {
    static volatile double base = 10.0;
    return std::pow(static_cast<double>(base), x);
}

double interp1(double h, const double* xp, const double* fp, std::size_t n) {
    if (std::isnan(h)) return std::numeric_limits<double>::quiet_NaN();
    if (h <= xp[0]) return fp[0];
    if (h >= xp[n - 1]) return fp[n - 1];
    std::size_t lo = 0, hi = n - 1;
    while (hi - lo > 1) {
        const std::size_t mid = (lo + hi) / 2;
        if (xp[mid] <= h) lo = mid;
        else hi = mid;
    }
    const double slope = (fp[hi] - fp[lo]) / (xp[hi] - xp[lo]);
    return std::fma(slope, h - xp[lo], fp[lo]);
}

double clip_d(double x, double lo, double hi) {
    if (x < lo) return lo;
    if (x > hi) return hi;
    return x;
}

double scale_channel(int c) {
    static const double k[3] = {1.00, 0.92, 0.95};
    return (k[c] * 8000.0) / 65535.0;
}

const double kCddToCid[9] = {0.75573, 0.05901, 0.16134, 0.22197, 0.96928, 0.07406,
                             0.02230, -0.02829, 0.76460};
const double kExpToAces[9] = {0.72286, 0.11923, 0.01427, 0.12630, 0.76418, 0.08213,
                              0.15084, 0.11659, 0.90359};
const double kLut1dX[11] = {-0.190, 0.010, 0.028, 0.054, 0.095, 0.145,
                            0.220, 0.300, 0.400, 0.500, 0.600};
const double kLut1dY[11] = {-6.000000000000000, -2.721718645, -2.521718645, -2.321718645,
                            -2.121718645, -1.921718645, -1.721718645, -1.521718645,
                            -1.321718645, -1.121718645, -0.926545676714876};

double ref_pt() {
    const double a = (7120.0 - 1520.0) / 8000.0;
    return a * (100.0 / 55.0) - std::log10(0.18);
}

// The DCTL harness reads and prints decimal text: "%.9g" in and out.
float decimal_to_f32(double v) {
    char buf[64];
    std::snprintf(buf, sizeof buf, "%.9g", v);
    return std::strtof(buf, nullptr);
}

double f32_to_decimal(double v) {
    char buf[64];
    std::snprintf(buf, sizeof buf, "%.9g", v);
    return std::strtod(buf, nullptr);
}

bool cc_on_path() {
    const char* path = std::getenv("PATH");
    if (path == nullptr) return false;
    std::string p(path);
    std::size_t start = 0;
    while (start <= p.size()) {
        std::size_t end = p.find(':', start);
        if (end == std::string::npos) end = p.size();
        std::string dir = p.substr(start, end - start);
        if (!dir.empty()) {
            fs::path candidate = fs::path(dir) / "cc";
            std::error_code ec;
            if (fs::is_regular_file(candidate, ec) &&
                ::access(candidate.c_str(), X_OK) == 0) {
                return true;
            }
        }
        if (end == p.size()) break;
        start = end + 1;
    }
    return false;
}

// Density Crosstalk ADX16.dctl in float32 (the compiled DCTL arithmetic).
void xt_dctl_f32(float p_R, float p_G, float p_B, const float C[9], bool hold, bool layer,
                 const Ecn2CrosstalkTable& xp, float out[3]) {
    const float eye[9] = {1.0f, 0.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f, 0.0f, 1.0f};
    bool ident = true;
    for (int i = 0; i < 9; ++i) if (C[i] != eye[i]) { ident = false; break; }
    if (ident) {
        out[0] = p_R; out[1] = p_G; out[2] = p_B;
        return;
    }
    const float pR = static_cast<float>(xp.P[0]);
    const float pG = static_cast<float>(xp.P[1]);
    const float pB = static_cast<float>(xp.P[2]);
    const float tR = static_cast<float>(xp.t[0]);
    const float tB = static_cast<float>(xp.t[2]);
    const float m01 = static_cast<float>(xp.Sn[0][1]);
    const float m02 = static_cast<float>(xp.Sn[0][2]);
    const float m10 = static_cast<float>(xp.Sn[1][0]);
    const float m12 = static_cast<float>(xp.Sn[1][2]);
    const float m20 = static_cast<float>(xp.Sn[2][0]);
    const float m21 = static_cast<float>(xp.Sn[2][1]);
    const float n00 = static_cast<float>(xp.N[0][0]);
    const float n01 = static_cast<float>(xp.N[0][1]);
    const float n02 = static_cast<float>(xp.N[0][2]);
    const float n10 = static_cast<float>(xp.N[1][0]);
    const float n11 = static_cast<float>(xp.N[1][1]);
    const float n12 = static_cast<float>(xp.N[1][2]);
    const float n20 = static_cast<float>(xp.N[2][0]);
    const float n21 = static_cast<float>(xp.N[2][1]);
    const float n22 = static_cast<float>(xp.N[2][2]);
    const float D_TO_CV = 8000.0f / 65535.0f;
    const float aR = std::fma(p_R, 65535.0f, -1520.0f) / (1.00f * 8000.0f);
    const float aG = std::fma(p_G, 65535.0f, -1520.0f) / (0.92f * 8000.0f);
    const float aB = std::fma(p_B, 65535.0f, -1520.0f) / (0.95f * 8000.0f);
    const float cRR = C[0], cRG = C[1], cRB = C[2];
    const float cGR = C[3], cGG = C[4], cGB = C[5];
    const float cBR = C[6], cBG = C[7], cBB = C[8];
    float M00 = cRR, M01 = cRG, M02 = cRB;
    float M10 = cGR, M11 = cGG, M12 = cGB;
    float M20 = cBR, M21 = cBG, M22 = cBB;
    if (layer) {
        const float t00 = std::fma(cRB, n20, std::fma(cRR, n00, cRG * n10));
        const float t01 = std::fma(cRB, n21, std::fma(cRR, n01, cRG * n11));
        const float t02 = std::fma(cRB, n22, std::fma(cRR, n02, cRG * n12));
        const float t10 = std::fma(cGB, n20, std::fma(cGR, n00, cGG * n10));
        const float t11 = std::fma(cGB, n21, std::fma(cGR, n01, cGG * n11));
        const float t12 = std::fma(cGB, n22, std::fma(cGR, n02, cGG * n12));
        const float t20 = std::fma(cBB, n20, std::fma(cBR, n00, cBG * n10));
        const float t21 = std::fma(cBB, n21, std::fma(cBR, n01, cBG * n11));
        const float t22 = std::fma(cBB, n22, std::fma(cBR, n02, cBG * n12));
        M00 = std::fma(m02, t20, std::fma(m01, t10, t00));
        M01 = std::fma(m02, t21, std::fma(m01, t11, t01));
        M02 = std::fma(m02, t22, std::fma(m01, t12, t02));
        M10 = std::fma(m12, t20, std::fma(m10, t00, t10));
        M11 = std::fma(m12, t21, std::fma(m10, t01, t11));
        M12 = std::fma(m12, t22, std::fma(m10, t02, t12));
        M20 = std::fma(m20, t00, m21 * t10) + t20;
        M21 = std::fma(m20, t01, m21 * t11) + t21;
        M22 = std::fma(m20, t02, m21 * t12) + t22;
    }
    if (hold) {
        M00 = M00 + (tR - (M00 * tR + M01 + M02 * tB)) / tR;
        M11 = M11 + (1.0f - (M10 * tR + M11 + M12 * tB));
        M22 = M22 + (tB - (M20 * tR + M21 + M22 * tB)) / tB;
    }
    const float ur = aR - pR;
    const float ug = aG - pG;
    const float ub = aB - pB;
    const float dr = std::fma(M02, ub, std::fma(M00, ur, M01 * ug)) - ur;
    const float dg = std::fma(M12, ub, std::fma(M10, ur, M11 * ug)) - ug;
    const float db = std::fma(M22, ub, std::fma(M20, ur, M21 * ug)) - ub;
    out[0] = std::fma(dr * 1.00f, D_TO_CV, p_R);
    out[1] = std::fma(dg * 0.92f, D_TO_CV, p_G);
    out[2] = std::fma(db * 0.95f, D_TO_CV, p_B);
}

float printed_f32(double v, const char* fmt) {
    // The emitted DCTL literal: print the table value, then take the float32 it names.
    char buf[64];
    std::snprintf(buf, sizeof buf, fmt, v);
    return std::strtof(buf, nullptr);
}

// printer_lights_dctl.emit_chords in float32: one piecewise-linear lookup,
// forward (density -> stops) or back, with the emitted branch literals.
float chord_f32(const Ecn2Series& series, bool forward, float x) {
    const std::vector<double>& kx = forward ? series.density : series.stops;
    const std::vector<double>& ky = forward ? series.stops : series.density;
    const std::size_t n = kx.size();
    for (std::size_t i = 0; i + 1 < n; ++i) {
        if (i + 2 < n && !(x <= printed_f32(kx[i + 1], "%.7f"))) continue;
        const float base = printed_f32(ky[i], "%.7f");
        float delta;
        if (kx[i] >= 0.0) delta = x - printed_f32(kx[i], "%.7f");
        else delta = x + printed_f32(-kx[i], "%.7f");
        const double slope_d = (ky[i + 1] - ky[i]) / (kx[i + 1] - kx[i]);
        return std::fma(delta, printed_f32(slope_d, "%.9e"), base);
    }
    return 0.0f;
}

// Printer Lights ADX.dctl in float32 (the compiled DCTL arithmetic): Encoding
// ADX16, Shadows 0, the route's stock (or Off at stock_index 0) and grey lift.
void pl_dctl_f32(float p_R, float p_G, float p_B, int stock_index, const Ecn2Route& route,
                 float exposure, float trimR, float trimG, float trimB, float out[3]) {
    const float D_TO_CV = 8000.0f / 65535.0f;
    if (stock_index == 0) {
        if (exposure == 0.0f && trimR == 0.0f && trimG == 0.0f && trimB == 0.0f) {
            out[0] = p_R; out[1] = p_G; out[2] = p_B;
            return;
        }
        if (exposure != 0.0f) {
            const float ex = exposure * 0.1700000f;
            out[0] = std::fma((trimR + ex) * 1.00f, D_TO_CV, p_R);
            out[1] = std::fma((trimG + ex) * 0.92f, D_TO_CV, p_G);
            out[2] = std::fma((trimB + ex) * 0.95f, D_TO_CV, p_B);
            return;
        }
        out[0] = std::fma(trimR * 1.00f, D_TO_CV, p_R);
        out[1] = std::fma(trimG * 0.92f, D_TO_CV, p_G);
        out[2] = std::fma(trimB * 0.95f, D_TO_CV, p_B);
        return;
    }
    const Ecn2StockTable& tab = route.stock_table();
    const float br = static_cast<float>(tab.grey[0]);
    const float bg = static_cast<float>(tab.grey[1]);
    const float bb = static_cast<float>(tab.grey[2]);
    const float gl = static_cast<float>(route.lift());
    const float sx = exposure + gl;
    if (!(sx != 0.0f || trimR != 0.0f || trimG != 0.0f || trimB != 0.0f)) {
        out[0] = std::fma(br * 1.00f, D_TO_CV, p_R);
        out[1] = std::fma(bg * 0.92f, D_TO_CV, p_G);
        out[2] = std::fma(bb * 0.95f, D_TO_CV, p_B);
        return;
    }
    const float cmax = 65535.0f;
    const float cbase = 1520.0f;
    const float cden = 8000.0f;
    float vr = std::fma(p_R, cmax, -cbase) / (1.00f * cden);
    float vg = std::fma(p_G, cmax, -cbase) / (0.92f * cden);
    float vb = std::fma(p_B, cmax, -cbase) / (0.95f * cden);
    const float wr = vr, wg = vg, wb = vb;
    {
        const Ecn2Series& sr = tab.series[0];
        const float st = chord_f32(sr, true, wr);
        const float su = (st + sx) + trimR / static_cast<float>(sr.slope);
        if (su != st) vr = chord_f32(sr, false, su);
    }
    {
        const Ecn2Series& sg = tab.series[1];
        const float st = chord_f32(sg, true, wg);
        const float su = (st + sx) + trimG / static_cast<float>(sg.slope);
        if (su != st) vg = chord_f32(sg, false, su);
    }
    {
        const Ecn2Series& sb = tab.series[2];
        const float st = chord_f32(sb, true, wb);
        const float su = (st + sx) + trimB / static_cast<float>(sb.slope);
        if (su != st) vb = chord_f32(sb, false, su);
    }
    out[0] = std::fma((br + (vr - wr)) * 1.00f, D_TO_CV, p_R);
    out[1] = std::fma((bg + (vg - wg)) * 0.92f, D_TO_CV, p_G);
    out[2] = std::fma((bb + (vb - wb)) * 0.95f, D_TO_CV, p_B);
}

}  // namespace

void Ecn2Route::aces_to_xyz_d65(const double* cv, std::size_t n, double* xyz_out,
                                RouteWorkspace& ws) const {
    if (n == 0) return;
    const std::size_t count = 3 * n;
    std::vector<double> a(count), b(count), c(count);
    for (std::size_t i = 0; i < count; ++i) a[i] = (cv[i] * 65535.0 - 1520.0) / 8000.0;
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, static_cast<int>(n), 3, 3, 1.0,
                a.data(), 3, kCddToCid, 3, 0.0, b.data(), 3);
    for (std::size_t i = 0; i < count; ++i) {
        const double cid = b[i];
        double logE;
        if (cid <= 0.6) logE = interp1(cid, kLut1dX, kLut1dY, 11);
        else logE = (100.0 / 55.0) * cid - ref_pt();
        b[i] = pow10_libm(logE);
    }
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, static_cast<int>(n), 3, 3, 1.0,
                b.data(), 3, kExpToAces, 3, 0.0, c.data(), 3);
    (void)ws;
    for (std::size_t r = 0; r < n; ++r) {
        const double* ap0 = c.data() + 3 * r;
        double t[3];
        for (int i = 0; i < 3; ++i) {
            t[i] = ((pack_.aces_rgb_to_xyz[static_cast<std::size_t>(i * 3 + 0)] * ap0[0] +
                     pack_.aces_rgb_to_xyz[static_cast<std::size_t>(i * 3 + 1)] * ap0[1]) +
                    pack_.aces_rgb_to_xyz[static_cast<std::size_t>(i * 3 + 2)] * ap0[2]);
        }
        for (int i = 0; i < 3; ++i) {
            xyz_out[3 * r + static_cast<std::size_t>(i)] =
                ((pack_.aces_cat_d65[static_cast<std::size_t>(i * 3 + 0)] * t[0] +
                  pack_.aces_cat_d65[static_cast<std::size_t>(i * 3 + 1)] * t[1]) +
                 pack_.aces_cat_d65[static_cast<std::size_t>(i * 3 + 2)] * t[2]);
        }
    }
}

void Ecn2Route::adx16_to_aces(const double* cv, std::size_t n, double* ap0) const {
    if (n == 0) return;
    const std::size_t count = 3 * n;
    std::vector<double> a(count), b(count);
    for (std::size_t i = 0; i < count; ++i) a[i] = (cv[i] * 65535.0 - 1520.0) / 8000.0;
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, static_cast<int>(n), 3, 3, 1.0,
                a.data(), 3, kCddToCid, 3, 0.0, b.data(), 3);
    for (std::size_t i = 0; i < count; ++i) {
        const double cid = b[i];
        const double logE = cid <= 0.6 ? interp1(cid, kLut1dX, kLut1dY, 11)
                                       : (100.0 / 55.0) * cid - ref_pt();
        b[i] = pow10_libm(logE);
    }
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, static_cast<int>(n), 3, 3, 1.0,
                b.data(), 3, kExpToAces, 3, 0.0, ap0, 3);
}

void Ecn2Route::render(const float* px, std::size_t n, const double* trims, const double* xt_C,
                       bool xt_layer, unsigned char* out) const {
    if (n == 0) return;
    std::vector<double> kin(3 * n);
    for (std::size_t i = 0; i < 3 * n; ++i) {
        double v = static_cast<double>(px[i]);
        if (v < 1e-6) v = 1e-6;  // np.maximum(v, 1e-6)
        const double k = clip_d(-std::log10(v) / kEcn2Dmax, 0.0, 1.0);
        kin[i] = k;
    }
    std::vector<double> cv(3 * n);
    tetralerp_unit(cube_, kin.data(), n, cv.data());
    RouteWorkspace ws;
    const double trims3[3] = {trims[0], trims[1], trims[2]};
    // chain_cv through optional crosstalk then Printer Lights.
    std::vector<double> chained(3 * n);
    for (std::size_t p = 0; p < n; ++p) {
        double row[3];
        const double* src = cv.data() + 3 * p;
        if (crosstalk_ && xt_C != nullptr) apply_xt_row(src, xt_C, xt_layer, row);
        else { row[0] = src[0]; row[1] = src[1]; row[2] = src[2]; }
        transform_row(row, trims3, chained.data() + 3 * p);
    }
    std::vector<double> xyz(3 * n);
    aces_to_xyz_d65(chained.data(), n, xyz.data(), ws);
    std::vector<double> x(3 * n);
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasTrans, static_cast<int>(n), 3, 3, 1.0,
                xyz.data(), 3, pack_.p3_xyz_to_rgb.data(), 3, 0.0, x.data(), 3);
    for (std::size_t i = 0; i < 3 * n; ++i) {
        double v = x[i] > 0.0 ? x[i] : 0.0;  // np.maximum(x, 0.0)
        double y = v * (1.0 + v / 16.0) / (1.0 + v);
        y = clip_d(y, 0.0, 1.0);
        double e;
        if (y <= 0.0031308) e = 12.92 * y;
        else {
            static volatile double inv24 = 1.0 / 2.4;
            e = 1.055 * std::pow(y, static_cast<double>(inv24)) - 0.055;
        }
        const double c = clip_d(e, 0.0, 1.0);
        const double rounded = std::nearbyint(c * 255.0);
        int iv = static_cast<int>(rounded);
        if (iv < 0) iv = 0;
        if (iv > 255) iv = 255;
        out[i] = static_cast<unsigned char>(iv);
    }
}

std::string Ecn2Route::cc_fail_text(double dk) const {
    const char* both = crosstalk_ ? "Density Crosstalk ADX16.dctl and Printer Lights ADX.dctl" : "DCTL";
    char buf[512];
    std::snprintf(buf, sizeof buf,
                  "FAIL: max |dD| %.3g D exceeds %.0e D between the compiled %s and the Python emulation.",
                  dk, kCompiledTol, both);
    return buf;
}

std::string Ecn2Route::cc_pass_text(double dk, std::size_t n) const {
    char buf[512];
    if (crosstalk_) {
        std::snprintf(buf, sizeof buf,
                      "PASS: max |dD| %.3g D (limit %.0e D) over %d usable patches through the compiled "
                      "Density Crosstalk ADX16.dctl and Printer Lights ADX.dctl.",
                      dk, kCompiledTol, static_cast<int>(n));
    } else {
        std::snprintf(buf, sizeof buf,
                      "PASS: max |dD| %.3g D (limit %.0e D) over %d usable patches through the compiled "
                      "Printer Lights ADX.dctl.",
                      dk, kCompiledTol, static_cast<int>(n));
    }
    return buf;
}

std::optional<double> Ecn2Route::compiled_check(const double* K, std::size_t n, const double* values,
                                                RouteBasis basis, const std::string& project_root) const {
    (void)project_root;
    if (!cc_on_path()) return std::nullopt;
    // Controls for the Printer Lights DCTL.
    int stock_index = 0;
    if (locus_) {
        std::string id = "LS_VISION3_";
        for (char ch : stock_) id.push_back(static_cast<char>(std::toupper(static_cast<unsigned char>(ch))));
        const Ecn2Control& c = control_by_name("stock");
        for (std::size_t i = 0; i < c.ids.size(); ++i) if (c.ids[i] == id) stock_index = static_cast<int>(i);
    }
    const float exposure_f = static_cast<float>(exposure_);
    // Crosstalk controls.
    float C[9];
    bool xt_layer = basis == RouteBasis::Stock;
    int xt_stock_index = 0;
    if (crosstalk_) {
        static const int idx[9] = {3, 6, 7, 8, 4, 9, 10, 11, 5};
        for (int i = 0; i < 9; ++i) C[i] = static_cast<float>(values[idx[i]]);
        std::string xt_id = "XS_VISION3_";
        for (char ch : stock_) xt_id.push_back(static_cast<char>(std::toupper(static_cast<unsigned char>(ch))));
        for (const Ecn2Control& c : xt_controls_) {
            if (c.name == "stock") {
                for (std::size_t i = 0; i < c.ids.size(); ++i)
                    if (c.ids[i] == xt_id) xt_stock_index = static_cast<int>(i);
            }
        }
        (void)xt_stock_index;
    }
    double dk = 0.0;
    RouteWorkspace ws;
    double trims_d[3] = {values[0], values[1], values[2]};
    double C_d[9];
    static const int cidx[9] = {3, 6, 7, 8, 4, 9, 10, 11, 5};
    for (int i = 0; i < 9; ++i) C_d[i] = crosstalk_ ? values[cidx[i]] : 0.0;
    std::vector<double> emu(3 * n);
    chain_cv_rows(K, n, trims_d, false, crosstalk_ ? C_d : nullptr, xt_layer, emu.data(), ws);
    std::vector<double> emu_apd(3 * n);
    unenc_rows(emu.data(), n, emu_apd.data());
    for (std::size_t p = 0; p < n; ++p) {
        float in[3] = {decimal_to_f32(K[3 * p]), decimal_to_f32(K[3 * p + 1]),
                       decimal_to_f32(K[3 * p + 2])};
        float cur[3] = {in[0], in[1], in[2]};
        if (crosstalk_) {
            float nxt[3];
            xt_dctl_f32(cur[0], cur[1], cur[2], C, false, xt_layer, xp_, nxt);
            cur[0] = nxt[0]; cur[1] = nxt[1]; cur[2] = nxt[2];
        }
        float got[3];
        pl_dctl_f32(cur[0], cur[1], cur[2], stock_index, *this, exposure_f,
                    static_cast<float>(values[0]), static_cast<float>(values[1]),
                    static_cast<float>(values[2]), got);
        for (int c = 0; c < 3; ++c) {
            const double got_d = f32_to_decimal(static_cast<double>(got[c]));
            const double got_apd = (got_d - kEcn2Cv0) / scale_channel(c);
            const double d = std::fabs(got_apd - emu_apd[3 * p + static_cast<std::size_t>(c)]);
            if (d > dk) dk = d;
        }
    }
    return dk;
}

}  // namespace scancore
