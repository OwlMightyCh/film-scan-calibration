#include "scancore/ecn2.hpp"

#ifndef ACCELERATE_NEW_LAPACK
#define ACCELERATE_NEW_LAPACK
#endif
#ifndef ACCELERATE_LAPACK_ILP64
#define ACCELERATE_LAPACK_ILP64
#endif
#include <Accelerate/Accelerate.h>

#include <algorithm>
#include <cctype>
#include <charconv>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <limits>
#include <regex>
#include <stdexcept>
#include <utility>

#include "scancore/film.hpp"

namespace scancore {
namespace {

namespace fs = std::filesystem;

std::string fmt(const char* format, ...) {
    va_list ap;
    va_start(ap, format);
    char stack[1024];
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

std::string py_str_repr(const std::string& s) {
    const bool has_single = s.find('\'') != std::string::npos;
    const bool has_double = s.find('"') != std::string::npos;
    const char quote = (has_single && !has_double) ? '"' : '\'';
    std::string out(1, quote);
    for (char ch : s) {
        if (ch == quote) {
            out.push_back('\\');
            out.push_back(quote);
        } else if (ch == '\\') {
            out += "\\\\";
        } else if (ch == '\n') {
            out += "\\n";
        } else {
            out.push_back(ch);
        }
    }
    out.push_back(quote);
    return out;
}

double clip_d(double x, double lo, double hi) {
    if (x < lo) return lo;
    if (x > hi) return hi;
    return x;
}

double pow10_libm(double x) {
    static volatile double base = 10.0;
    return std::pow(static_cast<double>(base), x);
}

double scale_channel(int c) {
    static const double k[3] = {1.00, 0.92, 0.95};
    return (k[c] * 8000.0) / 65535.0;
}

// colour-science 0.4.7 XYZ_to_Lab / delta_E CIE 2000 (same as Residuals.cpp).
constexpr double kDeg2Rad = 0.017453292519943295;
constexpr double kRad2Deg = 57.29577951308232;
constexpr double kLabEps = 0.008856451679035631;
constexpr double kLabOneThird = 0.3333333333333333;
constexpr double kLabLinear = 7.787037037037037;
constexpr double kLabOffset = 0.13793103448275862;
constexpr double kPow25To7 = 6103515625.0;

double lab_f(double y, double yn) {
    const double r = y / yn;
    if (r > kLabEps) return std::pow(r, kLabOneThird);
    return kLabLinear * r + kLabOffset;
}

void xyz_to_lab(const double xyz[3], const double wp[3], double lab[3]) {
    const double fx = lab_f(xyz[0], wp[0]);
    const double fy = lab_f(xyz[1], wp[1]);
    const double fz = lab_f(xyz[2], wp[2]);
    lab[0] = 116.0 * fy - 16.0;
    lab[1] = 500.0 * (fx - fy);
    lab[2] = 200.0 * (fy - fz);
}

double hue_deg(double b, double a_p) {
    if (b == 0.0 && a_p == 0.0) return 0.0;
    const double d = std::atan2(b, a_p) * kRad2Deg;
    double r = std::fmod(d, 360.0);
    if (r == 0.0) r = 0.0;
    if (r < 0.0) r += 360.0;
    return r;
}

double delta_e_2000(const double lab1[3], const double lab2[3]) {
    const double L_1 = lab1[0], a_1 = lab1[1], b_1 = lab1[2];
    const double L_2 = lab2[0], a_2 = lab2[1], b_2 = lab2[2];
    const double C_1_ab = std::hypot(a_1, b_1);
    const double C_2_ab = std::hypot(a_2, b_2);
    const double C_bar_ab = (C_1_ab + C_2_ab) / 2.0;
    const double C_bar_ab_7 = std::pow(C_bar_ab, 7.0);
    const double G = 0.5 * (1.0 - std::sqrt(C_bar_ab_7 / (C_bar_ab_7 + kPow25To7)));
    const double a_p_1 = (1.0 + G) * a_1;
    const double a_p_2 = (1.0 + G) * a_2;
    const double C_p_1 = std::hypot(a_p_1, b_1);
    const double C_p_2 = std::hypot(a_p_2, b_2);
    const double h_p_1 = hue_deg(b_1, a_p_1);
    const double h_p_2 = hue_deg(b_2, a_p_2);
    const double delta_L_p = L_2 - L_1;
    const double delta_C_p = C_p_2 - C_p_1;
    const double h_p_2_s_1 = h_p_2 - h_p_1;
    const double C_p_1_m_2 = C_p_1 * C_p_2;
    double delta_h_p;
    if (C_p_1_m_2 == 0.0) delta_h_p = 0.0;
    else if (std::fabs(h_p_2_s_1) <= 180.0) delta_h_p = h_p_2_s_1;
    else if (h_p_2_s_1 > 180.0) delta_h_p = h_p_2_s_1 - 360.0;
    else if (h_p_2_s_1 < -180.0) delta_h_p = h_p_2_s_1 + 360.0;
    else delta_h_p = 0.0;
    const double delta_H_p = 2.0 * std::sqrt(C_p_1_m_2) * std::sin(kDeg2Rad * (delta_h_p / 2.0));
    const double L_bar_p = (L_1 + L_2) / 2.0;
    const double C_bar_p = (C_p_1 + C_p_2) / 2.0;
    const double a_h_p_1_s_2 = std::fabs(h_p_1 - h_p_2);
    const double h_p_1_a_2 = h_p_1 + h_p_2;
    double h_bar_p;
    if (C_p_1_m_2 == 0.0) h_bar_p = h_p_1_a_2;
    else if (a_h_p_1_s_2 <= 180.0) h_bar_p = h_p_1_a_2 / 2.0;
    else if (a_h_p_1_s_2 > 180.0 && h_p_1_a_2 < 360.0) h_bar_p = (h_p_1_a_2 + 360.0) / 2.0;
    else if (a_h_p_1_s_2 > 180.0 && h_p_1_a_2 >= 360.0) h_bar_p = (h_p_1_a_2 - 360.0) / 2.0;
    else h_bar_p = 0.0;
    double T = 1.0;
    T = T - 0.17 * std::cos(kDeg2Rad * (h_bar_p - 30.0));
    T = T + 0.24 * std::cos(kDeg2Rad * (2.0 * h_bar_p));
    T = T + 0.32 * std::cos(kDeg2Rad * (3.0 * h_bar_p + 6.0));
    T = T - 0.20 * std::cos(kDeg2Rad * (4.0 * h_bar_p - 63.0));
    const double q_theta = (h_bar_p - 275.0) / 25.0;
    const double delta_theta = 30.0 * std::exp(-(q_theta * q_theta));
    const double C_bar_p_7 = std::pow(C_bar_p, 7.0);
    const double R_C = 2.0 * std::sqrt(C_bar_p_7 / (C_bar_p_7 + kPow25To7));
    const double L_bar_p_2 = (L_bar_p - 50.0) * (L_bar_p - 50.0);
    const double S_L = 1.0 + ((0.015 * L_bar_p_2) / std::sqrt(20.0 + L_bar_p_2));
    const double S_C = 1.0 + 0.045 * C_bar_p;
    const double S_H = 1.0 + (0.015 * C_bar_p) * T;
    const double R_T = -std::sin(kDeg2Rad * (2.0 * delta_theta)) * R_C;
    const double q_L = delta_L_p / S_L;
    const double q_C = delta_C_p / S_C;
    const double q_H = delta_H_p / S_H;
    double sum = (q_L * q_L + q_C * q_C);
    sum = sum + q_H * q_H;
    sum = sum + (R_T * q_C) * q_H;
    return std::sqrt(sum);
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

std::string join_path(const std::string& root, const std::string& rel) {
    return (fs::path(root) / rel).lexically_normal().string();
}

std::string cube_sensor(const std::string& path) {
    std::ifstream in(path);
    if (!in) throw std::runtime_error("cannot open " + path);
    static const std::regex re(R"(^#\s*sensor:\s*(.+?)\s*$)");
    std::string line;
    while (std::getline(in, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (line.empty() || line[0] != '#') break;
        std::smatch m;
        if (std::regex_match(line, m, re)) return m[1].str();
    }
    throw RouteAbort("ABORT: " + fmt("%s carries no '# sensor:' header line",
                                      fs::path(path).filename().string().c_str()));
}

void invert3(const double a[3][3], double out[3][3]) {
    const double det = a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) -
                       a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0]) +
                       a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0]);
    out[0][0] = (a[1][1] * a[2][2] - a[1][2] * a[2][1]) / det;
    out[0][1] = (a[0][2] * a[2][1] - a[0][1] * a[2][2]) / det;
    out[0][2] = (a[0][1] * a[1][2] - a[0][2] * a[1][1]) / det;
    out[1][0] = (a[1][2] * a[2][0] - a[1][0] * a[2][2]) / det;
    out[1][1] = (a[0][0] * a[2][2] - a[0][2] * a[2][0]) / det;
    out[1][2] = (a[0][2] * a[1][0] - a[0][0] * a[1][2]) / det;
    out[2][0] = (a[1][0] * a[2][1] - a[1][1] * a[2][0]) / det;
    out[2][1] = (a[0][1] * a[2][0] - a[0][0] * a[2][1]) / det;
    out[2][2] = (a[0][0] * a[1][1] - a[0][1] * a[1][0]) / det;
}

