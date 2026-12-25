#include "scancore/residuals.hpp"

#include <Accelerate/Accelerate.h>
#include <CommonCrypto/CommonDigest.h>

#include <algorithm>
#include <cctype>
#include <charconv>
#include <climits>
#include <cmath>
#include <cstdio>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <limits>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

#include "scancore/roll.hpp"

namespace scancore {
namespace {

namespace fs = std::filesystem;

// colour-science 0.4.7 XYZ_to_Lab and delta_E CIE 2000 constants:
// colorchecker_calibration.py:203 (colour.delta_E) and locus_follow_dctl.py:302
// (lf.lab).
constexpr double kDeg2Rad = 0.017453292519943295;   // pi / 180
constexpr double kRad2Deg = 57.29577951308232;      // 180 / pi
constexpr double kLabEps = 0.008856451679035631;    // (24 / 116) ** 3
constexpr double kLabOneThird = 0.3333333333333333; // 1 / 3
constexpr double kLabLinear = 7.787037037037037;    // 841 / 108
constexpr double kLabOffset = 0.13793103448275862;  // 16 / 116
constexpr double kPow25To7 = 6103515625.0;          // 25 ** 7

inline double clip_d(double x, double lo, double hi) {
    // np.clip leaves NaN as NaN.
    if (x < lo) return lo;
    if (x > hi) return hi;
    return x;
}

// intermediate_lightness_function_CIE1976.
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

// np.where(logical_and(b == 0, a_p == 0), 0, np.degrees(np.arctan2(b, a_p)) % 360)
double hue_deg(double b, double a_p) {
    if (b == 0.0 && a_p == 0.0) return 0.0;
    const double d = std::atan2(b, a_p) * kRad2Deg;
    double r = std::fmod(d, 360.0);
    if (r == 0.0) r = 0.0;  // np.remainder(-0.0, 360) is +0.0
    if (r < 0.0) r += 360.0;
    return r;
}

// colour.difference.delta_E_CIE2000.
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
    else delta_h_p = 0.0;  // np.select default (NaN hue difference)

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
    else h_bar_p = 0.0;  // np.select default (NaN hue)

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

// np.interp on sorted knots (linear interpolation, endpoints clamped, FMA as
// numpy's compiled kernel).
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

// Python repr(float), used by orientation_check's np.round(...).tolist().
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

void ensure_size(std::vector<double>& v, std::size_t n) {
    if (v.size() < n) v.resize(n);
}

// ---- manifest parsing -------------------------------------------------

std::string read_text_file(const fs::path& path) {
    std::ifstream in(path, std::ios::binary);
    if (!in) throw std::runtime_error("calib pack: cannot open " + path.string());
    return std::string((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
}

std::string sha256_hex(const std::string& data) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.data(), static_cast<CC_LONG>(data.size()), digest);
    char hex[CC_SHA256_DIGEST_LENGTH * 2 + 1];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; ++i) {
        std::snprintf(hex + i * 2, 3, "%02x", digest[i]);
    }
    return std::string(hex, CC_SHA256_DIGEST_LENGTH * 2);
}

std::string sha256_file(const fs::path& path) {
    std::ifstream in(path, std::ios::binary);
    if (!in) throw std::runtime_error("calib pack: cannot open " + path.string());
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    std::vector<unsigned char> buffer(1 << 16);
    for (;;) {
        in.read(reinterpret_cast<char*>(buffer.data()), static_cast<std::streamsize>(buffer.size()));
        const std::streamsize got = in.gcount();
        if (got > 0) CC_SHA256_Update(&ctx, buffer.data(), static_cast<CC_LONG>(got));
        if (got < static_cast<std::streamsize>(buffer.size())) {
            if (in.bad()) throw std::runtime_error("calib pack: cannot read " + path.string());
            break;
        }
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    char hex[CC_SHA256_DIGEST_LENGTH * 2 + 1];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; ++i) {
        std::snprintf(hex + i * 2, 3, "%02x", digest[i]);
    }
    return std::string(hex, CC_SHA256_DIGEST_LENGTH * 2);
}

const JsonValue& member(const JsonValue& object, const char* key) {
    const JsonValue* value = object.find(key);
    if (value == nullptr) {
        throw std::runtime_error(std::string("calib pack: manifest missing field ") + key);
    }
    return *value;
}

double json_number(const JsonValue& v, const char* what) {
    if (v.kind == JsonValue::Kind::Int) return static_cast<double>(v.integer);
    if (v.kind == JsonValue::Kind::Double) return v.number;
    throw std::runtime_error(std::string("calib pack: ") + what + " is not a number");
}

std::int64_t json_int(const JsonValue& v, const char* what) {
    if (v.kind == JsonValue::Kind::Int) return v.integer;
    throw std::runtime_error(std::string("calib pack: ") + what + " is not an integer");
}

std::string json_string(const JsonValue& v, const char* what) {
    if (v.kind != JsonValue::Kind::String) {
        throw std::runtime_error(std::string("calib pack: ") + what + " is not a string");
    }
    return v.string;
}

std::string require_sha256(const JsonValue& entry, const std::string& what) {
    const JsonValue* node = entry.find("sha256");
    if (node == nullptr) {
        throw std::runtime_error("calib pack: " + what + " sha256 missing");
    }
    return json_string(*node, "sha256");
}

bool json_bool(const JsonValue& v, const char* what) {
    if (v.kind != JsonValue::Kind::Bool) {
        throw std::runtime_error(std::string("calib pack: ") + what + " is not a boolean");
    }
    return v.boolean;
}

std::vector<std::string> json_string_list(const JsonValue& v, const char* what) {
    if (v.kind != JsonValue::Kind::Array) {
        throw std::runtime_error(std::string("calib pack: ") + what + " is not an array");
    }
    std::vector<std::string> out;
    out.reserve(v.array.size());
    for (const JsonValue& item : v.array) out.push_back(json_string(item, what));
    return out;
}

std::vector<double> load_array(const JsonValue& manifest, const fs::path& folder,
                               const std::string& name,
                               const std::vector<std::size_t>& shape) {
    const JsonValue& arrays = member(manifest, "arrays");
    if (arrays.kind != JsonValue::Kind::Array) {
        throw std::runtime_error("calib pack: arrays is not an array");
    }
    for (const JsonValue& entry : arrays.array) {
        const JsonValue* entry_name = entry.find("name");
        if (entry_name == nullptr || entry_name->kind != JsonValue::Kind::String ||
            entry_name->string != name) {
            continue;
        }
        const std::string dtype = json_string(member(entry, "dtype"), "array dtype");
        if (dtype != "<f8") {
            throw std::runtime_error("calib pack: array " + name + " dtype is " + dtype);
        }
        const JsonValue& shape_value = member(entry, "shape");
        if (shape_value.kind != JsonValue::Kind::Array ||
            shape_value.array.size() != shape.size()) {
            throw std::runtime_error("calib pack: array " + name + " shape");
        }
        std::size_t count = 1;
        for (std::size_t i = 0; i < shape.size(); ++i) {
            const std::size_t dim =
                static_cast<std::size_t>(json_int(shape_value.array[i], "array shape"));
            if (dim != shape[i]) {
                throw std::runtime_error("calib pack: array " + name + " shape");
            }
            count *= dim;
        }
        const std::string file = json_string(member(entry, "file"), "array file");
        const std::string expected_sha = require_sha256(entry, "array " + name);
        const std::string raw = read_text_file(folder / file);
        if (raw.size() != count * sizeof(double)) {
            throw std::runtime_error("calib pack: array " + name + " size");
        }
        if (sha256_hex(raw) != expected_sha) {
            throw std::runtime_error("calib pack: array " + name + " sha256 mismatch");
        }
        std::vector<double> out(count);
        if (count > 0) std::memcpy(out.data(), raw.data(), raw.size());
        return out;
    }
    throw std::runtime_error("calib pack: manifest lacks array " + name);
}

void load_matrix3(const std::vector<double>& src, std::array<double, 9>& dst) {
    for (std::size_t i = 0; i < 9; ++i) dst[i] = src[i];
}

void load_vector3(const std::vector<double>& src, std::array<double, 3>& dst) {
    for (std::size_t i = 0; i < 3; ++i) dst[i] = src[i];
}

void curve_s_ext(const RouteSetup& setup, double x, double out[3]) {
    const int kind = setup.curve_kind();
    if (kind == 2) {
        const std::vector<double>& f = setup.line_f();
        const double kmid = setup.curve_kmid();
        out[0] = kmid + (x - kmid) * f[0];
        out[1] = kmid + (x - kmid) * f[1];
        out[2] = kmid + (x - kmid) * f[2];
    } else {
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
}

// locus_follow_dctl.py:251 lf.transform for one k row with clip=False
// (route_c41.py:535 chain_k clip=False and master_k clip=False).
void transform_row_raw(const RouteSetup& setup, const double* kin, const double* trim,
                       double* out) {
    const double gamma = setup.gamma();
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
        for (int c = 0; c < 3; ++c) pre[c] = (pivot + (kin[c] - pivot) * gamma) + gain;
    } else {
        const double g = kin[1];
        const double gout = (pivot + gamma * (g - pivot)) + gain;
        double s_out[3];
        double s_in[3];
        curve_s_ext(setup, gout, s_out);
        curve_s_ext(setup, g, s_in);
        for (int c = 0; c < 3; ++c) pre[c] = s_out[c] + gamma * (kin[c] - s_in[c]);
    }
    for (int c = 0; c < 3; ++c) out[c] = pre[c] + trim[c];
}

}  // namespace

