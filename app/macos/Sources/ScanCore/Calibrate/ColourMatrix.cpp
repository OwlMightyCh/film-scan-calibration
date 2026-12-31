#include "scancore/colour_matrix.hpp"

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
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <limits>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

#include "../parallel.hpp"
#include "scancore/calibrate.hpp"
#include "scancore/dctl_f32.hpp"
#include "scancore/fit.hpp"
#include "scancore/roll.hpp"

// Native colour_matrix.py: the greys stage on the registry paper, the
// six-slider colour matrix fitted to the roll's own chart for one print table
// of the setup pack, the leave-one-out folds, the other viewing targets of the
// setup pack, strength and the compiled-DCTL check.

namespace scancore {
namespace {

namespace fs = std::filesystem;

constexpr std::size_t kNColourPatches = 18;  // colour_matrix.py COL

// route_c41.py OFFD order (the matrix sliders); node A diagonals and Gain
// R/G/B trims.
const char* const kOffd[6] = {"cRG", "cRB", "cGR", "cGB", "cBR", "cBG"};
const char* const kDiag[3] = {"cRR", "cGG", "cBB"};
const char* const kTrim[3] = {"gainR", "gainG", "gainB"};
const char* const kMatrixNames[9] = {"cRR", "cRG", "cRB", "cGR", "cGG",
                                     "cGB", "cBR", "cBG", "cBB"};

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

// Ordered JSON value writer for ML's result() key order (Python json.dumps
// number formatting, non-finite as NaN / Infinity).
struct JVal {
    enum class Kind { Null, Bool, Int, Double, String, Array, Object };
    Kind kind = Kind::Null;
    bool boolean = false;
    long long integer = 0;
    double number = 0.0;
    std::string string;
    std::vector<JVal> array;
    std::vector<std::pair<std::string, JVal>> object;

    static JVal null() { return JVal(); }
    static JVal jbool(bool b) { JVal o; o.kind = Kind::Bool; o.boolean = b; return o; }
    static JVal jint(long long i) { JVal o; o.kind = Kind::Int; o.integer = i; return o; }
    static JVal jnum(double d) { JVal o; o.kind = Kind::Double; o.number = d; return o; }
    static JVal jstr(const std::string& s) { JVal o; o.kind = Kind::String; o.string = s; return o; }
    static JVal arr() { JVal o; o.kind = Kind::Array; return o; }
    static JVal obj() { JVal o; o.kind = Kind::Object; return o; }
    JVal& set(const std::string& key, JVal value) {
        object.emplace_back(key, std::move(value));
        return object.back().second;
    }
    void push(JVal value) { array.push_back(std::move(value)); }
};

std::string json_escape(const std::string& s) {
    std::string out = "\"";
    for (unsigned char c : s) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    char buf[8];
                    std::snprintf(buf, sizeof buf, "\\u%04x", c);
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(c));
                }
        }
    }
    out += "\"";
    return out;
}

void dump_jval(const JVal& v, std::string& out) {
    switch (v.kind) {
        case JVal::Kind::Null: out += "null"; break;
        case JVal::Kind::Bool: out += v.boolean ? "true" : "false"; break;
        case JVal::Kind::Int: out += std::to_string(v.integer); break;
        case JVal::Kind::Double:
            if (std::isnan(v.number)) out += "NaN";
            else if (std::isinf(v.number)) out += v.number < 0 ? "-Infinity" : "Infinity";
            else out += py_float_repr(v.number);
            break;
        case JVal::Kind::String: out += json_escape(v.string); break;
        case JVal::Kind::Array:
            out += "[";
            for (std::size_t i = 0; i < v.array.size(); ++i) {
                if (i) out += ", ";
                dump_jval(v.array[i], out);
            }
            out += "]";
            break;
        case JVal::Kind::Object:
            out += "{";
            for (std::size_t i = 0; i < v.object.size(); ++i) {
                if (i) out += ", ";
                out += json_escape(v.object[i].first);
                out += ": ";
                dump_jval(v.object[i].second, out);
            }
            out += "}";
            break;
    }
}

std::string dump_jval(const JVal& v) {
    std::string out;
    dump_jval(v, out);
    return out;
}

std::string upper_str(const std::string& s) {
    std::string out = s;
    for (char& c : out) c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
    return out;
}

double clip_d(double x, double lo, double hi) {
    if (x < lo) return lo;
    if (x > hi) return hi;
    return x;
}

// np.interp on sorted knots (Residuals.cpp).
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

// locus_follow_dctl.py:226 Curve.s_ext / Line.s_ext.
void curve_s_ext(const RouteSetup& setup, double x, double out[3]) {
    if (setup.curve_kind() == 2) {
        const std::vector<double>& f = setup.line_f();
        const double kmid = setup.curve_kmid();
        for (int c = 0; c < 3; ++c) out[c] = kmid + (x - kmid) * f[static_cast<std::size_t>(c)];
        return;
    }
    const std::vector<double>& g = setup.curve_g();
    const std::vector<double>& R = setup.curve_r();
    const std::vector<double>& B = setup.curve_b();
    const int n = static_cast<int>(g.size());
    const double h = clip_d(x, g.front(), g.back());
    const double r = interp1(h, g.data(), R.data(), n);
    const double b = interp1(h, g.data(), B.data(), n);
    out[0] = x + r - h;
    out[1] = x;
    out[2] = x + b - h;
}

// locus_follow_dctl.py:251 transform with clip=True: the fast path
// (gamma == 1, gain == 0 and no trims) returns the input unclipped; other
// rows clamp pre + trim to [0, 1].
void transform_rows(const RouteSetup& setup, const double* kin, std::size_t n, double gain,
                    const double trim[3], double* out) {
    const double gamma = setup.gamma();
    const double pivot = setup.pivot();
    const bool fast = (gamma == 1.0) && (gain == 0.0) && (trim[0] == 0.0) &&
                      (trim[1] == 0.0) && (trim[2] == 0.0);
    for (std::size_t r = 0; r < n; ++r) {
        const double* k = kin + 3 * r;
        double* o = out + 3 * r;
        if (fast) {
            for (int c = 0; c < 3; ++c) o[c] = k[c];
            continue;
        }
        double pre[3];
        if (setup.curve_kind() == 0) {
            for (int c = 0; c < 3; ++c) pre[c] = (pivot + (k[c] - pivot) * gamma) + gain;
        } else {
            const double g = k[1];
            const double gout = (pivot + gamma * (g - pivot)) + gain;
            double s_out[3];
            double s_in[3];
            curve_s_ext(setup, gout, s_out);
            curve_s_ext(setup, g, s_in);
            for (int c = 0; c < 3; ++c) pre[c] = s_out[c] + gamma * (k[c] - s_in[c]);
        }
        for (int c = 0; c < 3; ++c) o[c] = clip_d(pre[c] + trim[c], 0.0, 1.0);
    }
}