std::vector<RouteStage> stages_ecn2(bool crosstalk) {
    const std::vector<std::string> trim = {"trimR", "trimG", "trimB"};
    const std::vector<std::string> diag = {"cRR", "cGG", "cBB"};
    const std::vector<std::string> offd = {"cRG", "cRB", "cGR", "cGB", "cBR", "cBG"};
    std::vector<std::string> tdiag = trim;
    tdiag.insert(tdiag.end(), diag.begin(), diag.end());
    std::vector<std::string> all = tdiag;
    all.insert(all.end(), offd.begin(), offd.end());
    std::vector<RouteStage> out = {
        RouteStage{"S0", {}, "none", "off", "no correction"},
        RouteStage{"S1", trim, "greys", "off",
                   "Trim R/G/B, greys 19-24 only (grey-patch frame model match)"},
        RouteStage{"S2", trim, "all", "off", "Trim R/G/B, all usable patches"},
    };
    if (crosstalk) {
        out.push_back(RouteStage{"S3", tdiag, "greys", "off",
                                 "EXPERIMENTAL: slopes + Trim R/G/B, greys 19-24 only (APD channel slopes)"});
        out.push_back(RouteStage{"S4", tdiag, "greys", "stock",
                                 "EXPERIMENTAL: slopes + Trim R/G/B, greys 19-24 only (dye-layer slopes)"});
        out.push_back(RouteStage{"S5", tdiag, "all", "off",
                                 "EXPERIMENTAL: slopes + Trim R/G/B, all usable patches"});
        out.push_back(RouteStage{"S6", tdiag, "all", "stock",
                                 "EXPERIMENTAL: slopes + Trim R/G/B, all usable patches"});
        out.push_back(RouteStage{"S7", all, "all", "off",
                                 "EXPERIMENTAL: nine sliders + Trim R/G/B, all usable patches"});
        out.push_back(RouteStage{"S8", all, "all", "stock",
                                 "EXPERIMENTAL: nine sliders + Trim R/G/B, all usable patches"});
    }
    return out;
}

}  // namespace