// ---- RouteWorkspace ---------------------------------------------------

void RouteWorkspace::reserve(std::size_t m, std::size_t n) {
    const std::size_t rows = m * n;
    kout_.reserve(3 * rows);
    kclip_.reserve(3 * rows);
    rgb_.reserve(3 * rows);
    lin_.reserve(3 * rows);
    xyz_.reserve(3 * rows);
    lab_.reserve(3 * rows);
    ksel_.reserve(3 * n);
    tsel_.reserve(3 * n);
    din_.reserve(3 * n);
    n2a_tmp_.reserve(3 * n);
    slots_.reserve(64);
}

// ---- RouteSetup load --------------------------------------------------

RouteSetup RouteSetup::load(const std::string& pack_dir, const std::string& engine_root) {
    const fs::path pack(pack_dir);
    const fs::path root(engine_root);
    const JsonValue manifest = parse_json(read_text_file(pack / "manifest.json"));
    if (manifest.kind != JsonValue::Kind::Object) {
        throw std::runtime_error("calib pack: manifest is not an object");
    }
    const std::string format = json_string(member(manifest, "format"), "format");
    if (format != "filmscan.calib.setup") {
        throw std::runtime_error("calib pack: unknown format " + format);
    }
    if (json_int(member(manifest, "version"), "version") != kPackVersion) {
        throw std::runtime_error("calib pack: unsupported version");
    }

    RouteSetup setup;
    const JsonValue& inputs = member(manifest, "inputs");
    setup.stock_ = json_string(member(inputs, "stock"), "stock");
    setup.sensor_ = json_string(member(inputs, "sensor"), "sensor");
    setup.paper_ = json_string(member(inputs, "paper"), "paper");
    setup.locus_ = json_bool(member(inputs, "locus"), "locus");
    if (const JsonValue* route = manifest.find("route")) {
        if (route->kind == JsonValue::Kind::Object) {
            if (const JsonValue* stem = route->find("stem")) {
                if (stem->kind == JsonValue::Kind::String) setup.stem_ = stem->string;
            }
        }
    }

    const JsonValue& scalars = member(manifest, "scalars");
    setup.pivot_ = json_number(member(scalars, "pivot"), "pivot");
    setup.dmax_ = json_number(member(scalars, "dmax"), "dmax");
    setup.n5_ = static_cast<int>(json_int(member(scalars, "n5"), "n5"));
    setup.gamma_ = json_number(member(scalars, "gamma"), "gamma");
    setup.gain_ = json_number(member(scalars, "gain"), "gain");
    const int curve_kind = static_cast<int>(json_int(member(scalars, "curve_kind"), "curve_kind"));
    const int curve_nknots =
        static_cast<int>(json_int(member(scalars, "curve_nknots"), "curve_nknots"));
    setup.curve_kmid_ = json_number(member(scalars, "curve_kmid"), "curve_kmid");
    if (setup.n5_ < 0 || setup.n5_ >= static_cast<int>(kRoutePatches)) {
        throw std::runtime_error("calib pack: n5 out of range");
    }
    if (!(setup.dmax_ > 0.0)) throw std::runtime_error("calib pack: dmax");
    if (curve_kind != 0 && curve_kind != 1 && curve_kind != 2) {
        throw std::runtime_error("calib pack: curve_kind");
    }
    setup.curve_kind_ = curve_kind;
    setup.pack_curve_kind_ = curve_kind;

    setup.params_ = json_string_list(member(manifest, "params"), "params");
    if (setup.params_.size() != 12) {
        throw std::invalid_argument("unsupported parameter layout");
    }
    auto param_index = [&setup](const std::string& name) -> std::size_t {
        for (std::size_t i = 0; i < setup.params_.size(); ++i) {
            if (setup.params_[i] == name) return i;
        }
        return setup.params_.size();
    };
    // Route.batch_residuals row order: (cRR,cRG,cRB), (cGR,cGG,cGB), (cBR,cBG,cBB).
    static const char* const kMatrixNames[9] = {
        "cRR", "cRG", "cRB", "cGR", "cGG", "cGB", "cBR", "cBG", "cBB"};
    bool seen[12] = {false};
    for (std::size_t i = 0; i < 9; ++i) {
        const std::size_t idx = param_index(kMatrixNames[i]);
        if (idx >= setup.params_.size() || seen[idx]) {
            throw std::invalid_argument("unsupported parameter layout");
        }
        seen[idx] = true;
        setup.mat_idx_[i] = idx;
    }
    const std::vector<std::string> trims = json_string_list(member(manifest, "trim"), "trim");
    if (trims.size() != 3) throw std::invalid_argument("unsupported parameter layout");
    for (std::size_t i = 0; i < 3; ++i) {
        const std::size_t idx = param_index(trims[i]);
        if (idx >= setup.params_.size() || seen[idx]) {
            throw std::invalid_argument("unsupported parameter layout");
        }
        seen[idx] = true;
        setup.trim_idx_[i] = idx;
    }
    for (std::size_t i = 0; i < 12; ++i) {
        if (!seen[i]) throw std::invalid_argument("unsupported parameter layout");
    }

    setup.defaults_ = load_array(manifest, pack, "defaults", {setup.params_.size()});
    const std::vector<double> sn = load_array(manifest, pack, "basis_sn", {3, 3});
    const std::vector<double> nmat = load_array(manifest, pack, "basis_n", {3, 3});
    const std::vector<double> rgb = load_array(manifest, pack, "rgb_matrix", {3, 3});
    const std::vector<double> wp = load_array(manifest, pack, "wp_xyz", {3});
    load_matrix3(sn, setup.basis_sn_);
    load_matrix3(nmat, setup.basis_n_);
    load_matrix3(rgb, setup.rgb_matrix_);
    load_vector3(wp, setup.wp_xyz_);

    if (curve_kind == 1) {
        if (curve_nknots < 2) throw std::runtime_error("calib pack: curve knot count");
        const std::size_t nk = static_cast<std::size_t>(curve_nknots);
        setup.curve_g_ = load_array(manifest, pack, "curve_g", {nk});
        setup.curve_R_ = load_array(manifest, pack, "curve_r", {nk});
        setup.curve_B_ = load_array(manifest, pack, "curve_b", {nk});
        for (std::size_t i = 1; i < nk; ++i) {
            if (!(setup.curve_g_[i] > setup.curve_g_[i - 1])) {
                throw std::runtime_error("calib pack: curve_g is not increasing");
            }
        }
    } else if (curve_kind == 2) {
        setup.line_f_ = load_array(manifest, pack, "line_f", {3});
    }

    const JsonValue& stages = member(manifest, "stages");
    if (stages.kind != JsonValue::Kind::Array) {
        throw std::runtime_error("calib pack: stages is not an array");
    }
    for (const JsonValue& item : stages.array) {
        RouteStage stage;
        stage.name = json_string(member(item, "name"), "stage name");
        stage.params = json_string_list(member(item, "params"), "stage params");
        stage.fit = json_string(member(item, "fit"), "stage fit");
        stage.basis = json_string(member(item, "basis"), "stage basis");
        stage.text = json_string(member(item, "text"), "stage text");
        setup.chart_stages_.push_back(std::move(stage));
    }
    setup.stages_ = setup.chart_stages_;
    // route_c41.py:55 GREY_STAGE and :66 SLOPE_WARNING in the optional greys
    // object; a pack without it still loads for chart runs.
    if (const JsonValue* greys = manifest.find("greys")) {
        if (greys->kind != JsonValue::Kind::Object) {
            throw std::runtime_error("calib pack: greys is not an object");
        }
        RouteStage stage;
        stage.name = json_string(member(*greys, "name"), "grey stage name");
        stage.params = json_string_list(member(*greys, "params"), "grey stage params");
        stage.fit = json_string(member(*greys, "fit"), "grey stage fit");
        stage.basis = json_string(member(*greys, "basis"), "grey stage basis");
        stage.text = json_string(member(*greys, "text"), "grey stage text");
        const JsonValue& patches = member(*greys, "patches");
        if (patches.kind != JsonValue::Kind::Array) {
            throw std::runtime_error("calib pack: greys patches is not an array");
        }
        for (const JsonValue& item : patches.array) {
            const long long p = json_int(item, "grey patch index");
            if (p < 0 || p >= static_cast<long long>(kRoutePatches)) {
                throw std::runtime_error("calib pack: grey patch index out of range");
            }
            stage.patches.push_back(static_cast<std::size_t>(p));
        }
        if (const JsonValue* objective = greys->find("objective")) {
            stage.objective = json_string(*objective, "grey stage objective");
        }
        setup.greys_stage_ = std::move(stage);
        setup.has_greys_ = true;
        setup.slope_warning_ = json_string(member(*greys, "slope_warning"), "slope_warning");
    }

    const JsonValue& controls = member(manifest, "controls");
    if (controls.kind != JsonValue::Kind::Array) {
        throw std::runtime_error("calib pack: controls is not an array");
    }
    for (const JsonValue& item : controls.array) {
        RouteControl control;
        control.file = json_string(member(item, "file"), "control file");
        control.name = json_string(member(item, "name"), "control name");
        control.label = json_string(member(item, "label"), "control label");
        control.type = json_string(member(item, "type"), "control type");
        control.default_value =
            json_number(member(item, "default"), "control default");
        if (control.type == "DCTLUI_SLIDER_FLOAT") {
            control.kind = RouteControl::Kind::Slider;
            control.min = json_number(member(item, "min"), "control min");
            control.max = json_number(member(item, "max"), "control max");
            control.step = json_number(member(item, "step"), "control step");
        } else if (control.type == "DCTLUI_CHECK_BOX") {
            control.kind = RouteControl::Kind::CheckBox;
        } else if (control.type == "DCTLUI_COMBO_BOX") {
            control.kind = RouteControl::Kind::ComboBox;
            control.ids = json_string_list(member(item, "ids"), "control ids");
            control.labels = json_string_list(member(item, "labels"), "control labels");
        } else {
            throw std::runtime_error("calib pack: unknown control type " + control.type);
        }
        setup.controls_.push_back(std::move(control));
    }

    auto cube_from = [&manifest, &root](const char* key) -> Cube {
        const JsonValue& cubes = member(manifest, "cubes");
        const JsonValue& entry = member(cubes, key);
        const std::string rel = json_string(member(entry, "path"), "cube path");
        const fs::path path = fs::path(rel);
        if (path.is_absolute()) throw std::runtime_error("calib pack: cube path must be relative");
        const fs::path full = root / path;
        std::error_code ec;
        const auto bytes = fs::file_size(full, ec);
        if (ec) throw std::runtime_error("calib pack: cannot open cube " + full.string());
        if (const JsonValue* expected = entry.find("bytes")) {
            if (static_cast<std::uint64_t>(json_int(*expected, "cube bytes")) != bytes) {
                throw std::runtime_error("calib pack: cube size mismatch " + full.string());
            }
        }
        const std::string expected_sha = require_sha256(entry, std::string("cube ") + key);
        if (sha256_file(full) != expected_sha) {
            throw std::runtime_error(std::string("calib pack: cube ") + key +
                                     " sha256 mismatch " + full.string());
        }
        return read_cube(full.string());
    };
    setup.sm_cube_ = cube_from("status_m");
    setup.print_cube_ = cube_from("print");
    setup.print_path_ = json_string(member(member(member(manifest, "cubes"), "print"), "path"), "cube path");
    if (setup.sm_cube_.size < 2 || setup.print_cube_.size < 2) {
        throw std::runtime_error("calib pack: cube size below 2");
    }
    // The optional Minilab object: the stock's plain minilab cube, the
    // viewing targets (count from the manifest) and the margin. A pack
    // without it still loads.
    if (const JsonValue* minilab = manifest.find("minilab")) {
        if (minilab->kind != JsonValue::Kind::Object) {
            throw std::runtime_error("calib pack: minilab is not an object");
        }
        const JsonValue& entry = member(*minilab, "cube");
        const std::string rel = json_string(member(entry, "path"), "minilab cube path");
        const fs::path path = fs::path(rel);
        if (path.is_absolute()) throw std::runtime_error("calib pack: cube path must be relative");
        const fs::path full = root / path;
        std::error_code ec;
        const auto bytes = fs::file_size(full, ec);
        if (ec) throw std::runtime_error("calib pack: cannot open cube " + full.string());
        if (const JsonValue* expected = entry.find("bytes")) {
            if (static_cast<std::uint64_t>(json_int(*expected, "minilab cube bytes")) != bytes) {
                throw std::runtime_error("calib pack: cube size mismatch " + full.string());
            }
        }
        const std::string expected_sha = require_sha256(entry, "minilab cube");
        if (sha256_file(full) != expected_sha) {
            throw std::runtime_error("calib pack: cube minilab sha256 mismatch " + full.string());
        }
        setup.minilab_cube_ = read_cube(full.string());
        if (setup.minilab_cube_.size < 2) {
            throw std::runtime_error("calib pack: cube size below 2");
        }
        setup.minilab_cube_path_ = rel;
        setup.minilab_targets_ = json_string_list(member(*minilab, "targets"), "minilab targets");
        if (setup.minilab_targets_.empty()) {
            throw std::runtime_error("calib pack: minilab targets");
        }
        setup.minilab_margin_ = json_number(member(*minilab, "margin"), "minilab margin");
        setup.minilab_target_lab_ = load_array(
            manifest, pack, "minilab_target_lab",
            {setup.minilab_targets_.size(), kRoutePatches, 3});
        setup.has_minilab_ = true;
    }
    // The optional SP-3000 table of the minilab option: a second cube name
    // with the targets, margin and target Lab of the minilab object. Its
    // cube is read on first use. A pack without it still loads.
    if (const JsonValue* sp3000 = manifest.find("minilab_sp3000")) {
        if (sp3000->kind != JsonValue::Kind::Object) {
            throw std::runtime_error("calib pack: minilab_sp3000 is not an object");
        }
        const JsonValue& entry = member(*sp3000, "cube");
        const std::string rel = json_string(member(entry, "path"), "minilab_sp3000 cube path");
        const fs::path path = fs::path(rel);
        if (path.is_absolute()) throw std::runtime_error("calib pack: cube path must be relative");
        setup.minilab_sp3000_cube_path_ = rel;
        setup.minilab_sp3000_cube_full_ = (root / path).string();
        setup.minilab_sp3000_cube_sha256_ = require_sha256(entry, "minilab_sp3000 cube");
        if (const JsonValue* expected = entry.find("bytes")) {
            const std::int64_t bytes = json_int(*expected, "minilab_sp3000 cube bytes");
            if (bytes < 0) throw std::runtime_error("calib pack: minilab_sp3000 cube bytes");
            setup.minilab_sp3000_cube_bytes_ = static_cast<std::uint64_t>(bytes);
            setup.minilab_sp3000_has_bytes_ = true;
        }
        setup.has_minilab_sp3000_ = true;
    }
    return setup;
}