// colour_matrix.py:57 matrix: the six off-diagonal sliders with Hold
// Neutral on (rows sum to 1).
void matrix_3x3(const double p[6], double M[9]) {
    M[0] = 1.0 - (p[0] + p[1]);
    M[1] = p[0];
    M[2] = p[1];
    M[3] = p[2];
    M[4] = 1.0 - (p[2] + p[3]);
    M[5] = p[3];
    M[6] = p[4];
    M[7] = p[5];
    M[8] = 1.0 - (p[4] + p[5]);
}

// PIVOT + (k - PIVOT) @ matrix(p).T through numpy's matmul.
void apply_matrix(std::size_t n, const double* k, const double p[6], double pivot, double* out) {
    if (n == 0) return;
    double M[9];
    matrix_3x3(p, M);
    std::vector<double> din(3 * n), tmp(3 * n);
    for (std::size_t i = 0; i < 3 * n; ++i) din[i] = k[i] - pivot;
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasTrans, static_cast<int>(n), 3, 3, 1.0,
                din.data(), 3, M, 3, 0.0, tmp.data(), 3);
    for (std::size_t i = 0; i < 3 * n; ++i) out[i] = pivot + tmp[i];
}

double params_value(const RouteSetup& setup, const std::vector<double>& values, const char* name) {
    const std::vector<std::string>& params = setup.params();
    if (values.size() != params.size()) {
        throw std::invalid_argument("colour matrix: value vector does not match params");
    }
    for (std::size_t i = 0; i < params.size(); ++i) {
        if (params[i] == name) return values[i];
    }
    throw std::runtime_error(std::string("calib pack: missing parameter ") + name);
}

int stock_menu_index(const RouteSetup& setup) {
    // colour_matrix.py node_values: Locus Stock Off is menu index 0.
    if (!setup.locus()) return 0;
    const RouteControl& c = setup.control("stock");
    const std::string ident = "LS_" + upper_str(setup.stem());
    for (std::size_t i = 0; i < c.ids.size(); ++i) {
        if (c.ids[i] == ident) return static_cast<int>(i);
    }
    throw RouteAbort("ABORT: Locus Stock " + ident + " absent from Print Adjustment.dctl");
}

double np_round4(double x) {
    if (!std::isfinite(x)) return x;
    return std::rint(x * 10000.0) / 10000.0;
}

// Python round(float, 4) on the values ML rounds with the builtin.
double py_round4(double x) {
    if (!std::isfinite(x)) return x;
    return std::rint(x * 10000.0) / 10000.0;
}

double mean_of(const std::vector<double>& v) {
    if (v.empty()) return std::numeric_limits<double>::quiet_NaN();
    double s = 0.0;
    for (double x : v) s += x;
    return s / static_cast<double>(v.size());
}

JVal round4_array(const std::vector<double>& v) {
    JVal a = JVal::arr();
    for (double x : v) a.push(JVal::jnum(np_round4(x)));
    return a;
}

// colour_matrix.py:71 Roll.name: "/".join(Path(chart_file).parts[-3:]).
std::string result_chart_name(const std::string& chart_file) {
    std::vector<std::string> parts;
    if (!chart_file.empty() && chart_file[0] == '/') parts.push_back("/");
    std::size_t i = 0;
    while (i < chart_file.size()) {
        std::size_t j = chart_file.find('/', i);
        if (j == std::string::npos) j = chart_file.size();
        const std::string seg = chart_file.substr(i, j - i);
        if (!seg.empty() && seg != ".") parts.push_back(seg);
        i = j + 1;
    }
    const std::size_t start = parts.size() > 3 ? parts.size() - 3 : 0;
    std::string out;
    for (std::size_t k = start; k < parts.size(); ++k) {
        if (k > start) out += "/";
        out += parts[k];
    }
    return out;
}

// colorchecker_calibration.py:950 fval.
std::string fval_text(const RouteControl& c, double v) {
    switch (c.kind) {
        case RouteControl::Kind::ComboBox: {
            const long idx = static_cast<long>(v);
            if (idx < 0 || static_cast<std::size_t>(idx) >= c.labels.size()) {
                throw std::runtime_error("control label index out of range: " + c.name);
            }
            return c.labels[static_cast<std::size_t>(idx)];
        }
        case RouteControl::Kind::CheckBox:
            return v != 0.0 ? "On" : "Off";
        case RouteControl::Kind::Slider: {
            int decimals = static_cast<int>(std::nearbyint(-std::log10(c.step)));
            if (decimals < 0) decimals = 0;
            char buf[64];
            std::snprintf(buf, sizeof buf, "%.*f", decimals, v);
            return buf;
        }
    }
    return std::string();
}

int offd_index(const std::string& name) {
    for (int j = 0; j < 6; ++j) {
        if (name == kOffd[j]) return j;
    }
    return -1;
}

bool is_diag(const std::string& name) {
    for (int j = 0; j < 3; ++j) {
        if (name == kDiag[j]) return true;
    }
    return false;
}

// colour_matrix.py:171 node_values + result()'s show: control label ->
// formatted value, in the DCTL's control order.
JVal show_controls(const RouteSetup& setup, const char* file, char which,
                   const std::vector<double>& va, const double* sliders, int stock_index) {
    JVal obj = JVal::obj();
    for (const RouteControl& c : setup.controls()) {
        if (c.file != file) continue;
        double v = 0.0;
        if (which == 'a') {
            if (c.name == "hold" || c.name == "basis") v = 0.0;
            else v = params_value(setup, va, c.name.c_str());
        } else if (which == 'b') {
            if (c.name == "hold") {
                v = 1.0;
            } else if (c.name == "basis") {
                v = 0.0;
            } else if (is_diag(c.name)) {
                v = 1.0;
            } else {
                const int off = offd_index(c.name);
                v = off >= 0 ? sliders[off] : params_value(setup, va, c.name.c_str());
            }
        } else {
            if (c.name == "gamma") v = setup.gamma();
            else if (c.name == "gain") v = setup.gain();
            else if (c.name == "pivot") v = setup.pivot();
            else if (c.name == "literal") v = 0.0;
            else if (c.name == "stock") v = static_cast<double>(stock_index);
            else v = params_value(setup, va, c.name.c_str());
        }
        obj.set(c.label, JVal::jstr(fval_text(c, v)));
    }
    return obj;
}

// result()'s named: slider label -> round(value, 4).
JVal named_json(const RouteSetup& setup, const double* values6) {
    JVal obj = JVal::obj();
    for (int j = 0; j < 6; ++j) {
        obj.set(setup.control(kOffd[j]).label, JVal::jnum(np_round4(values6[j])));
    }
    return obj;
}