std::unique_ptr<Ecn2Route> Ecn2Route::load(const std::string& stock, const std::string& camera,
                                           std::optional<double> exposure, bool locus,
                                           bool crosstalk, const std::string& grey_lift,
                                           const std::string& pack_dir,
                                           const std::string& project_root) {
    static const char* kStocks[4] = {"50D", "250D", "200T", "500T"};
    bool known = false;
    for (const char* s : kStocks) known = known || stock == s;
    if (!known) {
        throw RouteAbort("ABORT: " + fmt("stock %s is not a key of v3_scene_engine.STOCKS",
                                          py_str_repr(stock).c_str()));
    }
    std::unique_ptr<Ecn2Route> route(new Ecn2Route());
    route->stock_ = stock;
    route->camera_ = camera;
    route->project_root_ = fs::absolute(fs::path(project_root)).lexically_normal().string();
    route->pl_dctl_ = join_path(route->project_root_, "dctl/output/Printer Lights ADX.dctl");
    route->xt_dctl_ = join_path(route->project_root_, "dctl/experimental/Density Crosstalk ADX16.dctl");
    route->cube_path_ = join_path(route->project_root_,
                                  "builds/" + camera + "/ecn2/Vision3 to ADX16.cube");
    route->pack_ = load_ecn2_pack(pack_dir);
    route->pack_.cube_path = route->cube_path_;
    route->locus_ = locus;
    route->crosstalk_ = crosstalk;

    if (!fs::is_regular_file(route->cube_path_)) {
        throw RouteAbort("ABORT: file not found: " + route->cube_path_);
    }
    if (!fs::is_regular_file(route->pl_dctl_)) {
        throw RouteAbort("ABORT: file not found: " + route->pl_dctl_);
    }
    route->pl_controls_ = ecn2_parse_controls(route->pl_dctl_);
    for (const Ecn2Control& c : route->pl_controls_) route->pl_names_.push_back(c.name);
    const std::string stock_id = "LS_VISION3_" + [&] {
        std::string u = stock;
        for (char& ch : u) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
        return u;
    }();
    auto find_pl = [&](const std::string& name) -> const Ecn2Control* {
        for (const Ecn2Control& c : route->pl_controls_) if (c.name == name) return &c;
        return nullptr;
    };
    const Ecn2Control* stock_ctl = find_pl("stock");
    if (stock_ctl == nullptr ||
        std::find(stock_ctl->ids.begin(), stock_ctl->ids.end(), stock_id) == stock_ctl->ids.end()) {
        throw RouteAbort("ABORT: " + fmt("Locus Stock %s absent from %s", stock_id.c_str(),
                                          fs::path(route->pl_dctl_).filename().string().c_str()));
    }
    const std::string pl_name = fs::path(route->pl_dctl_).filename().string();
    const Ecn2Control* exposure_ctl = find_pl("exposure");
    if (exposure_ctl == nullptr) {
        throw std::runtime_error("control exposure absent from " + pl_name);
    }
    const double exp_value = exposure.has_value() ? *exposure : exposure_ctl->default_value;
    if (!(exposure_ctl->min <= exp_value && exp_value <= exposure_ctl->max)) {
        throw RouteAbort("ABORT: " + fmt("--exposure %g lies outside the Exposure range %g..%g stops",
                                          exp_value, exposure_ctl->min, exposure_ctl->max));
    }
    if (std::fabs(std::nearbyint(exp_value / exposure_ctl->step) * exposure_ctl->step - exp_value) > 1e-9) {
        throw RouteAbort("ABORT: " + fmt("--exposure %g is not a multiple of the slider step %g",
                                          exp_value, exposure_ctl->step));
    }
    route->exposure_ = exp_value;
    const Ecn2Control* lift_ctl = find_pl("greylift");
    if (lift_ctl == nullptr) {
        throw std::runtime_error("control greylift absent from " + pl_name);
    }
    std::string lift_id;
    if (!grey_lift.empty()) {
        lift_id = grey_lift;
    } else {
        const long def = static_cast<long>(lift_ctl->default_value);
        if (def < 0 || static_cast<std::size_t>(def) >= lift_ctl->ids.size()) {
            throw std::runtime_error("greylift default out of range");
        }
        lift_id = lift_ctl->ids[static_cast<std::size_t>(def)];
    }
    if (std::find(lift_ctl->ids.begin(), lift_ctl->ids.end(), lift_id) == lift_ctl->ids.end()) {
        throw RouteAbort("ABORT: " + fmt("Grey Lift %s absent from %s", lift_id.c_str(), pl_name.c_str()));
    }
    route->grey_lift_ = lift_id;
    std::map<std::string, Ecn2StockTable> tables;
    try {
        tables = ecn2_parse_printer_lights(route->pl_dctl_);
    } catch (const std::invalid_argument& e) {
        throw RouteAbort("ABORT: " + fmt("Printer Lights ADX.dctl: %s", e.what()));
    }
    auto tit = tables.find(stock);
    if (tit == tables.end()) {
        throw RouteAbort("ABORT: Printer Lights ADX.dctl: missing stock table");
    }
    route->table_ = std::move(tit->second);
    if (route->locus_) {
        route->grey_ = route->table_.grey;
        route->lift_ = route->table_.lift.at(route->grey_lift_);
    } else {
        route->grey_ = {0.0, 0.0, 0.0};
        route->lift_ = 0.0;
    }
    (void)cube_sensor(route->cube_path_);
    try {
        route->cube_ = read_cube(route->cube_path_);
    } catch (const std::exception& e) {
        throw RouteAbort("ABORT: " + std::string(e.what()));
    }
    if (route->cube_.size < 2) throw std::runtime_error("ecn2 cube size below 2");

    if (crosstalk) {
        if (!fs::is_regular_file(route->xt_dctl_)) {
            throw RouteAbort("ABORT: " + fmt("the experimental crosstalk node needs %s, which this checkout does not carry",
                                              route->xt_dctl_.c_str()));
        }
        route->xt_controls_ = ecn2_parse_controls(route->xt_dctl_);
        for (const Ecn2Control& c : route->xt_controls_) route->xt_names_.push_back(c.name);
        auto xt_find = [&](const std::string& name) -> const Ecn2Control* {
            for (const Ecn2Control& c : route->xt_controls_) if (c.name == name) return &c;
            return nullptr;
        };
        for (const char* need : {"cRR", "cGG", "cBB", "cRG", "cRB", "cGR", "cGB", "cBR", "cBG",
                                 "hold", "layer", "stock"}) {
            if (xt_find(need) == nullptr) {
                throw RouteAbort("ABORT: " + fmt("control %s absent from %s", need,
                                                  fs::path(route->xt_dctl_).filename().string().c_str()));
            }
        }
        const std::string xt_id = "XS_VISION3_" + [&] {
            std::string u = stock;
            for (char& ch : u) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
            return u;
        }();
        const Ecn2Control* xstock = xt_find("stock");
        if (xstock == nullptr ||
            std::find(xstock->ids.begin(), xstock->ids.end(), xt_id) == xstock->ids.end()) {
            throw RouteAbort("ABORT: " + fmt("Stock %s absent from %s", xt_id.c_str(),
                                              fs::path(route->xt_dctl_).filename().string().c_str()));
        }
        try {
            std::map<std::string, Ecn2CrosstalkTable> xts = ecn2_parse_crosstalk(route->xt_dctl_);
            route->xp_ = xts.at(stock);
        } catch (const std::invalid_argument& e) {
            throw RouteAbort("ABORT: " + fmt("Density Crosstalk ADX16.dctl: %s", e.what()));
        } catch (const std::out_of_range&) {
            throw RouteAbort("ABORT: Density Crosstalk ADX16.dctl: missing stock table");
        }
        if (route->pack_.has_sn_inv) {
            for (int i = 0; i < 3; ++i)
                for (int j = 0; j < 3; ++j) route->sn_inv_[i][j] = route->pack_.sn_inv[i * 3 + j];
        } else {
            double sn[3][3];
            for (int i = 0; i < 3; ++i)
                for (int j = 0; j < 3; ++j) sn[i][j] = route->xp_.Sn[i][j];
            invert3(sn, route->sn_inv_);
        }
    }

    // Combined control table and proxies for the shared CalibRoute interface.
    route->all_controls_ = route->pl_controls_;
    if (crosstalk) {
        static const char* const order[9] = {"cRR", "cGG", "cBB", "cRG", "cRB", "cGR", "cGB",
                                             "cBR", "cBG"};
        for (const char* name : order) {
            for (const Ecn2Control& c : route->xt_controls_) {
                if (c.name == name) route->all_controls_.push_back(c);
            }
        }
    }
    for (const Ecn2Control& c : route->all_controls_) {
        RouteControl rc;
        rc.name = c.name;
        rc.label = c.label;
        rc.type = c.type;
        rc.default_value = c.default_value;
        if (c.kind == Ecn2Control::Kind::Slider) {
            rc.kind = RouteControl::Kind::Slider;
            rc.min = c.min;
            rc.max = c.max;
            rc.step = c.step;
        } else if (c.kind == Ecn2Control::Kind::CheckBox) {
            rc.kind = RouteControl::Kind::CheckBox;
        } else {
            rc.kind = RouteControl::Kind::ComboBox;
            rc.ids = c.ids;
            rc.labels = c.labels;
        }
        route->control_proxies_.push_back(std::move(rc));
    }
    if (crosstalk) {
        route->params_ = {"trimR", "trimG", "trimB", "cRR", "cGG", "cBB", "cRG", "cRB",
                          "cGR", "cGB", "cBR", "cBG"};
    } else {
        route->params_ = {"trimR", "trimG", "trimB"};
    }
    for (const std::string& n : route->params_) {
        const Ecn2Control* c = nullptr;
        for (const Ecn2Control& x : route->all_controls_) {
            if (x.name == n) { c = &x; break; }
        }
        if (c == nullptr) throw std::runtime_error("ecn2 route: parameter control missing: " + n);
        route->defaults_.push_back(c->default_value);
    }
    route->stages_ = stages_ecn2(crosstalk);
    return route;
}