const Cube& RouteSetup::minilab_sp3000_cube() const {
    if (!has_minilab_sp3000_) {
        throw std::runtime_error("calib pack: pack has no minilab_sp3000 object");
    }
    if (!minilab_sp3000_loaded_) {
        std::error_code ec;
        const auto bytes = fs::file_size(minilab_sp3000_cube_full_, ec);
        if (ec) throw std::runtime_error("calib pack: cannot open cube " + minilab_sp3000_cube_full_);
        if (minilab_sp3000_has_bytes_ &&
            static_cast<std::uint64_t>(bytes) != minilab_sp3000_cube_bytes_) {
            throw std::runtime_error("calib pack: cube size mismatch " + minilab_sp3000_cube_full_);
        }
        if (sha256_file(minilab_sp3000_cube_full_) != minilab_sp3000_cube_sha256_) {
            throw std::runtime_error("calib pack: cube minilab_sp3000 sha256 mismatch " +
                                     minilab_sp3000_cube_full_);
        }
        minilab_sp3000_cube_ = read_cube(minilab_sp3000_cube_full_);
        if (minilab_sp3000_cube_.size < 2) {
            throw std::runtime_error("calib pack: cube size below 2");
        }
        minilab_sp3000_loaded_ = true;
    }
    return minilab_sp3000_cube_;
}