struct ColourMatrixRoll {
    const RouteSetup* setup = nullptr;
    std::vector<double> K;         // 24 x 3 normalized Status M densities
    std::vector<char> usable;      // 24
    std::vector<std::size_t> idx;  // usable colour patches (0..17)
    std::vector<double> va;        // 12 greys-fit values in params() order
    std::vector<std::string> slope_limit;
    std::vector<double> a;         // 24 x 3 node A output on Kfill
    const std::vector<double>* target_lab = nullptr;  // targets x 24 x 3 (pack)
    const std::vector<std::string>* targets = nullptr;
    double margin = 0.25;
    const Cube* cube = nullptr;    // the selected print table's cube
    std::string table_key;         // own, sp3000 or premier
    std::string table_token;       // the print table token
    std::string cube_path;         // relative to the engine root
    std::string project_root;
    std::string light;             // report light spec
};

struct FitResult {
    std::vector<double> rounded;  // 6
    std::vector<double> raw;      // 6
};

struct ColourMatrixCalibrated {
    std::vector<double> own;       // 6 rounded
    std::vector<double> own_raw;   // 6 unrounded
    std::vector<std::vector<double>> folds;
    std::vector<std::vector<double>> folds_raw;
    std::vector<std::vector<double>> cases;
    std::vector<std::vector<double>> cases_raw;
    std::vector<double> de_plain, de_matrix, de_left_out;
    bool clear = false;
    double diff = 0.0;
    double diff_se = 0.0;
    std::vector<double> jack, spread;
    std::vector<double> sliders;
    double gain = 0.0;
    std::vector<std::string> warnings;
};

// colour_matrix.py:89 Roll.greys plus Roll.__init__'s chain setup.
ColourMatrixRoll build_roll(const RouteSetup& setup, const ModelPack& model_pack,
                            const std::string& project_root, const ColourMatrixRequest& req,
                            const RouteSetup::MatrixTable& table, const Cube& cube,
                            const std::function<void()>& check_cancel) {
    ColourMatrixRoll r;
    r.setup = &setup;
    r.target_lab = &setup.matrix_target_lab();
    r.targets = &setup.matrix_targets();
    r.margin = setup.matrix_margin();
    r.cube = &cube;
    r.table_key = table.key;
    r.table_token = table.token;
    r.cube_path = table.cube_path;
    r.project_root = project_root;
    r.light = req.light;
    if (req.measured_D.size() != 3 * kRoutePatches || req.usable.size() != kRoutePatches) {
        throw std::invalid_argument("measured_D and usable must hold 24 patches");
    }
    const double dmax = setup.dmax();
    r.K.assign(3 * kRoutePatches, 0.0);
    r.usable.assign(kRoutePatches, 0);
    for (std::size_t p = 0; p < kRoutePatches; ++p) {
        bool finite = true;
        for (int c = 0; c < 3; ++c) {
            const double v = req.measured_D[3 * p + static_cast<std::size_t>(c)] / dmax;
            r.K[3 * p + static_cast<std::size_t>(c)] = v;
            if (!std::isfinite(v)) finite = false;
        }
        r.usable[p] = (req.usable[p] && finite) ? 1 : 0;
    }
    const int n5 = setup.n5();
    if (!r.usable[static_cast<std::size_t>(n5)]) {
        throw ColourMatrixUnavailable("Neutral 5 is not usable in this chart");
    }
    ChartModel model(model_pack, project_root);
    const double anchor = r.K[3 * static_cast<std::size_t>(n5) + 1] * dmax;
    const std::size_t ic = static_cast<std::size_t>(model_pack.central_index);
    if (ic >= model_pack.cases.size()) {
        throw std::runtime_error("model pack: central_index out of range");
    }
    const LightCase& central = model_pack.cases[ic];
    const ChartModel::TargetResult target =
        model.target(pack_reference(model_pack, central.reference),
                     pack_spd(model_pack, central.light), central.cut, anchor);
    if (!target.ok) throw ColourMatrixUnavailable("film model: " + target.error);
    std::vector<char> ok(kRoutePatches, 0);
    for (std::size_t p = 0; p < kRoutePatches; ++p) {
        const bool finite = std::isfinite(target.T[3 * p]) &&
                            std::isfinite(target.T[3 * p + 1]) &&
                            std::isfinite(target.T[3 * p + 2]);
        ok[p] = (r.usable[p] && finite) ? 1 : 0;
    }
    const std::vector<RouteStage>& stages = setup.stages();
    if (stages.size() < 2) throw std::runtime_error("setup pack: greys method has no G1 stage");
    const RouteStage& g1 = stages[1];
    const std::vector<std::size_t> idx_g = fit_set(g1, ok);
    if (idx_g.size() < 4) {
        throw ColourMatrixUnavailable("the greys need at least 4 usable patches among 19-23");
    }
    std::vector<double> lab_t(3 * kRoutePatches), tk(3 * kRoutePatches);
    RouteWorkspace ws;
    setup.target_lab(target.T.data(), lab_t.data(), ws);
    setup.target_k(target.T.data(), tk.data(), ws);
    FitWorkspace fws;
    fws.reserve(kRoutePatches, 6);
    const FitOneResult va_fit =
        density_fit(setup, r.K.data(), tk.data(), kRoutePatches, idx_g, g1, fws, check_cancel);
    r.va = va_fit.values;
    for (const std::string& name : g1.params) {
        if (!is_diag(name)) continue;
        const RouteBound b = setup.bound(name);
        const double v = params_value(setup, r.va, name.c_str());
        if (std::min(v - b.min, b.max - v) <= b.step * 1.001) {
            r.slope_limit.push_back(name);
        }
    }
    std::sort(r.slope_limit.begin(), r.slope_limit.end());
    for (std::size_t p = 0; p < kNColourPatches; ++p) {
        if (r.usable[p]) r.idx.push_back(p);
    }
    if (r.idx.size() < 12) {
        throw ColourMatrixUnavailable(fmt("%d usable colour patches; at least 12 needed",
                                          static_cast<int>(r.idx.size())));
    }
    std::vector<double> kf(3 * kRoutePatches);
    for (std::size_t i = 0; i < 3 * kRoutePatches; ++i) {
        kf[i] = std::isfinite(r.K[i]) ? r.K[i] : 0.5;
    }
    r.a = colour_matrix_node2a_k(setup, kf.data(), kRoutePatches, r.va);
    return r;
}