const Ecn2Control& Ecn2Route::control_by_name(const std::string& name) const {
    for (const Ecn2Control& c : all_controls_) {
        if (c.name == name) return c;
    }
    throw std::out_of_range("ecn2 control not found: " + name);
}

const RouteControl& Ecn2Route::control(const std::string& name) const {
    for (std::size_t i = 0; i < all_controls_.size(); ++i) {
        if (all_controls_[i].name == name) return control_proxies_[i];
    }
    throw std::out_of_range("control not found: " + name);
}

RouteBound Ecn2Route::bound(const std::string& name) const {
    const Ecn2Control& c = control_by_name(name);
    if (c.kind != Ecn2Control::Kind::Slider) throw std::invalid_argument("control is not a slider: " + name);
    return RouteBound{c.min, c.max, c.step};
}

double Ecn2Route::round_value(const std::string& name, double v) const {
    const RouteBound b = bound(name);
    double q = std::nearbyint(v / b.step);
    if (q == 0.0) q = 0.0;
    const double t = q * b.step;
    const double clamped_lo = (t > b.min) ? t : b.min;
    const double clamped = (clamped_lo < b.max) ? clamped_lo : b.max;
    return std::rint(clamped * 1e6) / 1e6;
}

double Ecn2Route::menu_index_value(const std::string& control_name, const std::string& ident) const {
    const Ecn2Control& c = control_by_name(control_name);
    for (std::size_t i = 0; i < c.ids.size(); ++i) {
        if (c.ids[i] == ident) return static_cast<double>(i);
    }
    throw std::runtime_error("menu identifier " + ident + " absent from control " + control_name);
}