void RouteSetup::set_method(const std::string& method) {
    // route_c41.py:164 Setup.__init__: METHODS = ("chart", "greys").
    if (method == "chart") {
        stages_ = chart_stages_;
        method_ = "chart";
        return;
    }
    if (method == "greys") {
        if (!has_greys_) throw std::runtime_error("calib pack: no greys method");
        if (chart_stages_.empty()) throw std::runtime_error("calib pack: no stages");
        stages_.clear();
        stages_.push_back(chart_stages_[0]);
        stages_.push_back(greys_stage_);
        method_ = "greys";
        return;
    }
    throw std::invalid_argument("unknown method '" + method + "' (chart, greys)");
}

void RouteSetup::use_paper(const std::string& paper, const std::string& engine_root) {
    if (paper.empty() || paper == paper_) return;
    const std::string tail = "_" + paper_ + "_DisplayP3.cube";
    if (print_path_.size() < tail.size() ||
        print_path_.compare(print_path_.size() - tail.size(), tail.size(), tail) != 0) {
        throw std::runtime_error("calib pack: unexpected print cube name " + print_path_);
    }
    const std::string relative = print_path_.substr(0, print_path_.size() - tail.size()) + "_" +
                                 paper + "_DisplayP3.cube";
    const fs::path full = fs::path(engine_root) / relative;
    std::error_code ec;
    if (!fs::is_regular_file(full, ec)) {
        throw std::runtime_error("calib pack: cannot open cube " + full.string());
    }
    print_cube_ = read_cube(full.string());
    if (print_cube_.size < 2) throw std::runtime_error("calib pack: cube size below 2");
    print_path_ = relative;
    paper_ = paper;
}