// colour_matrix.py:110 Roll.gain_for: the Gain that puts Neutral 5 on
// its reference L* (brentq on [-0.25, 0.35], xtol 1e-6).
double gain_for(const ColourMatrixRoll& r, const double* p, const double* ref, RouteWorkspace& ws) {
    const RouteSetup& setup = *r.setup;
    const double trim[3] = {params_value(setup, r.va, kTrim[0]),
                            params_value(setup, r.va, kTrim[1]),
                            params_value(setup, r.va, kTrim[2])};
    const std::size_t n5 = static_cast<std::size_t>(setup.n5());
    const double arow[3] = {r.a[3 * n5], r.a[3 * n5 + 1], r.a[3 * n5 + 2]};
    double M[9];
    matrix_3x3(p, M);
    const double pivot = setup.pivot();
    auto f = [&](double gain) -> double {
        double k[3];
        transform_rows(setup, arow, 1, gain, trim, k);
        const double din[3] = {k[0] - pivot, k[1] - pivot, k[2] - pivot};
        double tmp[3];
        cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasTrans, 1, 3, 3, 1.0, din, 3, M, 3, 0.0,
                    tmp, 3);
        const double ko[3] = {pivot + tmp[0], pivot + tmp[1], pivot + tmp[2]};
        double lab[3];
        setup.lab_of_matrix_cube(*r.cube, ko, 1, lab, ws);
        return lab[0] - ref[3 * n5];
    };
    const double flo = f(-0.25);
    const double fhi = f(0.35);
    if (flo * fhi > 0.0) {
        throw ColourMatrixUnavailable("the chart frame's exposure lies outside the print's range");
    }
    const BrentResult br = brentq_scipy(f, -0.25, 0.35, 1e-6);
    if (!br.converged) throw std::runtime_error("brentq: failed to converge");
    return br.root;
}

// Roll.de for all 24 rows at a fixed Gain.
void de_values(const ColourMatrixRoll& r, const double* p, const double* ref, double gain,
               std::vector<double>& out, RouteWorkspace& ws) {
    const RouteSetup& setup = *r.setup;
    const std::vector<double> k =
        colour_matrix_k_out(setup, r.a.data(), kRoutePatches, r.va, gain, p);
    out.resize(3 * kRoutePatches);
    setup.lab_of_matrix_cube(*r.cube, k.data(), kRoutePatches, out.data(), ws);
    for (std::size_t i = 0; i < kRoutePatches; ++i) {
        out[i] = c41_delta_e_2000(&out[3 * i], ref + 3 * i);
    }
}

// colour_matrix.py:125 fit: up to three least-squares passes
// (x_scale 0.1, diff_step 1e-4, default tolerances) from start, rounded to
// the slider step.
FitResult fit_sliders(const ColourMatrixRoll& r, const double* ref,
                      const std::vector<std::size_t>& idx, const double* start,
                      const std::function<void()>& check_cancel) {
    const RouteSetup& setup = *r.setup;
    double lo[6], hi[6];
    for (int j = 0; j < 6; ++j) {
        const RouteBound b = setup.bound(kOffd[j]);
        lo[j] = b.min;
        hi[j] = b.max;
    }
    double p[6];
    for (int j = 0; j < 6; ++j) p[j] = start == nullptr ? 0.0 : start[j];
    const double trim[3] = {params_value(setup, r.va, kTrim[0]),
                            params_value(setup, r.va, kTrim[1]),
                            params_value(setup, r.va, kTrim[2])};
    const double pivot = setup.pivot();
    const std::size_t m = idx.size();
    RouteWorkspace ws;
    std::vector<double> kbuf(3 * kRoutePatches), kout(3 * kRoutePatches),
        labbuf(3 * kRoutePatches);
    for (int iter = 0; iter < 3; ++iter) {
        if (check_cancel) check_cancel();
        const double gain = gain_for(r, p, ref, ws);
        double x0[6];
        for (int j = 0; j < 6; ++j) x0[j] = clip_d(p[j], lo[j] + 1e-6, hi[j] - 1e-6);
        ResidualFunction fun = [&](const double* x, double* out) {
            if (check_cancel) check_cancel();
            transform_rows(setup, r.a.data(), kRoutePatches, gain, trim, kbuf.data());
            apply_matrix(kRoutePatches, kbuf.data(), x, pivot, kout.data());
            setup.lab_of_matrix_cube(*r.cube, kout.data(), kRoutePatches, labbuf.data(), ws);
            for (std::size_t t = 0; t < m; ++t) {
                const std::size_t pi = idx[t];
                out[t] = c41_delta_e_2000(&labbuf[3 * pi], ref + 3 * pi);
            }
        };
        const JacobianFunction jac = two_point_jacobian(m, 6, fun, lo, hi, 1e-4);
        LeastSquaresOptions opts;
        opts.x_scale = 0.1;
        opts.jacobian_f_order = true;
        const LeastSquaresResult res =
            bounded_least_squares_trf(m, 6, x0, lo, hi, fun, jac, opts);
        double maxdiff = 0.0;
        bool nan = false;
        for (int j = 0; j < 6; ++j) {
            const double d = std::fabs(res.x[j] - p[j]);
            if (std::isnan(d)) {
                nan = true;
                break;
            }
            if (d > maxdiff) maxdiff = d;
        }
        const bool done = !nan && maxdiff < 2e-4;
        for (int j = 0; j < 6; ++j) p[j] = res.x[j];
        if (done) break;
    }
    FitResult out;
    out.raw.assign(p, p + 6);
    out.rounded.resize(6);
    for (int j = 0; j < 6; ++j) out.rounded[j] = setup.round_value(kOffd[j], p[j]);
    return out;
}

// colour_matrix.py:138 clear_gain.
bool clear_gain(const std::vector<double>& d, double margin, double& m, double& se) {
    const std::size_t n = d.size();
    m = mean_of(d);
    double ss = 0.0;
    for (double v : d) {
        const double t = v - m;
        ss += t * t;
    }
    const double sd = std::sqrt(ss / static_cast<double>(n - 1));
    se = sd / std::pow(static_cast<double>(n), 0.5);
    return m < -margin && m < -2.0 * se;
}

// colour_matrix.py:179 compiled_check: the float32 DCTL chain against
// the double k_out on the usable patches.
double compiled_check(const ColourMatrixRoll& r, const double* sliders, double gain) {
    const RouteSetup& setup = *r.setup;
    std::vector<double> K;
    std::vector<std::size_t> rows;
    for (std::size_t p = 0; p < kRoutePatches; ++p) {
        if (!r.usable[p]) continue;
        rows.push_back(p);
        for (int c = 0; c < 3; ++c) K.push_back(r.K[3 * p + static_cast<std::size_t>(c)]);
    }
    const std::size_t n = rows.size();
    if (n == 0) return 0.0;
    const double a_diag[3] = {params_value(setup, r.va, kDiag[0]),
                              params_value(setup, r.va, kDiag[1]),
                              params_value(setup, r.va, kDiag[2])};
    const double trims[3] = {params_value(setup, r.va, kTrim[0]),
                             params_value(setup, r.va, kTrim[1]),
                             params_value(setup, r.va, kTrim[2])};
    const int stock_index = stock_menu_index(setup);
    std::vector<double> f32(3 * n);
    colour_matrix_chain_f32(setup, K.data(), n, a_diag, sliders, gain, trims, stock_index,
                      r.project_root, f32.data());
    const std::vector<double> kd =
        colour_matrix_k_out(setup, r.a.data(), kRoutePatches, r.va, gain, sliders);
    double dk = 0.0;
    for (std::size_t t = 0; t < n; ++t) {
        const std::size_t p = rows[t];
        for (int c = 0; c < 3; ++c) {
            const double d = std::fabs(f32[3 * t + static_cast<std::size_t>(c)] -
                                       kd[3 * p + static_cast<std::size_t>(c)]);
            if (std::isnan(d)) return d;
            if (d > dk) dk = d;
        }
    }
    return dk;
}