std::string Ecn2Route::menu_label_value(const std::string& control_name, const std::string& ident) const {
    const Ecn2Control& c = control_by_name(control_name);
    for (std::size_t i = 0; i < c.ids.size(); ++i) {
        if (c.ids[i] == ident && i < c.labels.size()) return c.labels[i];
    }
    throw std::runtime_error("menu identifier " + ident + " absent from control " + control_name);
}

std::string Ecn2Route::locus_label() const {
    if (locus_) {
        std::string u = stock_;
        for (char& ch : u) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
        return menu_label_value("stock", "LS_VISION3_" + u);
    }
    const Ecn2Control& c = control_by_name("stock");
    return c.labels.empty() ? std::string() : c.labels[0];
}

std::string Ecn2Route::fval(const std::string& name, double value) const {
    const Ecn2Control& c = control_by_name(name);
    return fval_from_control(c, value);
}

std::string Ecn2Route::xt_fval(const std::string& name, double value) const {
    for (const Ecn2Control& c : xt_controls_) {
        if (c.name == name) return fval_from_control(c, value);
    }
    throw std::out_of_range("ecn2 xt control not found: " + name);
}

std::string Ecn2Route::fval_from_control(const Ecn2Control& c, double value) {
    // colorchecker_calibration.py:941 fval.
    if (c.kind == Ecn2Control::Kind::ComboBox) {
        const long idx = static_cast<long>(value);
        if (idx < 0 || static_cast<std::size_t>(idx) >= c.labels.size()) {
            throw std::out_of_range("combo index out of range");
        }
        return c.labels[static_cast<std::size_t>(idx)];
    }
    if (c.kind == Ecn2Control::Kind::CheckBox) {
        return value != 0.0 ? "On" : "Off";
    }
    const int decimals = std::max(0, static_cast<int>(std::nearbyint(-std::log10(c.step))));
    char buf[64];
    std::snprintf(buf, sizeof buf, "%.*f", decimals, value);
    return buf;
}

double Ecn2Route::unenc_channel(double cv, int c) const {
    return (cv - kEcn2Cv0) / scale_channel(c);
}

void Ecn2Route::unenc_rows(const double* cv, std::size_t n, double* out) const {
    for (std::size_t i = 0; i < 3 * n; ++i) {
        const int c = static_cast<int>(i % 3);
        out[i] = (cv[i] - kEcn2Cv0) / scale_channel(c);
    }
}

void Ecn2Route::make_M(const double* C, bool layer, double* M) const {
    if (!layer) {
        for (int i = 0; i < 9; ++i) M[i] = C[i];
        return;
    }
    double t[9];
    const double Sn[9] = {xp_.Sn[0][0], xp_.Sn[0][1], xp_.Sn[0][2],
                          xp_.Sn[1][0], xp_.Sn[1][1], xp_.Sn[1][2],
                          xp_.Sn[2][0], xp_.Sn[2][1], xp_.Sn[2][2]};
    const double inv[9] = {sn_inv_[0][0], sn_inv_[0][1], sn_inv_[0][2],
                           sn_inv_[1][0], sn_inv_[1][1], sn_inv_[1][2],
                           sn_inv_[2][0], sn_inv_[2][1], sn_inv_[2][2]};
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, 3, 3, 3, 1.0, Sn, 3, C, 3, 0.0, t, 3);
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, 3, 3, 3, 1.0, t, 3, inv, 3, 0.0, M, 3);
}

void Ecn2Route::apply_xt_row(const double* cv, const double* C, bool layer, double* out) const {
    static const double eye[9] = {1, 0, 0, 0, 1, 0, 0, 0, 1};
    bool ident = true;
    for (int i = 0; i < 9; ++i) {
        if (C[i] != eye[i]) { ident = false; break; }
    }
    if (ident) {
        for (int c = 0; c < 3; ++c) out[c] = cv[c];
        return;
    }
    double M[9];
    make_M(C, layer, M);
    double u[3], Mu[3];
    for (int c = 0; c < 3; ++c) {
        u[c] = (cv[c] - kEcn2Cv0) / scale_channel(c) - xp_.P[static_cast<std::size_t>(c)];
    }
    for (int i = 0; i < 3; ++i) {
        const double* row = M + i * 3;
        Mu[i] = std::fma(row[2], u[2], row[0] * u[0]) + row[1] * u[1];
    }
    for (int c = 0; c < 3; ++c) {
        out[c] = cv[c] + (Mu[c] - u[c]) * scale_channel(c);
    }
}