// ---- controls ---------------------------------------------------------

const RouteControl* RouteSetup::find_control(const std::string& name) const {
    for (const RouteControl& control : controls_) {
        if (control.name == name) return &control;
    }
    return nullptr;
}

const RouteControl& RouteSetup::control(const std::string& name) const {
    const RouteControl* found = find_control(name);
    if (found == nullptr) throw std::out_of_range("control not found: " + name);
    return *found;
}

RouteBound RouteSetup::bound(const std::string& name) const {
    const RouteControl& c = control(name);
    if (c.kind != RouteControl::Kind::Slider) {
        throw std::invalid_argument("control is not a slider: " + name);
    }
    return RouteBound{c.min, c.max, c.step};
}

RouteBound RouteSetup::bound(std::size_t param_index) const {
    if (param_index >= params_.size()) throw std::out_of_range("parameter index");
    return bound(params_[param_index]);
}

double RouteSetup::bracket_limit(const std::string& name) const {
    // route_c41.py:189 Setup.bracket_limit: 0.02 D, k units divided by DMAX.
    const bool trim = name == "gainR" || name == "gainG" || name == "gainB";
    return trim ? 0.02 / dmax_ : 0.02;
}

std::string RouteSetup::stage_desc(const RouteStage& stage) const {
    // route_c41.py:226 stage_desc: "<text> (<basis label>)".
    const RouteControl& c = control("basis");
    std::string label;
    if (stage.basis != "stock") {
        label = c.labels.empty() ? std::string() : c.labels[0];
    } else {
        std::string ident = "LB_";
        for (char ch : stem_) {
            ident.push_back(static_cast<char>(std::toupper(static_cast<unsigned char>(ch))));
        }
        for (std::size_t i = 0; i < c.ids.size(); ++i) {
            if (c.ids[i] == ident) {
                if (i < c.labels.size()) label = c.labels[i];
                break;
            }
        }
        if (label.empty()) {
            throw std::runtime_error("layer basis " + ident + " absent from the basis control");
        }
    }
    return stage.text + " (" + label + ")";
}

void RouteSetup::configure_options(bool locus, double gamma, double gain) {
    locus_ = locus;
    gamma_ = gamma;
    gain_ = gain;
    curve_kind_ = locus ? pack_curve_kind_ : 0;
}

double RouteSetup::round_value(const std::string& name, double v) const {
    const RouteBound b = bound(name);
    // route_c41.py:193 Setup.round_value:
    // round(float(min(max(round(v / step) * step, lo), hi)), 6)
    double q = std::nearbyint(v / b.step);
    if (q == 0.0) q = 0.0;  // Python round() returns an int, so zero is +0.0
    const double t = q * b.step;
    const double clamped_lo = (t > b.min) ? t : b.min;
    const double clamped = (clamped_lo < b.max) ? clamped_lo : b.max;
    return std::rint(clamped * 1e6) / 1e6;
}

double RouteSetup::round_value(std::size_t param_index, double v) const {
    if (param_index >= params_.size()) throw std::out_of_range("parameter index");
    return round_value(params_[param_index], v);
}

// ---- transforms -------------------------------------------------------

void RouteSetup::transform_row(const double* kin, const double* trim, double* out) const {
    const bool fast = (gamma_ == 1.0) && (gain_ == 0.0) && (trim[0] == 0.0) &&
                      (trim[1] == 0.0) && (trim[2] == 0.0);
    if (fast) {
        // locus_follow_dctl.py:268 lf.transform: out[fast] = k_in[fast];
        // clip=False for fast rows (lab_of clips k before the print cube).
        for (int c = 0; c < 3; ++c) out[c] = kin[c];
        return;
    }
    double pre[3];
    if (curve_kind_ == 0) {
        for (int c = 0; c < 3; ++c) pre[c] = (pivot_ + (kin[c] - pivot_) * gamma_) + gain_;
    } else {
        const double g = kin[1];
        const double gout = (pivot_ + gamma_ * (g - pivot_)) + gain_;
        double shifted_g_out[3];
        double shifted_g[3];
        curve_s_ext(*this, gout, shifted_g_out);
        curve_s_ext(*this, g, shifted_g);
        for (int c = 0; c < 3; ++c) {
            pre[c] = shifted_g_out[c] + gamma_ * (kin[c] - shifted_g[c]);
        }
    }
    for (int c = 0; c < 3; ++c) out[c] = clip_d(pre[c] + trim[c], 0.0, 1.0);
}

// Print cube, sRGB decode, Display P3 XYZ and CIELAB (locus_follow_dctl.py:302
// lf.lab), for rows already through node 3 and clipped.
void RouteSetup::lab_of_rows_into(const Cube& cube, const double* krows, std::size_t rows,
                                  RouteWorkspace& ws) const {
    if (rows == 0) return;
    if (rows > static_cast<std::size_t>(INT_MAX) / 3) {
        throw std::invalid_argument("too many rows");
    }
    const std::size_t count = 3 * rows;
    ensure_size(ws.kclip_, count);
    ensure_size(ws.rgb_, count);
    ensure_size(ws.lin_, count);
    ensure_size(ws.xyz_, count);
    ensure_size(ws.lab_, count);
    for (std::size_t r = 0; r < rows; ++r) {
        const double* row = krows + 3 * r;
        const bool bad = std::isnan(row[0]) || std::isnan(row[1]) || std::isnan(row[2]);
        for (int c = 0; c < 3; ++c) {
            ws.kclip_[3 * r + static_cast<std::size_t>(c)] =
                bad ? 0.0 : clip_d(row[c], 0.0, 1.0);
        }
    }
    tetralerp_unit(cube, ws.kclip_.data(), rows, ws.rgb_.data());
    for (std::size_t r = 0; r < rows; ++r) {
        const double* row = krows + 3 * r;
        if (std::isnan(row[0]) || std::isnan(row[1]) || std::isnan(row[2])) {
            for (int c = 0; c < 3; ++c) {
                ws.rgb_[3 * r + static_cast<std::size_t>(c)] =
                    std::numeric_limits<double>::quiet_NaN();
            }
        }
    }
    // locus_follow_dctl.py:304 sRGB decode of the clipped cube output.
    for (std::size_t i = 0; i < count; ++i) {
        const double v = clip_d(ws.rgb_[i], 0.0, 1.0);
        ws.lin_[i] = (v <= 0.04045) ? (v / 12.92)
                                    : std::pow((v + 0.055) / 1.055, 2.4);
    }
    // lin @ P3.matrix_RGB_to_XYZ.T through BLAS, as numpy's matmul.
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasTrans,
                static_cast<int>(rows), 3, 3, 1.0, ws.lin_.data(), 3,
                rgb_matrix_.data(), 3, 0.0, ws.xyz_.data(), 3);
    for (std::size_t r = 0; r < rows; ++r) {
        xyz_to_lab(ws.xyz_.data() + 3 * r, wp_xyz_.data(), ws.lab_.data() + 3 * r);
    }
}