// colour_matrix.py:144 calibrate.
ColourMatrixCalibrated calibrate(const ColourMatrixRoll& r, double strength, const std::string& use,
                            const std::function<void()>& check_cancel) {
    const RouteSetup& setup = *r.setup;
    const std::size_t n_targets = r.targets->size();
    if (n_targets == 0 || r.target_lab->size() < n_targets * 3 * kRoutePatches) {
        throw std::runtime_error("setup pack: colour matrix targets");
    }
    const double* ref = r.target_lab->data();  // TARGETS[0]
    const double zero[6] = {0.0, 0.0, 0.0, 0.0, 0.0, 0.0};
    const FitResult own = fit_sliders(r, ref, r.idx, nullptr, check_cancel);
    const std::size_t n_idx = r.idx.size();
    const std::size_t n_cases = n_targets - 1;
    std::vector<FitResult> results(n_idx + n_cases);
    parallel_for(n_idx + n_cases, [&](std::size_t t) {
        if (check_cancel) check_cancel();
        if (t < n_idx) {
            std::vector<std::size_t> sub;
            sub.reserve(n_idx - 1);
            for (std::size_t k = 0; k < n_idx; ++k) {
                if (k != t) sub.push_back(r.idx[k]);
            }
            // colour_matrix.py:147 folds start from zero: the full fit has seen the patch.
            results[t] = fit_sliders(r, ref, sub, nullptr, check_cancel);
        } else {
            const std::size_t ci = t - n_idx;
            const double* tref = r.target_lab->data() + (ci + 1) * 3 * kRoutePatches;
            results[t] = fit_sliders(r, tref, r.idx, own.rounded.data(), check_cancel);
        }
    });
    ColourMatrixCalibrated out;
    out.own = own.rounded;
    out.own_raw = own.raw;
    for (std::size_t t = 0; t < n_idx; ++t) {
        out.folds.push_back(results[t].rounded);
        out.folds_raw.push_back(results[t].raw);
    }
    for (std::size_t ci = 0; ci < n_cases; ++ci) {
        out.cases.push_back(results[n_idx + ci].rounded);
        out.cases_raw.push_back(results[n_idx + ci].raw);
    }
    RouteWorkspace ws;
    std::vector<double> de_plain_all, de_matrix_all;
    de_values(r, zero, ref, gain_for(r, zero, ref, ws), de_plain_all, ws);
    de_values(r, out.own.data(), ref, gain_for(r, out.own.data(), ref, ws), de_matrix_all, ws);
    out.de_plain.resize(n_idx);
    out.de_matrix.resize(n_idx);
    out.de_left_out.resize(n_idx);
    for (std::size_t t = 0; t < n_idx; ++t) {
        out.de_plain[t] = de_plain_all[r.idx[t]];
        out.de_matrix[t] = de_matrix_all[r.idx[t]];
        std::vector<double> dfull;
        de_values(r, out.folds[t].data(), ref, gain_for(r, out.folds[t].data(), ref, ws), dfull,
                  ws);
        out.de_left_out[t] = dfull[r.idx[t]];
    }
    std::vector<double> d(n_idx);
    for (std::size_t t = 0; t < n_idx; ++t) d[t] = out.de_left_out[t] - out.de_plain[t];
    out.clear = clear_gain(d, r.margin, out.diff, out.diff_se);
    std::vector<double> fmean(6, 0.0);
    for (std::size_t t = 0; t < n_idx; ++t) {
        for (int j = 0; j < 6; ++j) fmean[j] += out.folds[t][j];
    }
    const double kf = static_cast<double>(n_idx);
    for (int j = 0; j < 6; ++j) fmean[j] /= kf;
    out.jack.assign(6, 0.0);
    for (int j = 0; j < 6; ++j) {
        double ss = 0.0;
        for (std::size_t t = 0; t < n_idx; ++t) {
            const double q = out.folds[t][j] - fmean[j];
            ss += q * q;
        }
        out.jack[j] = std::sqrt(((kf - 1.0) / kf) * ss);
    }
    out.spread.assign(6, 0.0);
    for (int j = 0; j < 6; ++j) {
        double lo = out.own[j], hi = out.own[j];
        for (const std::vector<double>& c : out.cases) {
            if (c[j] < lo) lo = c[j];
            if (c[j] > hi) hi = c[j];
        }
        out.spread[j] = hi - lo;
    }
    const double* base = use == "own" ? out.own.data() : zero;
    out.sliders.resize(6);
    for (int j = 0; j < 6; ++j) {
        out.sliders[j] = setup.round_value(kOffd[j], base[j] * strength);
    }
    out.gain = gain_for(r, out.sliders.data(), ref, ws);
    if (!r.slope_limit.empty()) {
        out.warnings.push_back("SLOPE_LIMIT: " + setup.slope_warning() + ".");
    }
    if (r.light.empty() || r.light[0] == 'A' || r.light[0] == 'P') {
        out.warnings.push_back(fmt(
            "CHART_LIGHT: The chart was lit by tungsten light (%s) and the colour matrix aims at "
            "daylight colours, so it also corrects for that light. Use a chart frame in daylight.",
            r.light.c_str()));
    }
    if (!out.clear) {
        out.warnings.push_back(fmt(
            "NO_CLEAR_GAIN: on left-out patches the colour matrix changes the error by %+.2f "
            "dE2000 against the plain cube (standard error %.2f).",
            out.diff, out.diff_se));
    }
    std::vector<std::string> at;
    for (int j = 0; j < 6; ++j) {
        const RouteBound b = setup.bound(kOffd[j]);
        if (std::fabs(out.own[j]) >= b.max - b.step) {
            at.push_back(setup.control(kOffd[j]).label);
        }
    }
    if (!at.empty()) {
        std::string line = "AT_LIMIT: colour matrix at a slider limit: ";
        for (std::size_t i = 0; i < at.size(); ++i) {
            if (i) line += ", ";
            line += at[i];
        }
        line += ".";
        out.warnings.push_back(line);
    }
    const RouteControl& gain_ctl = setup.control("gain");
    if (!(gain_ctl.min <= out.gain && out.gain <= gain_ctl.max)) {
        out.warnings.push_back(
            fmt("EXPOSURE: the chart frame needs Gain %.3f, outside the slider.", out.gain));
    }
    return out;
}