void Ecn2Route::transform_row(const double* cv, const double* trims, double* out) const {
    // printer_lights_dctl.node(cv, stock, trims, 0.0, exposure + lift).
    const double ex = exposure_ + lift_;
    if (!locus_) {
        double d[3];
        bool any = false;
        for (int c = 0; c < 3; ++c) {
            d[c] = trims[c] + ex * 0.17;
            if (d[c] != 0.0) any = true;
        }
        for (int c = 0; c < 3; ++c) {
            out[c] = any ? cv[c] + d[c] * scale_channel(c) : cv[c];
        }
        return;
    }
    for (int c = 0; c < 3; ++c) {
        const Ecn2Series& ser = table_.series[static_cast<std::size_t>(c)];
        const double v = (cv[c] - kEcn2Cv0) / scale_channel(c);
        const double h = ecn2_chords(v, ser.density, ser.stops);
        const double u = (h + ex) + trims[c] / ser.slope;
        double t = 0.0;
        if (u != h) t = ecn2_chords(u, ser.stops, ser.density) - v;
        out[c] = cv[c] + (grey_[static_cast<std::size_t>(c)] + t) * scale_channel(c);
    }
}

void Ecn2Route::chain_cv_rows(const double* cv, std::size_t n, const double* trims,
                              bool per_row_trims, const double* xt_C, bool xt_layer,
                              double* out, RouteWorkspace& workspace) const {
    (void)workspace;
    if (n == 0) return;
    if (cv == nullptr || trims == nullptr || out == nullptr) throw std::invalid_argument("chain_cv is null");
    for (std::size_t i = 0; i < n; ++i) {
        double row[3];
        const double* src = cv + 3 * i;
        if (crosstalk_ && xt_C != nullptr) {
            apply_xt_row(src, xt_C, xt_layer, row);
        } else {
            row[0] = src[0]; row[1] = src[1]; row[2] = src[2];
        }
        const double* tr = per_row_trims ? trims + 3 * i : trims;
        transform_row(row, tr, out + 3 * i);
    }
}

void Ecn2Route::target_cv(const double* T, std::size_t n, double* out, RouteWorkspace& workspace) const {
    (void)workspace;
    const double zero[3] = {0.0, 0.0, 0.0};
    for (std::size_t i = 0; i < n; ++i) {
        const double* row = T + 3 * i;
        const bool ok = std::isfinite(row[0]) && std::isfinite(row[1]) && std::isfinite(row[2]);
        if (!ok) {
            for (int c = 0; c < 3; ++c) out[3 * i + static_cast<std::size_t>(c)] =
                std::numeric_limits<double>::quiet_NaN();
            continue;
        }
        transform_row(row, zero, out + 3 * i);
    }
}

void Ecn2Route::xt_transform_rows(const double* cv, std::size_t n, const double* C, bool layer,
                                    double* out) const {
    for (std::size_t i = 0; i < n; ++i) {
        apply_xt_row(cv + 3 * i, C, layer, out + 3 * i);
    }
}

void Ecn2Route::chain_for_values(const double* K, std::size_t n, const double* values,
                                 RouteBasis basis, bool /*clip*/, double* out,
                                 RouteWorkspace& workspace) const {
    (void)workspace;
    const double trims[3] = {values[0], values[1], values[2]};
    double C[9];
    const double* xt = nullptr;
    bool layer = false;
    if (crosstalk_) {
        static const int idx[9] = {3, 6, 7, 8, 4, 9, 10, 11, 5};
        for (int i = 0; i < 9; ++i) C[i] = values[idx[i]];
        xt = C;
        layer = basis == RouteBasis::Stock;
    }
    chain_cv_rows(K, n, trims, false, xt, layer, out, workspace);
}

void Ecn2Route::lab_rows_into(const double* cv, std::size_t n, RouteWorkspace& ws) const {
    if (n == 0) return;
    ws.ec_lab_.resize(3 * n);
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
    for (std::size_t r = 0; r < n; ++r) {
        const double* ap0 = c.data() + 3 * r;
        double t[3], xyz[3];
        for (int i = 0; i < 3; ++i) {
            t[i] = ((pack_.aces_rgb_to_xyz[static_cast<std::size_t>(i * 3 + 0)] * ap0[0] +
                     pack_.aces_rgb_to_xyz[static_cast<std::size_t>(i * 3 + 1)] * ap0[1]) +
                    pack_.aces_rgb_to_xyz[static_cast<std::size_t>(i * 3 + 2)] * ap0[2]);
        }
        for (int i = 0; i < 3; ++i) {
            xyz[i] = ((pack_.aces_cat_d65[static_cast<std::size_t>(i * 3 + 0)] * t[0] +
                       pack_.aces_cat_d65[static_cast<std::size_t>(i * 3 + 1)] * t[1]) +
                      pack_.aces_cat_d65[static_cast<std::size_t>(i * 3 + 2)] * t[2]);
        }
        xyz_to_lab(xyz, pack_.d65_wp.data(), ws.ec_lab_.data() + 3 * r);
    }
}

void Ecn2Route::lab_rows(const double* cv, std::size_t n, double* out) const {
    RouteWorkspace ws;
    ws.ec_lab_.resize(3 * n);
    lab_rows_into(cv, n, ws);
    std::memcpy(out, ws.ec_lab_.data(), sizeof(double) * 3 * n);
}