// ---- measure / orientation / anchor -----------------------------------

RouteMeasure RouteSetup::measure(const double* D) const {
    if (D == nullptr) throw std::invalid_argument("D is null");
    RouteMeasure out;
    int ok_idx[kRoutePatches];
    std::size_t ok_count = 0;
    for (std::size_t p = 0; p < kRoutePatches; ++p) {
        bool ok = true;
        bool any_clip = false;
        for (int c = 0; c < 3; ++c) {
            const double raw = D[3 * p + static_cast<std::size_t>(c)] / dmax_;
            const double k = clip_d(raw, 0.0, 1.0);
            out.kin[3 * p + static_cast<std::size_t>(c)] = k + 0.0;  // np.clip gives +0.0 for -0.0
            if (!std::isfinite(k)) ok = false;
            if (raw <= 0.0 || raw >= 1.0) any_clip = true;
        }
        if (!ok) {
            out.clipped[p] = false;
            for (int c = 0; c < 3; ++c) {
                out.K[3 * p + static_cast<std::size_t>(c)] =
                    std::numeric_limits<double>::quiet_NaN();
            }
        } else {
            ok_idx[ok_count++] = static_cast<int>(p);
            out.clipped[p] = any_clip;
        }
    }
    double pts[3 * kRoutePatches];
    double sampled[3 * kRoutePatches];
    for (std::size_t i = 0; i < ok_count; ++i) {
        const int p = ok_idx[i];
        for (int c = 0; c < 3; ++c) {
            pts[3 * i + static_cast<std::size_t>(c)] =
                out.kin[3 * static_cast<std::size_t>(p) + static_cast<std::size_t>(c)];
        }
    }
    if (ok_count > 0) tetralerp_unit(sm_cube_, pts, ok_count, sampled);
    for (std::size_t i = 0; i < ok_count; ++i) {
        const int p = ok_idx[i];
        for (int c = 0; c < 3; ++c) {
            out.K[3 * static_cast<std::size_t>(p) + static_cast<std::size_t>(c)] =
                sampled[3 * i + static_cast<std::size_t>(c)];
        }
    }
    return out;
}

void RouteSetup::orientation_check(const double* K) const {
    if (K == nullptr) throw std::invalid_argument("K is null");
    double g[6];
    for (int i = 0; i < 6; ++i) g[i] = K[(18 + i) * 3 + 1];
    bool finite = true;
    for (int i = 0; i < 6; ++i) {
        if (!std::isfinite(g[i])) finite = false;
    }
    bool decreasing = true;
    for (int i = 1; i < 6; ++i) {
        if (!(g[i] < g[i - 1])) decreasing = false;
    }
    if (finite && decreasing) return;
    std::string list = "[";
    for (int i = 0; i < 6; ++i) {
        if (i > 0) list += ", ";
        // np.round(g * DMAX, 3): rint(a * 1000) / 1000 on a = g * DMAX.
        const double rounded = std::rint((g[i] * dmax_) * 1000.0) / 1000.0;
        list += py_float_repr(rounded);
    }
    list += "]";
    throw RouteAbort(
        "ABORT: corners in the wrong order: Status M G of patches 19..24 is " + list +
        ", not strictly decreasing");
}

double RouteSetup::n5_anchor(const double* K) const {
    if (K == nullptr) throw std::invalid_argument("K is null");
    return K[static_cast<std::size_t>(n5_) * 3 + 1] * dmax_;
}

// ---- target_lab -------------------------------------------------------

void RouteSetup::target_lab(const double* T, double* out) const {
    RouteWorkspace ws;
    target_lab(T, out, ws);
}

void RouteSetup::target_lab(const double* T, double* out, RouteWorkspace& ws) const {
    if (T == nullptr || out == nullptr) throw std::invalid_argument("target_lab is null");
    ensure_size(ws.kout_, 3 * kRoutePatches);
    const double zero_trim[3] = {0.0, 0.0, 0.0};
    // route_c41.py:646 lab_of(setup, master_k(setup, T[ok])): only the finite
    // rows reach the print cube and the Lab matmul, so the matmul's row count
    // (and hence its BLAS rounding) is the finite-row count.
    std::size_t slot[kRoutePatches];
    std::size_t count = 0;
    for (std::size_t p = 0; p < kRoutePatches; ++p) {
        const double* row = T + 3 * p;
        const bool ok = std::isfinite(row[0]) && std::isfinite(row[1]) &&
                        std::isfinite(row[2]);
        if (ok) {
            slot[p] = count;
            transform_row(row, zero_trim, ws.kout_.data() + 3 * count);
            ++count;
        } else {
            slot[p] = kRoutePatches;
        }
    }
    lab_of_rows_into(print_cube_, ws.kout_.data(), count, ws);
    for (std::size_t p = 0; p < kRoutePatches; ++p) {
        double* dst = out + 3 * p;
        if (slot[p] < count) {
            std::memcpy(dst, ws.lab_.data() + 3 * slot[p], 3 * sizeof(double));
        } else {
            for (int c = 0; c < 3; ++c) {
                dst[c] = std::numeric_limits<double>::quiet_NaN();
            }
        }
    }
}

// route_c41.py:361 target_lab's tail: master_k(T, clip=False), non-finite
// rows stay NaN.
void RouteSetup::target_k(const double* T, double* out, RouteWorkspace& ws) const {
    (void)ws;
    if (T == nullptr || out == nullptr) throw std::invalid_argument("target_k is null");
    const double zero_trim[3] = {0.0, 0.0, 0.0};
    for (std::size_t p = 0; p < kRoutePatches; ++p) {
        const double* row = T + 3 * p;
        double* dst = out + 3 * p;
        const bool ok = std::isfinite(row[0]) && std::isfinite(row[1]) &&
                        std::isfinite(row[2]);
        if (ok) {
            transform_row_raw(*this, row, zero_trim, dst);
        } else {
            for (int c = 0; c < 3; ++c) {
                dst[c] = std::numeric_limits<double>::quiet_NaN();
            }
        }
    }
}