// colour_matrix.py:189 result().
std::string result_json(const ColourMatrixRoll& r, const ColourMatrixRequest& req,
                        const ColourMatrixCalibrated& c, double strength, const std::string& use,
                        bool* compiled_passed) {
    const RouteSetup& setup = *r.setup;
    const int stock_index = stock_menu_index(setup);
    JVal root = JVal::obj();
    root.set("format", JVal::jstr("colour-matrix 1"));
    root.set("status", JVal::jstr("EXPERIMENTAL"));
    root.set("chart", JVal::jstr(result_chart_name(req.chart)));
    JVal inputs = JVal::obj();
    inputs.set("stock", JVal::jstr(setup.stock()));
    inputs.set("sensor", JVal::jstr(setup.sensor()));
    inputs.set("gamma", JVal::jnum(setup.gamma()));
    inputs.set("strength", JVal::jnum(strength));
    inputs.set("print_cube",
               JVal::jstr(fs::path(r.cube_path).filename().string()));
    inputs.set("target", JVal::jstr((*r.targets)[0]));
    inputs.set("light", JVal::jstr(req.light));
    root.set("inputs", inputs);
    JVal settings = JVal::obj();
    settings.set("node_A_density_crosstalk",
                 show_controls(setup, "xt", 'a', r.va, nullptr, stock_index));
    settings.set("print_adjustment",
                 show_controls(setup, "pa", 'c', r.va, nullptr, stock_index));
    settings.set("node_B_density_crosstalk",
                 show_controls(setup, "xt", 'b', r.va, c.sliders.data(), stock_index));
    root.set("settings", settings);
    root.set("do_not_enter", JVal::jbool(!r.slope_limit.empty()));
    root.set("chart_frame_gain", JVal::jnum(py_round4(c.gain)));
    root.set("matrix_used", JVal::jstr(use));
    JVal warnings = JVal::arr();
    for (const std::string& w : c.warnings) warnings.push(JVal::jstr(w));
    root.set("warnings", warnings);
    JVal comparison = JVal::obj();
    JVal means = JVal::obj();
    means.set("plain", JVal::jnum(mean_of(c.de_plain)));
    means.set("matrix", JVal::jnum(mean_of(c.de_matrix)));
    means.set("matrix_left_out", JVal::jnum(mean_of(c.de_left_out)));
    comparison.set("mean_dE2000", means);
    comparison.set("left_out_minus_plain", JVal::jnum(c.diff));
    comparison.set("standard_error", JVal::jnum(c.diff_se));
    comparison.set("clear_gain", JVal::jbool(c.clear));
    comparison.set("margin", JVal::jnum(r.margin));
    JVal patches = JVal::arr();
    for (std::size_t i : r.idx) patches.push(JVal::jstr(patch_name(i)));
    comparison.set("patches", patches);
    JVal per_patch = JVal::obj();
    per_patch.set("plain", round4_array(c.de_plain));
    per_patch.set("matrix", round4_array(c.de_matrix));
    per_patch.set("matrix_left_out", round4_array(c.de_left_out));
    comparison.set("per_patch", per_patch);
    root.set("comparison", comparison);
    root.set("matrix_full", named_json(setup, c.own.data()));
    root.set("matrix_standard_error", named_json(setup, c.jack.data()));
    root.set("matrix_target_spread", named_json(setup, c.spread.data()));
    JVal by_target = JVal::obj();
    for (std::size_t ci = 0; ci < c.cases.size(); ++ci) {
        by_target.set((*r.targets)[ci + 1], named_json(setup, c.cases[ci].data()));
    }
    root.set("matrix_by_target", by_target);
    const double dk = compiled_check(r, c.sliders.data(), c.gain);
    if (compiled_passed != nullptr) *compiled_passed = dk <= kCompiledTol;
    JVal compiled = JVal::obj();
    compiled.set("max_dk", JVal::jnum(dk));
    compiled.set("passed", JVal::jbool(dk <= kCompiledTol));
    root.set("compiled_check", compiled);
    return dump_jval(root);
}

void fill_common_outcome(const ColourMatrixRoll& r, const double* sliders, double gain,
                         ColourMatrixOutcome& out) {
    const RouteSetup& setup = *r.setup;
    out.va = r.va;
    out.a = r.a;
    out.sliders.assign(sliders, sliders + 6);
    out.frame_gain_unrounded = gain;
    double M[9];
    matrix_3x3(sliders, M);
    out.node_b_matrix.assign(M, M + 9);
    const std::vector<double> k =
        colour_matrix_k_out(setup, r.a.data(), kRoutePatches, r.va, gain, sliders);
    out.chart_lab.assign(3 * kRoutePatches, 0.0);
    RouteWorkspace ws;
    setup.lab_of_matrix_cube(*r.cube, k.data(), kRoutePatches, out.chart_lab.data(), ws);
}

std::string full_json(const ColourMatrixRoll& r, const ColourMatrixRequest& req, double strength,
                      const std::string& use, ColourMatrixOutcome& out) {
    const RouteSetup& setup = *r.setup;
    const double zero[6] = {0.0, 0.0, 0.0, 0.0, 0.0, 0.0};
    const double* base = use == "own" ? req.full.data() : zero;
    double sliders[6];
    for (int j = 0; j < 6; ++j) {
        sliders[j] = setup.round_value(kOffd[j], base[j] * strength);
    }
    RouteWorkspace ws;
    const double gain = gain_for(r, sliders, r.target_lab->data(), ws);
    fill_common_outcome(r, sliders, gain, out);
    const int stock_index = stock_menu_index(setup);
    JVal root = JVal::obj();
    JVal settings = JVal::obj();
    settings.set("node_A_density_crosstalk",
                 show_controls(setup, "xt", 'a', r.va, nullptr, stock_index));
    settings.set("print_adjustment",
                 show_controls(setup, "pa", 'c', r.va, nullptr, stock_index));
    settings.set("node_B_density_crosstalk",
                 show_controls(setup, "xt", 'b', r.va, sliders, stock_index));
    root.set("settings", settings);
    root.set("chart_frame_gain", JVal::jnum(py_round4(gain)));
    root.set("matrix_used", JVal::jstr(use));
    JVal warnings = JVal::arr();
    const RouteControl& gain_ctl = setup.control("gain");
    if (!(gain_ctl.min <= gain && gain <= gain_ctl.max)) {
        warnings.push(JVal::jstr(
            fmt("EXPOSURE: the chart frame needs Gain %.3f, outside the slider.", gain)));
    }
    root.set("warnings", warnings);
    const double dk = compiled_check(r, sliders, gain);
    out.compiled_passed = dk <= kCompiledTol;
    JVal compiled = JVal::obj();
    compiled.set("max_dk", JVal::jnum(dk));
    compiled.set("passed", JVal::jbool(dk <= kCompiledTol));
    root.set("compiled_check", compiled);
    return dump_jval(root);
}

}  // namespace