void Ecn2Route::stage_de(const double* K, const double* tlab, std::size_t rows_total,
                         const std::size_t* rows, std::size_t row_count, const double* values,
                         RouteBasis basis, double* out, RouteWorkspace& workspace) const {
    if (values == nullptr) throw std::invalid_argument("values is null");
    std::size_t count = rows_total;
    std::vector<double> ksel, tsel;
    if (rows != nullptr) {
        for (std::size_t i = 0; i < row_count; ++i) {
            if (rows[i] >= rows_total) throw std::out_of_range("row index out of range");
        }
        if (row_count == 0) return;
        ksel.resize(3 * row_count);
        tsel.resize(3 * row_count);
        for (std::size_t i = 0; i < row_count; ++i) {
            for (int c = 0; c < 3; ++c) {
                ksel[3 * i + static_cast<std::size_t>(c)] = K[3 * rows[i] + static_cast<std::size_t>(c)];
                tsel[3 * i + static_cast<std::size_t>(c)] = tlab[3 * rows[i] + static_cast<std::size_t>(c)];
            }
        }
        count = row_count;
    }
    if (count == 0) return;
    const double* kin = rows != nullptr ? ksel.data() : K;
    const double* tin = rows != nullptr ? tsel.data() : tlab;
    std::vector<double> cvout(3 * count);
    if (crosstalk_) {
        double C[9];
        static const int idx[9] = {3, 6, 7, 8, 4, 9, 10, 11, 5};
        for (int i = 0; i < 9; ++i) C[i] = values[idx[i]];
        chain_cv_rows(kin, count, values, false, C, basis == RouteBasis::Stock, cvout.data(), workspace);
    } else {
        chain_cv_rows(kin, count, values, false, nullptr, false, cvout.data(), workspace);
    }
    RouteWorkspace& ws = workspace;
    ws.ec_lab_.resize(3 * count);
    lab_rows_into(cvout.data(), count, ws);
    for (std::size_t r = 0; r < count; ++r) {
        out[r] = delta_e_2000(ws.ec_lab_.data() + 3 * r, tin + 3 * r);
    }
}

void Ecn2Route::target_lab(const double* T, double* out, RouteWorkspace& workspace) const {
    constexpr std::size_t kRows = 24;
    std::vector<double> finite_cv(3 * kRows);
    std::vector<std::size_t> slots(kRows, 0);
    std::vector<double> buf(3 * kRows);
    std::size_t count = 0;
    for (std::size_t p = 0; p < kRows; ++p) {
        const double* row = T + 3 * p;
        const bool ok = std::isfinite(row[0]) && std::isfinite(row[1]) && std::isfinite(row[2]);
        if (!ok) { slots[p] = kRows; continue; }
        slots[p] = count;
        target_cv(row, 1, buf.data(), workspace);
        for (int c = 0; c < 3; ++c) finite_cv[3 * count + static_cast<std::size_t>(c)] = buf[static_cast<std::size_t>(c)];
        ++count;
    }
    RouteWorkspace& ws = workspace;
    ws.ec_lab_.resize(3 * std::max<std::size_t>(count, 1));
    if (count > 0) {
        // chain_cv(T[ok], zero trims, xt=None) then lab rows; target_cv already applies it.
        lab_rows_into(finite_cv.data(), count, ws);
    }
    for (std::size_t p = 0; p < kRows; ++p) {
        if (slots[p] < count) {
            std::memcpy(out + 3 * p, ws.ec_lab_.data() + 3 * slots[p], 3 * sizeof(double));
        } else {
            for (int c = 0; c < 3; ++c) out[3 * p + static_cast<std::size_t>(c)] =
                std::numeric_limits<double>::quiet_NaN();
        }
    }
}

std::size_t Ecn2Route::slot_of(const std::string& name) const {
    for (std::size_t i = 0; i < params_.size(); ++i) if (params_[i] == name) return i;
    throw std::out_of_range("unknown parameter: " + name);
}

void Ecn2Route::batch_residuals(const double* K, const double* tlab, std::size_t n,
                                const double* P, std::size_t m, const std::vector<std::size_t>& slots,
                                RouteBasis basis, double* out, RouteWorkspace& workspace) const {
    if (m == 0 || n == 0) return;
    for (std::size_t s : slots) if (s >= params_.size()) throw std::out_of_range("parameter index");
    const std::size_t rows = m * n;
    std::vector<double> cvout(3 * rows);
    const std::size_t q = slots.size();
    const std::size_t nparam = params_.size();
    (void)nparam;
    for (std::size_t p = 0; p < m; ++p) {
        std::vector<double> V = defaults_;
        for (std::size_t j = 0; j < q; ++j) V[slots[j]] = P[p * q + j];
        double trims[3] = {V[0], V[1], V[2]};
        double C[9];
        bool ident = true;
        static const double eye[9] = {1, 0, 0, 0, 1, 0, 0, 0, 1};
        if (crosstalk_) {
            static const int idx[9] = {3, 6, 7, 8, 4, 9, 10, 11, 5};
            for (int i = 0; i < 9; ++i) { C[i] = V[idx[i]]; if (C[i] != eye[i]) ident = false; }
        } else {
            ident = true;
        }
        bool layer = basis == RouteBasis::Stock;
        for (std::size_t qi = 0; qi < n; ++qi) {
            const double* row = K + 3 * qi;
            double cv[3];
            if (crosstalk_ && !ident) apply_xt_row(row, C, layer, cv);
            else { cv[0] = row[0]; cv[1] = row[1]; cv[2] = row[2]; }
            transform_row(cv, trims, cvout.data() + 3 * (p * n + qi));
        }
    }
    RouteWorkspace& ws = workspace;
    ws.ec_lab_.resize(3 * rows);
    lab_rows_into(cvout.data(), rows, ws);
    for (std::size_t r = 0; r < rows; ++r) {
        out[r] = delta_e_2000(ws.ec_lab_.data() + 3 * r, tlab + 3 * (r % n));
    }
}