// route_c41.py:535 chain_k with clip=False for a density-objective stage:
// node 2a then node 3's master with the gain trims.
void RouteSetup::chain_k_unclipped(const double* K, std::size_t n, const double* values,
                                   RouteBasis basis, double* out,
                                   RouteWorkspace& ws) const {
    if (n == 0) return;
    if (K == nullptr || values == nullptr || out == nullptr) {
        throw std::invalid_argument("chain_k_unclipped input is null");
    }
    if (n > static_cast<std::size_t>(INT_MAX) / 3) {
        throw std::invalid_argument("batch too large");
    }
    double Cmat[9];
    for (std::size_t i = 0; i < 9; ++i) Cmat[i] = values[mat_idx_[i]];
    const double trim[3] = {values[trim_idx_[0]], values[trim_idx_[1]],
                            values[trim_idx_[2]]};
    static const double kIdentity[9] = {1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0};
    const double* S = (basis == RouteBasis::Stock) ? basis_sn_.data() : kIdentity;
    const double* N = (basis == RouteBasis::Stock) ? basis_n_.data() : kIdentity;
    double m1[9];
    double M[9];
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, 3, 3, 3, 1.0, S, 3,
                Cmat, 3, 0.0, m1, 3);
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, 3, 3, 3, 1.0, m1, 3,
                N, 3, 0.0, M, 3);
    ensure_size(ws.din_, 3 * n);
    ensure_size(ws.n2a_tmp_, 3 * n);
    for (std::size_t i = 0; i < 3 * n; ++i) ws.din_[i] = K[i] - pivot_;
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasTrans, static_cast<int>(n), 3, 3,
                1.0, ws.din_.data(), 3, M, 3, 0.0, ws.n2a_tmp_.data(), 3);
    for (std::size_t r = 0; r < n; ++r) {
        double kin[3];
        for (int c = 0; c < 3; ++c) {
            kin[c] = pivot_ + ws.n2a_tmp_[3 * r + static_cast<std::size_t>(c)];
        }
        transform_row_raw(*this, kin, trim, out + 3 * r);
    }
}

// ---- residuals --------------------------------------------------------

void RouteSetup::compute_core(const double* K, const double* tlab, std::size_t n,
                              const double* P, std::size_t m, const std::size_t* slots,
                              std::size_t q, RouteBasis basis, double* out,
                              RouteWorkspace& ws) const {
    if (m == 0 || n == 0) return;
    if (q > 0 && P == nullptr) throw std::invalid_argument("P is null");
    if (K == nullptr || tlab == nullptr || out == nullptr) {
        throw std::invalid_argument("residual input is null");
    }
    const std::size_t rows = m * n;
    if (rows > static_cast<std::size_t>(INT_MAX) / 3) {
        throw std::invalid_argument("batch too large");
    }
    ensure_size(ws.kout_, 3 * rows);
    static const double kIdentity[9] = {1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0};
    const double* S = (basis == RouteBasis::Stock) ? basis_sn_.data() : kIdentity;
    const double* N = (basis == RouteBasis::Stock) ? basis_n_.data() : kIdentity;
    const std::size_t param_count = defaults_.size();

    for (std::size_t p = 0; p < m; ++p) {
        double V[12];
        for (std::size_t j = 0; j < param_count; ++j) V[j] = defaults_[j];
        const double* Pp = (q > 0) ? (P + p * q) : nullptr;
        for (std::size_t j = 0; j < q; ++j) V[slots[j]] = Pp[j];
        double C[3][3];
        for (int i = 0; i < 3; ++i) {
            for (int j = 0; j < 3; ++j) {
                C[i][j] = V[mat_idx_[static_cast<std::size_t>(i * 3 + j)]];
            }
        }
        // route_c41.py:236 np.einsum("ij,mjk,kl->mil", Sn, C, N). The C
        // array from np.stack([...], 1) is contiguous for m == 1 and has
        // strides (3, 1, 3m) for m >= 2; numpy's einsum kernel accumulates
        // differently in the two layouts:
        //   m == 1: one fma(ab, c, acc) loop over (j, k), j outer.
        //   m >= 2: k outer; each j partial starts at 0 and is added to acc.
        double M[3][3];
        if (m == 1) {
            for (int i = 0; i < 3; ++i) {
                for (int l = 0; l < 3; ++l) {
                    double acc = 0.0;
                    for (int j = 0; j < 3; ++j) {
                        for (int k = 0; k < 3; ++k) {
                            const double ab =
                                S[static_cast<std::size_t>(i * 3 + j)] * C[j][k];
                            acc = std::fma(ab, N[static_cast<std::size_t>(k * 3 + l)], acc);
                        }
                    }
                    M[i][l] = acc;
                }
            }
        } else {
            for (int i = 0; i < 3; ++i) {
                for (int l = 0; l < 3; ++l) {
                    double acc = 0.0;
                    for (int k = 0; k < 3; ++k) {
                        double part = 0.0;
                        for (int j = 0; j < 3; ++j) {
                            const double ab =
                                S[static_cast<std::size_t>(i * 3 + j)] * C[j][k];
                            part = std::fma(ab, N[static_cast<std::size_t>(k * 3 + l)], part);
                        }
                        acc += part;
                    }
                    M[i][l] = acc;
                }
            }
        }
        const double trim[3] = {V[trim_idx_[0]], V[trim_idx_[1]], V[trim_idx_[2]]};
        for (std::size_t qi = 0; qi < n; ++qi) {
            const double* Kq = K + 3 * qi;
            const double din[3] = {Kq[0] - pivot_, Kq[1] - pivot_, Kq[2] - pivot_};
            double kin[3];
            // np.einsum("mil,nl->mni", M, K - PIVOT): accumulates
            // fma(a2, b2, a0 * b0) + a1 * b1.
            for (int i = 0; i < 3; ++i) {
                const double* row = M[i];
                const double t = std::fma(row[2], din[2], row[0] * din[0]) + row[1] * din[1];
                kin[i] = pivot_ + t;
            }
            transform_row(kin, trim, ws.kout_.data() + 3 * (p * n + qi));
        }
    }
    lab_of_rows_into(print_cube_, ws.kout_.data(), rows, ws);
    for (std::size_t r = 0; r < rows; ++r) {
        const double* lab = ws.lab_.data() + 3 * r;
        const double* target = tlab + 3 * (r % n);
        out[r] = delta_e_2000(lab, target);
    }
}