std::vector<double> colour_matrix_node2a_k(const RouteSetup& setup, const double* K, std::size_t n,
                                     const std::vector<double>& va) {
    std::vector<double> out(3 * n, 0.0);
    if (n == 0) return out;
    if (K == nullptr) throw std::invalid_argument("colour_matrix_node2a_k: K is null");
    // basis "off": Sn = N = I, so M = C.
    double M[9];
    for (std::size_t i = 0; i < 9; ++i) M[i] = params_value(setup, va, kMatrixNames[i]);
    const double pivot = setup.pivot();
    std::vector<double> din(3 * n), tmp(3 * n);
    for (std::size_t i = 0; i < 3 * n; ++i) din[i] = K[i] - pivot;
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasTrans, static_cast<int>(n), 3, 3, 1.0,
                din.data(), 3, M, 3, 0.0, tmp.data(), 3);
    for (std::size_t i = 0; i < 3 * n; ++i) out[i] = pivot + tmp[i];
    return out;
}

std::vector<double> colour_matrix_k_out(const RouteSetup& setup, const double* a, std::size_t n,
                                  const std::vector<double>& va, double gain,
                                  const double* sliders) {
    if (n == 0) return std::vector<double>();
    if (a == nullptr || sliders == nullptr) {
        throw std::invalid_argument("colour_matrix_k_out: input is null");
    }
    const double trim[3] = {params_value(setup, va, kTrim[0]),
                            params_value(setup, va, kTrim[1]),
                            params_value(setup, va, kTrim[2])};
    std::vector<double> k(3 * n);
    transform_rows(setup, a, n, gain, trim, k.data());
    std::vector<double> out(3 * n);
    apply_matrix(n, k.data(), sliders, setup.pivot(), out.data());
    return out;
}

// The table entry a request names, or ColourMatrixUnavailable carrying
// colour_matrix.py Roll's message for a table the route does not offer.
std::pair<std::string, std::string> chosen_table(const RouteSetup& setup,
                                                 const std::string& key) {
    const std::vector<std::pair<std::string, std::string>> tables = colour_matrix_tables(setup);
    for (const auto& table : tables) {
        if (table.first == key) return table;
    }
    std::string offered;
    for (std::size_t i = 0; i < tables.size(); ++i) {
        if (i) offered += ", ";
        offered += tables[i].first + " (" + tables[i].second + ")";
    }
    throw ColourMatrixUnavailable(fmt("no %s print table for %s on paper %s; the paper's tables are %s",
                                      key.c_str(), setup.stock().c_str(), setup.paper().c_str(),
                                      offered.c_str()));
}

ColourMatrixOutcome run_colour_matrix(const RouteSetup& setup, const ModelPack& model_pack,
                                      const std::string& project_root,
                                      const ColourMatrixRequest& request,
                                      const std::function<void()>& check_cancel) {
    {
        const RouteControl& g = setup.control("gamma");
        if (!(g.min <= request.gamma && request.gamma <= g.max)) {
            throw RouteAbort(fmt("ABORT: --gamma %g lies outside the %s range %g..%g",
                                 request.gamma, g.label.c_str(), g.min, g.max));
        }
        if (std::fabs(std::rint(request.gamma / g.step) * g.step - request.gamma) > 1e-9) {
            throw RouteAbort(fmt("ABORT: --gamma %g is not a multiple of the slider step %g",
                                 request.gamma, g.step));
        }
    }
    if (request.matrix != "own" && request.matrix != "off") {
        throw std::invalid_argument("matrix must be \"own\" or \"off\"");
    }
    if (!(request.strength >= 0.0 && request.strength <= 1.0)) {
        throw std::invalid_argument("strength lies between 0 and 1");
    }
    if (colour_matrix_file_name(request.table).empty()) {
        throw std::invalid_argument("table must be \"own\", \"sp3000\" or \"premier\"");
    }
    const std::pair<std::string, std::string> wanted = chosen_table(setup, request.table);
    const RouteSetup::MatrixTable* table = setup.matrix_table(request.table);
    const std::string expected_cube = fmt("%s_%s_DisplayP3.cube", setup.prefix().c_str(),
                                          wanted.second.c_str());
    if (table == nullptr) {
        throw ColourMatrixUnavailable(fmt("no print table cube for %s on %s: %s",
                                          setup.stock().c_str(), wanted.second.c_str(),
                                          expected_cube.c_str()));
    }
    {
        std::error_code ec;
        const fs::path full = fs::path(project_root) / fs::path(table->cube_path);
        if (!fs::is_regular_file(full, ec)) {
            throw ColourMatrixUnavailable(fmt("no print table cube for %s on %s: %s",
                                              setup.stock().c_str(), wanted.second.c_str(),
                                              expected_cube.c_str()));
        }
    }
    // Read the table cube here: the fits below share the setup across threads.
    const Cube& cube = setup.matrix_cube(request.table);
    const ColourMatrixRoll r =
        build_roll(setup, model_pack, project_root, request, *table, cube, check_cancel);
    ColourMatrixOutcome out;
    if (request.has_full) {
        if (request.full.size() != 6) {
            throw std::invalid_argument("full must hold six sliders in OFFD order");
        }
        out.json = full_json(r, request, request.strength, request.matrix, out);
        return out;
    }
    const ColourMatrixCalibrated c = calibrate(r, request.strength, request.matrix, check_cancel);
    out.json = result_json(r, request, c, request.strength, request.matrix, &out.compiled_passed);
    fill_common_outcome(r, c.sliders.data(), c.gain, out);
    out.own_raw = c.own_raw;
    out.cases_raw = c.cases_raw;
    out.folds_raw = c.folds_raw;
    out.clear_gain = c.clear;
    out.diff = c.diff;
    out.diff_se = c.diff_se;
    return out;
}