void Ecn2Route::batch_residuals(const double* K, const double* tlab, std::size_t n,
                                const double* P, std::size_t m, const std::vector<std::string>& names,
                                RouteBasis basis, double* out, RouteWorkspace& workspace) const {
    std::vector<std::size_t> slots;
    slots.reserve(names.size());
    for (const std::string& name : names) slots.push_back(slot_of(name));
    batch_residuals(K, tlab, n, P, m, slots, basis, out, workspace);
}

Ecn2Route::MeasureResult Ecn2Route::measure(const double* D) const {
    MeasureResult out;
    out.kin.resize(3 * 24);
    out.K.assign(3 * 24, std::numeric_limits<double>::quiet_NaN());
    out.clipped.assign(24, 0);
    std::vector<double> ok_pts;
    std::vector<std::size_t> ok_rows;
    for (std::size_t p = 0; p < 24; ++p) {
        bool ok = true, any_clip = false;
        for (int c = 0; c < 3; ++c) {
            const double raw = D[3 * p + static_cast<std::size_t>(c)] / kEcn2Dmax;
            const double k = clip_d(raw, 0.0, 1.0) + 0.0;  // np.clip gives +0.0 for -0.0
            out.kin[3 * p + static_cast<std::size_t>(c)] = k;
            if (!std::isfinite(k)) ok = false;
            if (raw <= 0.0 || raw >= 1.0) any_clip = true;
        }
        out.clipped[p] = (ok && any_clip) ? 1 : 0;
        if (ok) {
            ok_rows.push_back(p);
            for (int c = 0; c < 3; ++c) ok_pts.push_back(out.kin[3 * p + static_cast<std::size_t>(c)]);
        }
    }
    if (!ok_rows.empty()) {
        std::vector<double> sampled(3 * ok_rows.size());
        tetralerp_unit(cube_, ok_pts.data(), ok_rows.size(), sampled.data());
        for (std::size_t i = 0; i < ok_rows.size(); ++i) {
            const std::size_t p = ok_rows[i];
            for (int c = 0; c < 3; ++c) out.K[3 * p + static_cast<std::size_t>(c)] = sampled[3 * i + static_cast<std::size_t>(c)];
        }
    }
    return out;
}

void Ecn2Route::orientation_check(const double* K) const {
    double g[6];
    for (int i = 0; i < 6; ++i) g[i] = (K[(18 + i) * 3 + 1] - kEcn2Cv0) / scale_channel(1);
    bool ok = true;
    for (int i = 0; i < 6; ++i) if (!std::isfinite(g[i])) ok = false;
    for (int i = 1; i < 6; ++i) if (!(g[i] < g[i - 1])) ok = false;
    if (ok) return;
    std::string list = "[";
    for (int i = 0; i < 6; ++i) {
        if (i > 0) list += ", ";
        const double rounded = std::rint(g[i] * 1000.0) / 1000.0;
        list += py_float_repr(rounded);
    }
    list += "]";
    throw RouteAbort("ABORT: " + fmt("corners in the wrong order: green APD of patches 19..24 is %s, not strictly decreasing",
                                      list.c_str()));
}

double Ecn2Route::n5_anchor(const double* K) const {
    return (K[21 * 3 + 1] - kEcn2Cv0) / scale_channel(1);
}

void Ecn2Route::stage_extras(const double* Kfill, const double* values, RouteBasis basis,
                             const std::vector<char>& usable, const double* ref,
                             double& rms_density) const {
    double trims[3] = {values[0], values[1], values[2]};
    double C[9];
    const double* xt = nullptr;
    if (crosstalk_) {
        static const int idx[9] = {3, 6, 7, 8, 4, 9, 10, 11, 5};
        for (int i = 0; i < 9; ++i) C[i] = values[idx[i]];
        xt = C;
    }
    RouteWorkspace ws;
    std::vector<double> kc(3 * 24);
    chain_cv_rows(Kfill, 24, trims, false, xt, basis == RouteBasis::Stock, kc.data(), ws);
    std::vector<double> ucv(3 * 24), uref(3 * 24);
    unenc_rows(kc.data(), 24, ucv.data());
    unenc_rows(ref, 24, uref.data());
    double sum = 0.0;
    std::size_t count = 0;
    for (std::size_t p = 0; p < 24; ++p) {
        if (!usable[p]) continue;
        for (int c = 0; c < 3; ++c) {
            const double d = ucv[3 * p + static_cast<std::size_t>(c)] - uref[3 * p + static_cast<std::size_t>(c)];
            sum += d * d;
            ++count;
        }
    }
    rms_density = count > 0 ? std::sqrt(sum / static_cast<double>(count))
                            : std::numeric_limits<double>::quiet_NaN();
}

std::map<std::string, double> Ecn2Route::xt_values(const double* values, RouteBasis basis) const {
    // route_ecn2.py:626 xt_values: the nine sliders, hold 0, layer, stock.
    std::map<std::string, double> out;
    const char* names[9] = {"cRR", "cRG", "cRB", "cGG", "cGR", "cGB", "cBB", "cBR", "cBG"};
    for (const char* n : names) out[n] = values[slot_of(n)];
    out["hold"] = 0.0;
    out["layer"] = basis == RouteBasis::Stock ? 1.0 : 0.0;
    std::string xt_id = "XS_VISION3_" + [&] {
        std::string u = stock_;
        for (char& ch : u) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
        return u;
    }();
    for (const Ecn2Control& c : xt_controls_) {
        if (c.name == "stock") {
            for (std::size_t i = 0; i < c.ids.size(); ++i) {
                if (c.ids[i] == xt_id) { out["stock"] = static_cast<double>(i); break; }
            }
        }
    }
    return out;
}

}  // namespace scancore