void RouteSetup::stage_de(const double* K, const double* tlab, std::size_t rows_total,
                          const std::size_t* rows, std::size_t row_count,
                          const double* values, RouteBasis basis, double* out,
                          RouteWorkspace& ws) const {
    if (values == nullptr) throw std::invalid_argument("values is null");
    const double* kin_ptr = K;
    const double* tlab_ptr = tlab;
    std::size_t count = rows_total;
    if (rows == nullptr) {
        if (rows_total == 0) return;
    } else {
        if (rows_total > 0 && (K == nullptr || tlab == nullptr)) {
            if (row_count > 0) throw std::invalid_argument("residual input is null");
        }
        for (std::size_t i = 0; i < row_count; ++i) {
            if (rows[i] >= rows_total) throw std::out_of_range("row index out of range");
        }
        if (row_count == 0) return;
        if (out == nullptr) throw std::invalid_argument("residual output is null");
        ensure_size(ws.ksel_, 3 * row_count);
        ensure_size(ws.tsel_, 3 * row_count);
        for (std::size_t i = 0; i < row_count; ++i) {
            const std::size_t r = rows[i];
            for (int c = 0; c < 3; ++c) {
                ws.ksel_[3 * i + static_cast<std::size_t>(c)] =
                    K[3 * r + static_cast<std::size_t>(c)];
                ws.tsel_[3 * i + static_cast<std::size_t>(c)] =
                    tlab[3 * r + static_cast<std::size_t>(c)];
            }
        }
        kin_ptr = ws.ksel_.data();
        tlab_ptr = ws.tsel_.data();
        count = row_count;
    }
    if (kin_ptr == nullptr || tlab_ptr == nullptr || out == nullptr) {
        throw std::invalid_argument("residual input is null");
    }
    if (count > static_cast<std::size_t>(INT_MAX) / 3) {
        throw std::invalid_argument("batch too large");
    }

    // route_c41.py:482 C matrix from the control values.
    double Cmat[9];
    for (std::size_t i = 0; i < 9; ++i) Cmat[i] = values[mat_idx_[i]];
    const double trim[3] = {values[trim_idx_[0]], values[trim_idx_[1]],
                            values[trim_idx_[2]]};
    static const double kIdentity[9] = {1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0};
    const double* S = (basis == RouteBasis::Stock) ? basis_sn_.data() : kIdentity;
    const double* N = (basis == RouteBasis::Stock) ? basis_n_.data() : kIdentity;

    // route_c41.py:484 Sn @ C @ N through numpy's two cblas_dgemm calls
    // (RowMajor, NoTrans, NoTrans).
    double m1[9];
    double M[9];
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, 3, 3, 3, 1.0, S, 3,
                Cmat, 3, 0.0, m1, 3);
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, 3, 3, 3, 1.0, m1, 3,
                N, 3, 0.0, M, 3);

    // route_c41.py:484 PIVOT + (K - PIVOT) @ M.T: numpy matmul with a
    // transposed right operand (cblas_dgemm RowMajor, NoTrans, Trans).
    ensure_size(ws.din_, 3 * count);
    ensure_size(ws.n2a_tmp_, 3 * count);
    for (std::size_t r = 0; r < count; ++r) {
        for (int c = 0; c < 3; ++c) {
            ws.din_[3 * r + static_cast<std::size_t>(c)] =
                kin_ptr[3 * r + static_cast<std::size_t>(c)] - pivot_;
        }
    }
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasTrans, static_cast<int>(count), 3, 3,
                1.0, ws.din_.data(), 3, M, 3, 0.0, ws.n2a_tmp_.data(), 3);
    ensure_size(ws.kout_, 3 * count);
    for (std::size_t r = 0; r < count; ++r) {
        double kin[3];
        for (int c = 0; c < 3; ++c) {
            kin[c] = pivot_ + ws.n2a_tmp_[3 * r + static_cast<std::size_t>(c)];
        }
        transform_row(kin, trim, ws.kout_.data() + 3 * r);
    }
    lab_of_rows_into(print_cube_, ws.kout_.data(), count, ws);
    for (std::size_t r = 0; r < count; ++r) {
        const double* lab = ws.lab_.data() + 3 * r;
        const double* target = tlab_ptr + 3 * r;
        out[r] = delta_e_2000(lab, target);
    }
}

void RouteSetup::batch_residuals(const double* K, const double* tlab, std::size_t n,
                                 const double* P, std::size_t m,
                                 const std::vector<std::string>& names, RouteBasis basis,
                                 double* out, RouteWorkspace& ws) const {
    if (m == 0 || n == 0) return;
    const std::size_t q = names.size();
    if (ws.slots_.size() < q) ws.slots_.resize(q);
    for (std::size_t j = 0; j < q; ++j) {
        std::size_t found = params_.size();
        for (std::size_t i = 0; i < params_.size(); ++i) {
            if (params_[i] == names[j]) {
                found = i;
                break;
            }
        }
        if (found >= params_.size()) {
            throw std::out_of_range("unknown parameter: " + names[j]);
        }
        ws.slots_[j] = found;
    }
    compute_core(K, tlab, n, P, m, (q > 0) ? ws.slots_.data() : nullptr, q, basis,
                 out, ws);
}

void RouteSetup::batch_residuals(const double* K, const double* tlab, std::size_t n,
                                 const double* P, std::size_t m,
                                 const std::vector<std::size_t>& slots, RouteBasis basis,
                                 double* out, RouteWorkspace& ws) const {
    if (m == 0 || n == 0) return;
    for (std::size_t slot : slots) {
        if (slot >= params_.size()) throw std::out_of_range("parameter index");
    }
    compute_core(K, tlab, n, P, m, slots.empty() ? nullptr : slots.data(), slots.size(),
                 basis, out, ws);
}

void RouteSetup::lab_of_minilab(const double* krows, std::size_t rows, double* out,
                                RouteWorkspace& ws, const std::string& scanner) const {
    const Cube* cube = nullptr;
    if (scanner == "own") {
        if (!has_minilab_) throw std::runtime_error("calib pack: pack has no minilab object");
        cube = &minilab_cube_;
    } else if (scanner == "sp3000") {
        if (!has_minilab_sp3000_) {
            throw std::runtime_error("calib pack: pack has no minilab_sp3000 object");
        }
        cube = &minilab_sp3000_cube();
    } else {
        throw std::invalid_argument("scanner must be \"own\" or \"sp3000\"");
    }
    if (rows > 0 && (krows == nullptr || out == nullptr)) {
        throw std::invalid_argument("lab_of_minilab input is null");
    }
    lab_of_rows_into(*cube, krows, rows, ws);
    for (std::size_t i = 0; i < 3 * rows; ++i) out[i] = ws.lab_[i];
}

double c41_delta_e_2000(const double lab1[3], const double lab2[3]) {
    return delta_e_2000(lab1, lab2);
}

}  // namespace scancore