std::string run_colour_matrix_request(const std::string& request_json,
                                const std::function<void()>& check_cancel) {
    const JsonValue doc = parse_json(request_json);
    if (doc.kind != JsonValue::Kind::Object) {
        throw std::invalid_argument("colour matrix request is not a JSON object");
    }
    auto str_field = [&](const char* key, bool required, const char* fallback) -> std::string {
        const JsonValue* v = doc.find(key);
        if (v == nullptr) {
            if (required) throw std::invalid_argument(std::string("request missing ") + key);
            return fallback;
        }
        if (v->kind != JsonValue::Kind::String) {
            throw std::invalid_argument(std::string("request field ") + key +
                                        " is not a string");
        }
        return v->string;
    };
    auto num_field = [&](const char* key, bool required, double fallback) -> double {
        const JsonValue* v = doc.find(key);
        if (v == nullptr) {
            if (required) throw std::invalid_argument(std::string("request missing ") + key);
            return fallback;
        }
        if (v->kind == JsonValue::Kind::Int) return static_cast<double>(v->integer);
        if (v->kind == JsonValue::Kind::Double) return v->number;
        throw std::invalid_argument(std::string("request field ") + key +
                                    " is not a number");
    };
    const std::string setup_pack = str_field("setup_pack", true, "");
    const std::string model_pack = str_field("model_pack", true, "");
    const std::string project_root = str_field("project_root", true, "");
    ColourMatrixRequest req;
    req.gamma = num_field("gamma", false, std::numeric_limits<double>::quiet_NaN());
    req.gain = num_field("gain", false, 0.0);
    if (const JsonValue* tg = doc.find("target_gamma")) {
        if (tg->kind == JsonValue::Kind::Int) {
            req.target_gamma = static_cast<double>(tg->integer);
            req.has_target_gamma = true;
        } else if (tg->kind == JsonValue::Kind::Double) {
            req.target_gamma = tg->number;
            req.has_target_gamma = true;
        } else if (tg->kind != JsonValue::Kind::Null) {
            throw std::invalid_argument("request field target_gamma is not a number");
        }
    }
    req.strength = num_field("strength", false, 1.0);
    req.matrix = str_field("matrix", false, "own");
    req.table = str_field("table", false, "own");
    req.chart = str_field("chart", false, "");
    req.light = str_field("light", false, "daylight");

    const JsonValue* md = doc.find("measured_D");
    if (md == nullptr || md->kind != JsonValue::Kind::Array ||
        md->array.size() != kRoutePatches) {
        throw std::invalid_argument("measured_D must hold 24 patch rows");
    }
    req.measured_D.assign(3 * kRoutePatches, std::numeric_limits<double>::quiet_NaN());
    for (std::size_t p = 0; p < kRoutePatches; ++p) {
        const JsonValue& row = md->array[p];
        if (row.kind == JsonValue::Kind::Null) continue;
        if (row.kind != JsonValue::Kind::Array || row.array.size() != 3) {
            throw std::invalid_argument("measured_D row is not three values");
        }
        for (int c = 0; c < 3; ++c) {
            const JsonValue& e = row.array[static_cast<std::size_t>(c)];
            if (e.kind == JsonValue::Kind::Null) continue;
            if (e.kind == JsonValue::Kind::Int) {
                req.measured_D[3 * p + static_cast<std::size_t>(c)] =
                    static_cast<double>(e.integer);
            } else if (e.kind == JsonValue::Kind::Double) {
                req.measured_D[3 * p + static_cast<std::size_t>(c)] = e.number;
            } else {
                throw std::invalid_argument("measured_D value is not a number or null");
            }
        }
    }
    const JsonValue* us = doc.find("usable");
    if (us == nullptr || us->kind != JsonValue::Kind::Array ||
        us->array.size() != kRoutePatches) {
        throw std::invalid_argument("usable must hold 24 flags");
    }
    req.usable.assign(kRoutePatches, 0);
    for (std::size_t p = 0; p < kRoutePatches; ++p) {
        const JsonValue& e = us->array[p];
        if (e.kind == JsonValue::Kind::Bool) req.usable[p] = e.boolean ? 1 : 0;
        else if (e.kind == JsonValue::Kind::Int) req.usable[p] = e.integer != 0 ? 1 : 0;
        else throw std::invalid_argument("usable flag is not a boolean");
    }
    if (const JsonValue* full = doc.find("full")) {
        if (full->kind != JsonValue::Kind::Array || full->array.size() != 6) {
            throw std::invalid_argument("full must hold six numbers in OFFD order");
        }
        req.has_full = true;
        req.full.resize(6);
        for (std::size_t j = 0; j < 6; ++j) {
            const JsonValue& e = full->array[j];
            if (e.kind == JsonValue::Kind::Int) req.full[j] = static_cast<double>(e.integer);
            else if (e.kind == JsonValue::Kind::Double) req.full[j] = e.number;
            else throw std::invalid_argument("full slider is not a number");
        }
    }
    RouteSetup setup = RouteSetup::load(setup_pack, project_root);
    if (std::isnan(req.gamma)) {
        req.gamma = 1.0;  // route_c41.default_gamma: 1.0 on every paper
    }
    setup.configure_options(true, req.gamma, req.gain);
    if (req.has_target_gamma && std::isfinite(req.target_gamma)) {
        setup.set_target_gamma(req.target_gamma);
    }
    const ModelPack mp = load_model_pack(model_pack);
    try {
        return run_colour_matrix(setup, mp, project_root, req, check_cancel).json;
    } catch (const ColourMatrixUnavailable& e) {
        JVal reply = JVal::obj();
        reply.set("unavailable", JVal::jstr(e.what()));
        return dump_jval(reply);
    }
}

std::vector<std::pair<std::string, std::string>> colour_matrix_tables(
    const RouteSetup& setup) {
    if (setup.paper() == "Minilab" || setup.paper() == "MinilabSP3000") {
        return {{"own", "Minilab"}, {"sp3000", "MinilabSP3000"}};
    }
    if (setup.paper() == "PortraEndura") {
        return {{"own", "PortraEndura"}, {"premier", "EnduraPremier"}};
    }
    return {{"own", setup.paper()}};
}

std::string colour_matrix_file_name(const std::string& key) {
    static const std::pair<const char*, const char*> kOutput[] = {
        {"own", "matrix"}, {"sp3000", "matrix_sp3000"}, {"premier", "matrix_premier"}};
    for (const auto& entry : kOutput) {
        if (key == entry.first) return std::string(entry.second) + ".json";
    }
    return std::string();
}

std::string colour_matrix_unavailable_reason(const RouteSetup& setup,
                                             const ModelPack& model_pack,
                                             const ColourMatrixRequest& request,
                                             bool* compiled_passed,
                                             const std::function<void()>& check_cancel,
                                             std::string* result_json) {
    try {
        const ColourMatrixOutcome out =
            run_colour_matrix(setup, model_pack, setup.engine_root(), request, check_cancel);
        if (compiled_passed != nullptr) *compiled_passed = out.compiled_passed;
        if (result_json != nullptr) *result_json = out.json;
        return std::string();
    } catch (const ColourMatrixUnavailable& e) {
        return e.what();
    }
}

}  // namespace scancore
