#include "scancore/calibrate.hpp"
#include "scancore/calibrate_full.hpp"
#include "scancore/dctl_f32.hpp"
#include "../Anchor/PythonJson.hpp"

#ifndef ACCELERATE_NEW_LAPACK
#define ACCELERATE_NEW_LAPACK
#endif
#ifndef ACCELERATE_LAPACK_ILP64
#define ACCELERATE_LAPACK_ILP64
#endif
#include <Accelerate/Accelerate.h>

#include <algorithm>
#include <atomic>
#include <charconv>
#include <chrono>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <functional>
#include <limits>
#include <map>
#include <set>
#include <stdexcept>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "../parallel.hpp"
#include "scancore/colour_matrix.hpp"
#include "scancore/ecn2.hpp"
#include "scancore/film.hpp"
#include "scancore/fit.hpp"
#include "scancore/fit_stages.hpp"
#include "scancore/io.hpp"
#include "scancore/roll.hpp"
#include "scancore/spectra.hpp"

namespace scancore {
namespace {

namespace fs = std::filesystem;
constexpr double kQuadrantSpreadD = 0.02;

std::string fmt(const char* format, ...) __attribute__((format(printf, 1, 2)));
std::string fmt(const char* format, ...) {
    va_list ap;
    va_start(ap, format);
    char stack[2048];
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

std::string py_str(const std::string& s) {
    const bool has_single = s.find('\'') != std::string::npos;
    const bool has_double = s.find('"') != std::string::npos;
    const char quote = (has_single && !has_double) ? '"' : '\'';
    std::string out(1, quote);
    for (char ch : s) {
        if (ch == quote) { out.push_back('\\'); out.push_back(quote); }
        else if (ch == '\\') out += "\\\\";
        else if (ch == '\n') out += "\\n";
        else if (ch == '\r') out += "\\r";
        else if (ch == '\t') out += "\\t";
        else out.push_back(ch);
    }
    out.push_back(quote);
    return out;
}

// Python repr() of a JSON-decoded value (for str(anchor) in report.json).
std::string py_repr_json(const JsonValue& v) {
    switch (v.kind) {
        case JsonValue::Kind::Null: return "None";
        case JsonValue::Kind::Bool: return v.boolean ? "True" : "False";
        case JsonValue::Kind::Int: return std::to_string(v.integer);
        case JsonValue::Kind::Double: return py_float_repr(v.number);
        case JsonValue::Kind::String: return py_str(v.string);
        case JsonValue::Kind::Array: {
            std::string out = "[";
            for (std::size_t i = 0; i < v.array.size(); ++i) {
                if (i) out += ", ";
                out += py_repr_json(v.array[i]);
            }
            return out + "]";
        }
        case JsonValue::Kind::Object: {
            std::string out = "{";
            bool first = true;
            for (const std::string& key : v.keys) {
                if (!first) out += ", ";
                first = false;
                out += py_str(key) + ": " + py_repr_json(*v.find(key));
            }
            return out + "}";
        }
    }
    return "None";
}

std::string py_str_json_top(const JsonValue& v) {
    if (v.kind == JsonValue::Kind::String) return v.string;
    return py_repr_json(v);
}

// Ordered JSON value writer matching json.dumps of jsonable() (non-finite ->
// null, Python float repr for numbers).
struct OJson {
    enum class Kind { Null, Bool, Int, Double, String, Array, Object };
    Kind kind = Kind::Null;
    bool boolean = false;
    long long integer = 0;
    double number = 0.0;
    std::string string;
    std::vector<OJson> array;
    std::vector<std::pair<std::string, OJson>> object;

    static OJson null() { return OJson(); }
    static OJson jbool(bool b) { OJson o; o.kind = Kind::Bool; o.boolean = b; return o; }
    static OJson jint(long long i) { OJson o; o.kind = Kind::Int; o.integer = i; return o; }
    static OJson jnum(double d) {
        if (!std::isfinite(d)) return OJson();
        OJson o; o.kind = Kind::Double; o.number = d; return o;
    }
    static OJson jstr(const std::string& s) { OJson o; o.kind = Kind::String; o.string = s; return o; }
    static OJson arr() { OJson o; o.kind = Kind::Array; return o; }
    static OJson obj() { OJson o; o.kind = Kind::Object; return o; }
    OJson& set(const std::string& key, OJson value) {
        object.emplace_back(key, std::move(value));
        return object.back().second;
    }
    void push(OJson value) { array.push_back(std::move(value)); }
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

void dump_ojson(const OJson& v, std::string& out) {
    switch (v.kind) {
        case OJson::Kind::Null: out += "null"; break;
        case OJson::Kind::Bool: out += v.boolean ? "true" : "false"; break;
        case OJson::Kind::Int: out += std::to_string(v.integer); break;
        case OJson::Kind::Double: out += py_float_repr(v.number); break;
        case OJson::Kind::String: out += json_escape(v.string); break;
        case OJson::Kind::Array: {
            out += "[";
            for (std::size_t i = 0; i < v.array.size(); ++i) {
                if (i) out += ", ";
                dump_ojson(v.array[i], out);
            }
            out += "]";
            break;
        }
        case OJson::Kind::Object: {
            out += "{";
            for (std::size_t i = 0; i < v.object.size(); ++i) {
                if (i) out += ", ";
                out += json_escape(v.object[i].first);
                out += ": ";
                dump_ojson(v.object[i].second, out);
            }
            out += "}";
            break;
        }
    }
}

std::string dump_ojson(const OJson& v) {
    std::string out;
    dump_ojson(v, out);
    return out;
}

OJson oj_numbers(const double* v, std::size_t n) {
    OJson a = OJson::arr();
    for (std::size_t i = 0; i < n; ++i) a.push(OJson::jnum(v[i]));
    return a;
}
OJson oj_numbers(const std::vector<double>& v) { return oj_numbers(v.data(), v.size()); }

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

struct Event {
    bool progress = false;
    int k = 0, n = 0;
    std::string text;
    bool step = true;
    std::string line;
};

struct RunContext {
    std::vector<Event> events;
    ProgressCallback progress_cb;
    std::function<bool()> cancel;
    std::atomic<bool> stopped{false};
    void check_cancel() const {
        if (stopped.load() || (cancel && cancel())) {
            const_cast<RunContext*>(this)->stopped.store(true);
            throw CalibrationCancelled();
        }
    }
    static std::string render_progress(int k, int n, const std::string& text, bool step) {
        return fmt(step ? "[%d/%d] %s" : "  (%d/%d) %s", k, n, text.c_str());
    }
    void progress(int k, int n, const std::string& text, bool step) {
        check_cancel();
        Event e;
        e.progress = true;
        e.k = k;
        e.n = n;
        e.text = text;
        e.step = step;
        e.line = render_progress(k, n, text, step);
        events.push_back(e);
        if (progress_cb) progress_cb(k, n, text, step);
        check_cancel();
    }
    void say(const std::string& line) {
        check_cancel();
        Event e;
        e.progress = false;
        e.line = line;
        events.push_back(e);
        if (progress_cb) progress_cb(-1, 0, line, false);
        check_cancel();
    }
    // Signals the point where chart_check.png is written: after
    // extraction and the exclude checks, before the Neutral 5 and light checks.
    void chart_check_point() {
        check_cancel();
        if (progress_cb) progress_cb(-2, 0, std::string(), false);
        check_cancel();
    }
    void print_block_lines(const std::string& text) {
        // print(text): split on newlines, keeping a trailing empty line when
        // text ends with a newline.
        std::size_t start = 0;
        while (true) {
            const std::size_t nl = text.find('\n', start);
            if (nl == std::string::npos) {
                say(text.substr(start));
                break;
            }
            say(text.substr(start, nl - start));
            start = nl + 1;
            if (start == text.size()) {
                say("");
                break;
            }
        }
    }
};

struct Request {
    std::string roll_dir, chart, stock, sensor, paper, light, out, project, pack;
    std::string base, jobs_line;
    bool has_paper = false, has_exposure = false, has_grey_lift = false;
    double exposure = 0.0, gamma = 1.0, gain = 0.0, window = 0.45;
    std::string grey_lift;
    bool no_locus = false, crosstalk = false, no_roll_pass = false;
    bool no_batch_jac = false, preview_only = false;
    int jobs = 0;  // 0 = null
    std::vector<int> exclude;
    std::vector<std::string> corners;
};

const JsonValue* find_key(const JsonValue& obj, const char* key) {
    if (obj.kind != JsonValue::Kind::Object) return nullptr;
    return obj.find(key);
}

std::string req_string(const JsonValue& obj, const char* key, const char* what, bool required,
                       const std::string& fallback = std::string()) {
    const JsonValue* v = find_key(obj, key);
    if (v == nullptr || v->kind == JsonValue::Kind::Null) {
        if (required) throw std::invalid_argument(std::string("request: missing ") + key);
        return fallback;
    }
    if (v->kind != JsonValue::Kind::String) {
        throw std::invalid_argument(std::string("request: ") + key + " must be a string");
    }
    (void)what;
    return v->string;
}

bool req_bool(const JsonValue& obj, const char* key, bool fallback) {
    const JsonValue* v = find_key(obj, key);
    if (v == nullptr || v->kind == JsonValue::Kind::Null) return fallback;
    if (v->kind == JsonValue::Kind::Bool) return v->boolean;
    if (v->kind == JsonValue::Kind::Int) return v->integer != 0;
    if (v->kind == JsonValue::Kind::Double) return v->number != 0.0;
    throw std::invalid_argument(std::string("request: ") + key + " must be a bool");
}

double req_number(const JsonValue& obj, const char* key, double fallback) {
    const JsonValue* v = find_key(obj, key);
    if (v == nullptr || v->kind == JsonValue::Kind::Null) return fallback;
    if (v->kind == JsonValue::Kind::Int) return static_cast<double>(v->integer);
    if (v->kind == JsonValue::Kind::Double) return v->number;
    throw std::invalid_argument(std::string("request: ") + key + " must be a number");
}

std::string corners_item(const JsonValue& item) {
    if (item.kind == JsonValue::Kind::String) return item.string;
    if (item.kind == JsonValue::Kind::Array && item.array.size() == 2) {
        auto num = [](const JsonValue& v) {
            if (v.kind == JsonValue::Kind::Int) return static_cast<double>(v.integer);
            if (v.kind == JsonValue::Kind::Double) return v.number;
            throw std::invalid_argument("request: corners numbers expected");
        };
        return py_float_repr(num(item.array[0])) + "," + py_float_repr(num(item.array[1]));
    }
    throw std::invalid_argument("request: corners must be X,Y strings or pairs");
}

Request parse_request(const std::string& text) {
    // Python's json.loads extensions: non-finite option values arrive as
    // NaN and Infinity tokens.
    const JsonValue j = anchor_internal::parse_json_python(text);
    if (j.kind != JsonValue::Kind::Object) throw std::invalid_argument("request: expected an object");
    Request r;
    r.roll_dir = req_string(j, "roll_dir", "roll_dir", true);
    r.chart = req_string(j, "chart", "chart", true);
    r.stock = req_string(j, "stock", "stock", true);
    r.sensor = req_string(j, "sensor", "sensor", true);
    if (const JsonValue* p = find_key(j, "paper")) {
        if (p->kind != JsonValue::Kind::Null) {
            if (p->kind != JsonValue::Kind::String) throw std::invalid_argument("request: paper must be a string");
            r.paper = p->string;
            r.has_paper = true;
        }
    }
    r.window = req_number(j, "window", 0.45);
    r.light = req_string(j, "light", "light", false, "daylight");
    r.gamma = req_number(j, "gamma", 1.0);
    r.gain = req_number(j, "gain", 0.0);
    if (const JsonValue* m = find_key(j, "exposure")) {
        if (m->kind == JsonValue::Kind::Int) { r.exposure = static_cast<double>(m->integer); r.has_exposure = true; }
        else if (m->kind == JsonValue::Kind::Double) { r.exposure = m->number; r.has_exposure = true; }
        else if (!m->is_null()) throw std::invalid_argument("request: exposure must be a number or null");
    }
    if (const JsonValue* g = find_key(j, "grey_lift")) {
        if (g->kind == JsonValue::Kind::String) { r.grey_lift = g->string; r.has_grey_lift = true; }
        else if (!g->is_null()) throw std::invalid_argument("request: grey_lift must be a string or null");
    }
    r.no_locus = req_bool(j, "no_locus", false);
    r.crosstalk = req_bool(j, "crosstalk", false);
    r.out = req_string(j, "out", "out", false, "");
    r.no_roll_pass = req_bool(j, "no_roll_pass", false);
    r.no_batch_jac = req_bool(j, "no_batch_jac", false);
    r.preview_only = req_bool(j, "preview_only", false);
    if (const JsonValue* jobs = find_key(j, "jobs")) {
        if (!jobs->is_null()) {
            if (jobs->kind == JsonValue::Kind::Int) r.jobs = static_cast<int>(jobs->integer);
            else if (jobs->kind == JsonValue::Kind::Double) r.jobs = static_cast<int>(jobs->number);
            else throw std::invalid_argument("request: jobs must be an integer");
        }
    }
    if (const JsonValue* ex = find_key(j, "exclude")) {
        if (!ex->is_null()) {
            if (ex->kind != JsonValue::Kind::Array) throw std::invalid_argument("request: exclude must be an array");
            for (const JsonValue& item : ex->array) {
                if (item.kind == JsonValue::Kind::Int) r.exclude.push_back(static_cast<int>(item.integer));
                else if (item.kind == JsonValue::Kind::Double) r.exclude.push_back(static_cast<int>(item.number));
                else throw std::invalid_argument("request: exclude items must be integers");
            }
        }
    }
    const JsonValue* corners = find_key(j, "corners");
    if (corners == nullptr || corners->kind != JsonValue::Kind::Array) {
        throw std::invalid_argument("request: corners must be an array");
    }
    for (const JsonValue& item : corners->array) r.corners.push_back(corners_item(item));
    const char* pack_keys[] = {"pack", "pack_dir", "packs", "pack_folder", "pack_path", "packs_dir"};
    for (const char* key : pack_keys) {
        const JsonValue* v = find_key(j, key);
        if (v != nullptr && v->kind == JsonValue::Kind::String) { r.pack = v->string; break; }
    }
    const char* project_keys[] = {"project", "project_root", "engine_root", "project_dir", "project_path", "root"};
    for (const char* k : project_keys) {
        const JsonValue* v = find_key(j, k);
        if (v != nullptr && v->kind == JsonValue::Kind::String) { r.project = v->string; break; }
    }
    if (r.project.empty()) {
        if (const char* env = std::getenv("FILMSCAN_PROJECT")) r.project = env;
    }
    // The job's working folder (data/sensors): relative request paths are
    // resolved against it; the job chdirs there.
    r.base = req_string(j, "base", "base", false, "");
    // The "jobs:" report line, printed after analysis_main's option
    // checks.
    r.jobs_line = req_string(j, "jobs_line", "jobs_line", false, "");
    return r;
}

std::string norm_root(const std::string& project) {
    if (project.empty()) throw std::invalid_argument("request: project root missing");
    std::error_code ec;
    fs::path p = fs::absolute(fs::path(project), ec);
    if (ec) p = fs::path(project);
    return p.lexically_normal().string();
}

std::string find_pack_dir(const std::string& pack_root, const std::vector<std::string>& rels,
                          const std::string& format) {
    auto good = [&](const fs::path& p) {
        if (!fs::is_regular_file(p / "manifest.json")) return false;
        if (format.empty()) return true;
        std::ifstream in(p / "manifest.json");
        std::string text((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
        try {
            const JsonValue m = parse_json(text);
            if (m.kind == JsonValue::Kind::Object) {
                const JsonValue* f = m.find("format");
                if (f == nullptr) return false;
                if (f->kind == JsonValue::Kind::String) return f->string == format;
                if (f->kind == JsonValue::Kind::Int && format == "2") return f->integer == 2;
            }
        } catch (...) {
        }
        return false;
    };
    if (!pack_root.empty()) {
        fs::path base(pack_root);
        if (good(base)) return base.string();
        for (const std::string& rel : rels) {
            fs::path p = base / rel;
            if (good(p)) return p.string();
        }
        fs::path cand = base / (rels.empty() ? "" : rels.front());
        return cand.string();
    }
    throw std::runtime_error("calibration pack folder missing in request");
}

std::string pack_rel_join(const std::string& camera, const std::string& stock, const std::string& leaf) {
    return camera + "/" + stock + "/" + leaf;
}

const char* kEcn2Stocks[4] = {"50D", "250D", "200T", "500T"};
const char* kC41Stocks[12] = {"portra400", "portra160", "ektar100", "gold200", "ultramax400",
                              "proimage100", "portra800", "fujifilm400", "fujifilm200",
                              "fujicolor100", "superiapremium400", "pro400h"};

bool is_c41_stock(const std::string& s) {
    for (const char* k : kC41Stocks) if (s == k) return true;
    return false;
}
bool is_ecn2_stock(const std::string& s) {
    for (const char* k : kEcn2Stocks) if (s == k) return true;
    return false;
}

void require_crosstalk(const std::string& root) {
    const std::string p = (fs::path(root) / "dctl/experimental/Density Crosstalk ADX16.dctl").string();
    if (!fs::is_regular_file(p)) {
        throw RouteAbort("ABORT: " + fmt("the experimental crosstalk node needs %s, which this checkout does not carry",
                                          p.c_str()));
    }
}

std::string route_of_or_fail(const std::string& stock) {
    if (is_c41_stock(stock)) return "c41";
    if (is_ecn2_stock(stock)) return "ecn2";
    std::string c41, ecn2;
    for (int i = 0; i < 12; ++i) { if (i) c41 += ", "; c41 += kC41Stocks[i]; }
    for (int i = 0; i < 4; ++i) { if (i) ecn2 += ", "; ecn2 += kEcn2Stocks[i]; }
    throw RouteAbort("ABORT: " + fmt("unknown stock %s. C-41 stocks (portra_stocks.STOCKS): %s. "
                                     "ECN-2 stocks (v3_scene_engine.STOCKS): %s",
                                     py_str(stock).c_str(), c41.c_str(), ecn2.c_str()));
}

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

bool is_truthy(const JsonValue& v) {
    switch (v.kind) {
        case JsonValue::Kind::Null: return false;
        case JsonValue::Kind::Bool: return v.boolean;
        case JsonValue::Kind::Int: return v.integer != 0;
        case JsonValue::Kind::Double: return v.number != 0.0;
        case JsonValue::Kind::String: return !v.string.empty();
        case JsonValue::Kind::Array: return !v.array.empty();
        case JsonValue::Kind::Object: return !v.object.empty();
    }
    return false;
}

std::string case_label_str(const LightCase& c) {
    return fmt("%s / %s / %g nm", c.reference.c_str(), c.light.c_str(), c.cut);
}

std::string f2(double x, int n = 2) {
    if (!std::isfinite(x)) return "-";
    char buf[64];
    std::snprintf(buf, sizeof buf, "%.*f", n, x);
    return buf;
}

struct CaseData {
    bool has_error = false;
    std::string error;
    double exposure = 0.0;
    int usable = 0;
};

struct TakenPatch {
    int number = 0;
    std::string name;
    std::array<double, 3> scan_D{}, quadrant{};
    int nonpositive = 0;
    bool usable = false;
    std::vector<std::string> flags;
    Rect rect;
};

struct StageExtra {
    double rms_density = std::numeric_limits<double>::quiet_NaN();
    double rms_density_before = std::numeric_limits<double>::quiet_NaN();
    int n_outside = 0;
};

struct AltView {
    AlternativeRow row;
    std::vector<std::string> names;
};

struct AnalysisOutput {
    std::string json;
    int exit_code = 0;
};

// ---------------- settings and printing helpers ----------------

std::string c41_fval(const RouteControl& c, double v) {
    if (c.kind == RouteControl::Kind::ComboBox) {
        const long idx = static_cast<long>(v);
        if (idx >= 0 && static_cast<std::size_t>(idx) < c.labels.size()) return c.labels[static_cast<std::size_t>(idx)];
        throw std::out_of_range("combo index");
    }
    if (c.kind == RouteControl::Kind::CheckBox) return v != 0.0 ? "On" : "Off";
    const int decimals = std::max(0, static_cast<int>(std::nearbyint(-std::log10(c.step))));
    char buf[64];
    std::snprintf(buf, sizeof buf, "%.*f", decimals, v);
    return buf;
}

std::vector<double> values_from_dict(const CalibRoute& route, const JsonValue* values,
                                     bool use_defaults) {
    std::vector<double> out = route.defaults();
    if (use_defaults || values == nullptr || values->is_null()) return out;
    if (values->kind != JsonValue::Kind::Object) throw std::invalid_argument("values must be an object");
    const std::vector<std::string>& params = route.params();
    for (std::size_t i = 0; i < params.size(); ++i) {
        const JsonValue* v = values->find(params[i]);
        if (v == nullptr || v->is_null()) continue;
        if (v->kind == JsonValue::Kind::Int) out[i] = static_cast<double>(v->integer);
        else if (v->kind == JsonValue::Kind::Double) out[i] = v->number;
        else throw std::invalid_argument("values item must be a number");
    }
    return out;
}

OJson block_json(const BlockStats& b) {
    OJson o = OJson::obj();
    o.set("mean", OJson::jnum(b.mean));
    o.set("colours", OJson::jnum(b.colours));
    o.set("greys", OJson::jnum(b.greys));
    o.set("max", OJson::jnum(b.max));
    o.set("max_patch", b.max_patch >= 0 ? OJson::jint(b.max_patch) : OJson::null());
    return o;
}

OJson values_json(const CalibRoute& route, const std::vector<double>& values) {
    OJson o = OJson::obj();
    const std::vector<std::string>& params = route.params();
    for (std::size_t i = 0; i < params.size() && i < values.size(); ++i) {
        o.set(params[i], OJson::jnum(values[i]));
    }
    return o;
}

OJson flag_json(const std::vector<FlagRow>& flags) {
    OJson arr = OJson::arr();
    for (const FlagRow& f : flags) {
        OJson row = OJson::obj();
        row.set("flag", OJson::jstr(f.flag));
        row.set("where", OJson::jstr(f.where));
        row.set("detail", OJson::jstr(f.detail));
        arr.push(std::move(row));
    }
    return arr;
}

std::vector<std::string> at_limit_labels(const CalibRoute& route, const RouteStage& stage,
                                         const std::vector<std::string>& ids) {
    std::vector<std::string> out;
    for (const std::string& n : ids) {
        bool in_stage = false;
        for (const std::string& p : stage.params) if (p == n) in_stage = true;
        if (in_stage) out.push_back(route.control(n).label);
    }
    return out;
}

std::string join_strings(const std::vector<std::string>& v, const char* sep) {
    std::string out;
    for (std::size_t i = 0; i < v.size(); ++i) {
        if (i) out += sep;
        out += v[i];
    }
    return out;
}

std::string stage_mark_text(const StageRow& s, const std::string& rec_name) {
    std::string out;
    if (s.name == rec_name) out += "   <- recommended";
    if (!s.eligible) out += "   not eligible (underdetermined)";
    return out;
}

std::string block_max_patch_text(const BlockStats& b) {
    if (b.max_patch < 0) return "None";
    return std::to_string(b.max_patch);
}

std::array<std::string, 4> alternatives_cells(const CalibRoute& setup, const AltView& av) {
    const AlternativeRow& r = av.row;
    if (r.has_error) {
        return {r.group, r.name, "no target: " + r.error, "-"};
    }
    std::string shift_text = "-";
    if (r.has_fit && !av.names.empty()) {
        std::size_t best = 0;
        bool have = false;
        double best_val = 0.0;
        for (std::size_t k = 0; k < av.names.size(); ++k) {
            const double ratio = std::fabs(r.shift[k]) / setup.bracket_limit(av.names[k]);
            if (!have || ratio > best_val) { have = true; best_val = ratio; best = k; }
        }
        if (have) {
            const std::string label = setup.control(av.names[best]).label;
            shift_text = fmt("%s %+.3f", label.c_str(), r.shift[best]);
        }
    }
    return {r.group, r.name,
            fmt("%s (%d)", f2(r.target_max_de2000).c_str(), r.target_patch), shift_text};
}

void print_alternatives_lines(RunContext& ctx, const CalibRoute& setup,
                              const std::vector<AltView>& rows, const std::string& rec_name) {
    if (rows.empty()) return;
    ctx.print_block_lines("\nalternatives (central target under each alternative; " + rec_name +
                          " refitted, shifts against the same refit of the central target)");
    ctx.say(fmt("  %-16s %-42s %-24s %s", "group", "alternative",
                "target max dE2000 (patch)", "largest control shift"));
    for (const AltView& av : rows) {
        const auto cells = alternatives_cells(setup, av);
        ctx.say(fmt("  %-16s %-42s %-24s %s", cells[0].c_str(), cells[1].c_str(),
                    cells[2].c_str(), cells[3].c_str()));
    }
}

OJson alt_json(const AltView& av) {
    const AlternativeRow& r = av.row;
    OJson o = OJson::obj();
    o.set("group", OJson::jstr(r.group));
    o.set("name", OJson::jstr(r.name));
    if (r.has_error) {
        o.set("error", OJson::jstr(r.error));
        return o;
    }
    o.set("target_max_de2000", OJson::jnum(r.target_max_de2000));
    o.set("target_patch", OJson::jint(r.target_patch));
    if (r.has_fit) {
        o.set("n_patches", OJson::jint(static_cast<long long>(r.n_patches)));
        auto dict = [&](const std::vector<double>& v) {
            OJson d = OJson::obj();
            for (std::size_t k = 0; k < av.names.size() && k < v.size(); ++k)
                d.set(av.names[k], OJson::jnum(v[k]));
            return d;
        };
        o.set("values", dict(r.values));
        o.set("baseline", dict(r.baseline));
        o.set("shift", dict(r.shift));
    }
    return o;
}

OJson events_json(const std::vector<Event>& events) {
    OJson arr = OJson::arr();
    for (const Event& e : events) {
        OJson o = OJson::obj();
        if (e.progress) {
            o.set("type", OJson::jstr("progress"));
            o.set("k", OJson::jint(e.k));
            o.set("n", OJson::jint(e.n));
            o.set("text", OJson::jstr(e.text));
            o.set("step", OJson::jbool(e.step));
            o.set("line", OJson::jstr(e.line));
        } else {
            o.set("type", OJson::jstr("say"));
            o.set("text", OJson::jstr(e.line));
            o.set("line", OJson::jstr(e.line));
        }
        arr.push(std::move(o));
    }
    return arr;
}

void finish_event_fields(RunContext& ctx, OJson& out) {
    out.set("events", events_json(ctx.events));
    OJson lines = OJson::arr();
    for (const Event& e : ctx.events) lines.push(OJson::jstr(e.line));
    out.set("lines", std::move(lines));
}

}  // namespace

namespace {

// ----- C-41 chain for previews (same arithmetic as Calibrate.cpp) -----
RouteBasis basis_of_stage(const RouteStage& st) {
    return st.basis == "stock" ? RouteBasis::Stock : RouteBasis::Identity;
}

std::size_t param_index(const CalibRoute& route, const std::string& name) {
    const std::vector<std::string>& p = route.params();
    for (std::size_t i = 0; i < p.size(); ++i) if (p[i] == name) return i;
    throw std::out_of_range("unknown parameter: " + name);
}

void c41_curve_s_ext(const RouteSetup& setup, double x, double out[3]) {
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
    auto interp = [&](double h, const std::vector<double>& fp) {
        if (h <= g.front()) return fp.front();
        if (h >= g.back()) return fp.back();
        int lo = 0, hi = n - 1;
        while (hi - lo > 1) {
            const int mid = lo + ((hi - lo) >> 1);
            if (g[static_cast<std::size_t>(mid)] <= h) lo = mid;
            else hi = mid;
        }
        const double slope = (fp[static_cast<std::size_t>(hi)] - fp[static_cast<std::size_t>(lo)]) /
                             (g[static_cast<std::size_t>(hi)] - g[static_cast<std::size_t>(lo)]);
        return std::fma(slope, h - g[static_cast<std::size_t>(lo)], fp[static_cast<std::size_t>(lo)]);
    };
    double h = x;
    if (h < g.front()) h = g.front();
    if (h > g.back()) h = g.back();
    const double r = interp(h, R);
    const double b = interp(h, B);
    out[0] = x + r - h;
    out[1] = x;
    out[2] = x + b - h;
}

void full_c41_chain_k(const RouteSetup& setup, const double* K, std::size_t n, const double* values,
                 RouteBasis basis, bool clip, double* out) {
    static const char* const names[9] = {"cRR", "cRG", "cRB", "cGR", "cGG",
                                         "cGB", "cBR", "cBG", "cBB"};
    double C[9];
    for (int i = 0; i < 9; ++i) C[i] = values[param_index(setup, names[i])];
    static const double kIdentity[9] = {1, 0, 0, 0, 1, 0, 0, 0, 1};
    const double* S = basis == RouteBasis::Stock ? setup.basis_sn().data() : kIdentity;
    const double* N = basis == RouteBasis::Stock ? setup.basis_n().data() : kIdentity;
    double m1[9], M[9];
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, 3, 3, 3, 1.0, S, 3, C, 3, 0.0, m1, 3);
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, 3, 3, 3, 1.0, m1, 3, N, 3, 0.0, M, 3);
    const double pivot = setup.pivot();
    std::vector<double> din(3 * n), tmp(3 * n);
    for (std::size_t i = 0; i < 3 * n; ++i) din[i] = K[i] - pivot;
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasTrans, static_cast<int>(n), 3, 3, 1.0,
                din.data(), 3, M, 3, 0.0, tmp.data(), 3);
    const double gamma = setup.gamma();
    const double gain = setup.gain();
    const double trim[3] = {values[param_index(setup, "gainR")],
                            values[param_index(setup, "gainG")],
                            values[param_index(setup, "gainB")]};
    for (std::size_t r = 0; r < n; ++r) {
        double k2[3];
        for (int c = 0; c < 3; ++c) k2[c] = pivot + tmp[3 * r + static_cast<std::size_t>(c)];
        double pre[3];
        const bool fast = gamma == 1.0 && gain == 0.0 && trim[0] == 0.0 && trim[1] == 0.0 &&
                          trim[2] == 0.0;
        if (fast) {
            for (int c = 0; c < 3; ++c) pre[c] = k2[c];
        } else if (setup.curve_kind() == 0) {
            for (int c = 0; c < 3; ++c) pre[c] = (pivot + (k2[c] - pivot) * gamma) + gain;
        } else {
            const double g = k2[1];
            const double gout = (pivot + gamma * (g - pivot)) + gain;
            double s_out[3], s_in[3];
            c41_curve_s_ext(setup, gout, s_out);
            c41_curve_s_ext(setup, g, s_in);
            for (int c = 0; c < 3; ++c) pre[c] = s_out[c] + gamma * (k2[c] - s_in[c]);
        }
        for (int c = 0; c < 3; ++c) {
            const double v = pre[c] + trim[c];
            out[3 * r + static_cast<std::size_t>(c)] = clip ? (v < 0.0 ? 0.0 : (v > 1.0 ? 1.0 : v)) : v;
        }
    }
}

unsigned char round_u8(double e) {
    const double c = e < 0.0 ? 0.0 : (e > 1.0 ? 1.0 : e);
    const double rounded = std::nearbyint(c * 255.0);
    int iv = static_cast<int>(rounded);
    if (iv < 0) iv = 0;
    if (iv > 255) iv = 255;
    return static_cast<unsigned char>(iv);
}

void c41_render(const RouteSetup& setup, const float* px, std::size_t n, const double* values,
                RouteBasis basis, unsigned char* out) {
    if (n == 0) return;
    std::vector<double> ksm(3 * n);
    std::vector<double> kpts(3 * n);
    for (std::size_t i = 0; i < 3 * n; ++i) {
        double v = static_cast<double>(px[i]);
        if (v < 1e-6) v = 1e-6;
        double k = -std::log10(v) / setup.dmax();
        if (k < 0.0) k = 0.0;
        if (k > 1.0) k = 1.0;
        kpts[i] = k;
    }
    tetralerp_unit(setup.statusm_cube(), kpts.data(), n, ksm.data());
    std::vector<double> kk(3 * n);
    full_c41_chain_k(setup, ksm.data(), n, values, basis, true, kk.data());
    std::vector<double> outrgb(3 * n);
    for (std::size_t i = 0; i < 3 * n; ++i) kk[i] = kk[i] < 0.0 ? 0.0 : (kk[i] > 1.0 ? 1.0 : kk[i]);
    tetralerp_unit(setup.print_cube(), kk.data(), n, outrgb.data());
    for (std::size_t i = 0; i < 3 * n; ++i) out[i] = round_u8(outrgb[i]);
}

// C-41 light spec validation (colorchecker_calibration.light_set errors).
void validate_light_spec(const std::string& spec) {
    auto need_number = [&](const char* prefix, const char* name) {
        const std::string rest = spec.substr(2);
        char* end = nullptr;
        const double v = std::strtod(rest.c_str(), &end);
        (void)v;
        if (end == rest.c_str() || *end != '\0') {
            throw RouteAbort("ABORT: --light " + py_str(spec) + ": " + name + " needs a number");
        }
        (void)prefix;
    };
    if (spec == "daylight" || spec == "A") return;
    if (spec.rfind("D:", 0) == 0) { need_number("D:", "D:<CCT>"); return; }
    if (spec.rfind("P:", 0) == 0) { need_number("P:", "P:<CCT>"); return; }
    throw RouteAbort("ABORT: --light must be daylight, D:<CCT>, A or P:<CCT>");
}

// ---------------- shared chart-reading and flag stage ----------------

std::string read_file_text(const std::string& path) {
    std::ifstream in(path, std::ios::binary);
    if (!in) throw std::runtime_error("cannot open " + path);
    return std::string((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
}

struct Scene {
    int width = 0, height = 0;
    std::string frame_basename;
    std::string roll_anchor_text;
    Mat3 H{};
    PatchExtraction ex{};
    std::vector<double> D;       // 24 x 3 raw scanner densities
    std::vector<double> kin, K;  // 24 x 3
    std::vector<char> clipped;   // 24
    bool nodata[24]{};
    std::vector<char> excluded;
    std::vector<char> usable;
    std::array<std::vector<std::string>, 24> flags_by_patch;
    std::vector<FlagRow> flag_rows;
    std::vector<Rect> rects;
};

void add_patch_flag(Scene& sc, std::size_t p, const std::string& name, const std::string& detail) {
    sc.flags_by_patch[p].push_back(name);
    FlagRow row;
    row.flag = name;
    row.where = fmt("patch %d (%s)", static_cast<int>(p) + 1, patch_name(p).c_str());
    row.detail = detail;
    sc.flag_rows.push_back(std::move(row));
}

void load_scene(RunContext& ctx, const Request& req, const std::string& chart_path,
                const std::function<void(const double* D, std::vector<double>& kin,
                                         std::vector<double>& K, std::vector<char>& clipped,
                                         const std::function<void()>& check_cancel)>& measure,
                Scene& sc) {
    sc.frame_basename = fs::path(chart_path).filename().string();
    ctx.progress(1, 7, "Reading the chart frame " + sc.frame_basename, true);
    ExrImage img = read_exr_f32(chart_path);
    sc.width = img.width;
    sc.height = img.height;
    ctx.say(fmt("  %d x %d px", img.width, img.height));
    bool has_meta = false;
    JsonValue meta;
    const auto mit = img.header.find("capture_metadata");
    if (mit != img.header.end() && mit->second.type == "string") {
        std::string text = mit->second.string_value;
        while (!text.empty() && text.back() == '\0') text.pop_back();
        if (!text.empty()) {
            meta = parse_json(text);
            has_meta = true;
        }
    }
    bool anchor_ok = false;
    JsonValue anchor;
    if (has_meta && meta.kind == JsonValue::Kind::Object) {
        const JsonValue* a = meta.find("roll_anchor");
        if (a != nullptr && is_truthy(*a)) {
            anchor_ok = true;
            anchor = *a;
        }
    }
    if (!anchor_ok) {
        throw RouteAbort("ABORT: " + fmt("%s carries no roll_anchor in its capture_metadata (anchor not baked in)",
                                          sc.frame_basename.c_str()));
    }
    sc.roll_anchor_text = py_str_json_top(anchor);
    std::vector<Vec2> corners = parse_corners(req.corners);
    sc.H = grid_homography(corners);
    ctx.progress(2, 7, fmt("Extracting the 24 patches (window %g of the pitch)", req.window), true);
    const ChartImage image{img.height, img.width, img.rgb.data()};
    sc.ex = extract_patches(image, sc.H, req.window);
    sc.D.resize(24 * 3);
    for (std::size_t p = 0; p < 24; ++p) {
        for (int c = 0; c < 3; ++c) sc.D[3 * p + static_cast<std::size_t>(c)] = sc.ex.D[p][c];
    }
    measure(sc.D.data(), sc.kin, sc.K, sc.clipped, [&]() { ctx.check_cancel(); });
    ctx.check_cancel();

    for (std::size_t p = 0; p < 24; ++p) {
        sc.nodata[p] = !(std::isfinite(sc.ex.D[p][0]) && std::isfinite(sc.ex.D[p][1]) &&
                         std::isfinite(sc.ex.D[p][2]));
    }
    sc.excluded.assign(24, 0);
    for (int p : req.exclude) {
        if (p < 1 || p > 24) {
            throw RouteAbort("ABORT: " + fmt("--exclude %d is not a patch number", p));
        }
        sc.excluded[static_cast<std::size_t>(p - 1)] = 1;
    }
    sc.flags_by_patch = {};
    sc.flag_rows.clear();
    for (std::size_t p = 0; p < 24; ++p) {
        if (sc.nodata[p]) add_patch_flag(sc, p, "NO_DATA", "no positive sample in the window");
        if (sc.ex.nonpos[p]) {
            add_patch_flag(sc, p, "NONPOSITIVE",
                           fmt("%d samples <= 0 left out of the medians; patch excluded from every fit",
                               sc.ex.nonpos[p]));
        }
        if (sc.ex.outside[p]) {
            add_patch_flag(sc, p, "WINDOW_OUTSIDE",
                           fmt("a window corner lies more than %.2f grid units from the patch centre",
                               kWindowHalfMax));
        }
        const double qmax = nanmax3(sc.ex.Q[p].data());
        if (detail::check_quadrant(qmax)) {
            add_patch_flag(sc, p, "QUADRANT_SPREAD",
                           "quadrant medians span " + round_list(sc.ex.Q[p].data(), 3, 3) + " D (R G B)");
        }
        if (sc.clipped[p]) {
            add_patch_flag(sc, p, "CLIPPED",
                           "input k " + round_list(&sc.kin[3 * p], 3, 4) + " at 0 or 1");
        }
        if (sc.excluded[p]) add_patch_flag(sc, p, "EXCLUDED", "--exclude");
    }
    {
        const std::vector<std::string>& n5_flags = sc.flags_by_patch[kN5Patch];
        if (std::find(n5_flags.begin(), n5_flags.end(), "QUADRANT_SPREAD") != n5_flags.end()) {
            FlagRow row;
            row.flag = "N5_SPREAD";
            row.where = fmt("patch %d (%s)", kN5Patch + 1, patch_name(kN5Patch).c_str());
            row.detail = "quadrant medians span " + round_list(sc.ex.Q[kN5Patch].data(), 3, 3) +
                         fmt(" D (R G B), above %.2f D; Neutral 5 anchors every target and sets the exposure",
                             kQuadrantSpreadD);
            sc.flag_rows.push_back(std::move(row));
        }
    }
    sc.rects.assign(sc.ex.rects.begin(), sc.ex.rects.end());
}

}  // namespace

namespace {

std::string c41_basis_label(const RouteSetup& setup, const std::string& basis) {
    const RouteControl& c = setup.control("basis");
    if (basis != "stock") return c.labels.empty() ? std::string() : c.labels[0];
    std::string ident = "LB_";
    for (char ch : setup.stem()) ident.push_back(static_cast<char>(std::toupper(static_cast<unsigned char>(ch))));
    for (std::size_t i = 0; i < c.ids.size(); ++i) {
        if (c.ids[i] == ident && i < c.labels.size()) return c.labels[i];
    }
    throw std::runtime_error("layer basis " + ident + " absent from the basis control");
}

double c41_menu_index(const RouteControl& c, const std::string& ident) {
    for (std::size_t i = 0; i < c.ids.size(); ++i) {
        if (c.ids[i] == ident) return static_cast<double>(i);
    }
    throw std::runtime_error("menu identifier " + ident + " absent from control " + c.name);
}

std::string c41_stock_id(const RouteSetup& setup) {
    std::string ident = "LS_";
    for (char ch : setup.stem()) ident.push_back(static_cast<char>(std::toupper(static_cast<unsigned char>(ch))));
    return ident;
}

std::string c41_basis_id(const RouteSetup& setup) {
    std::string ident = "LB_";
    for (char ch : setup.stem()) ident.push_back(static_cast<char>(std::toupper(static_cast<unsigned char>(ch))));
    return ident;
}

OJson track_patches_json(const Scene& sc, const std::vector<std::pair<std::string, std::vector<double>>>& cols,
                         const std::vector<StageRow>& stage_rows, std::size_t rec_index,
                         const std::vector<char>& usable, const std::vector<char>& miss) {
    // Python's patch dict order: number, name, cols[:2], scan_D, quadrant_spread,
    // nonpositive, usable, cols[2:], de_s0, de_rec, de_loo, flags, window.
    OJson patches = OJson::arr();
    for (std::size_t p = 0; p < 24; ++p) {
        OJson d = OJson::obj();
        d.set("number", OJson::jint(static_cast<long long>(p + 1)));
        d.set("name", OJson::jstr(patch_name(p)));
        for (std::size_t k = 0; k < 2 && k < cols.size(); ++k) {
            d.set(cols[k].first, oj_numbers(&cols[k].second[3 * p], 3));
        }
        d.set("scan_D", oj_numbers(sc.ex.D[p].data(), 3));
        d.set("quadrant_spread", oj_numbers(sc.ex.Q[p].data(), 3));
        d.set("nonpositive", OJson::jint(sc.ex.nonpos[p]));
        d.set("usable", OJson::jbool(usable[p] != 0));
        for (std::size_t k = 2; k < cols.size(); ++k) {
            d.set(cols[k].first, oj_numbers(&cols[k].second[3 * p], 3));
        }
        const double de_s0 = miss[p] ? std::numeric_limits<double>::quiet_NaN()
                                     : (stage_rows.empty() ? std::numeric_limits<double>::quiet_NaN()
                                                           : stage_rows[0].de[p]);
        const double de_rec = miss[p] ? std::numeric_limits<double>::quiet_NaN()
                                      : stage_rows[rec_index].de[p];
        d.set("de_s0", OJson::jnum(de_s0));
        d.set("de_rec", OJson::jnum(de_rec));
        d.set("de_loo", OJson::jnum(stage_rows[rec_index].loo[p]));
        OJson fl = OJson::arr();
        for (const std::string& f : sc.flags_by_patch[p]) fl.push(OJson::jstr(f));
        d.set("flags", std::move(fl));
        OJson win = OJson::arr();
        win.push(OJson::jint(sc.rects[p].x0));
        win.push(OJson::jint(sc.rects[p].y0));
        win.push(OJson::jint(sc.rects[p].x1));
        win.push(OJson::jint(sc.rects[p].y1));
        d.set("window", std::move(win));
        patches.push(std::move(d));
    }
    return patches;
}

OJson bracket_json(const CalibrationStagesResult& pass, const std::vector<std::string>& params,
                   const std::vector<double>& rec_values, bool has_target_outside,
                   int target_outside) {
    OJson br = OJson::obj();
    OJson cases = OJson::arr();
    for (const CaseNote& c : pass.cases) {
        OJson o = OJson::obj();
        o.set("case", OJson::jstr(c.label));
        if (c.has_error) {
            o.set("error", OJson::jstr(c.error));
        } else {
            o.set("exposure", OJson::jnum(c.exposure));
            o.set("usable", OJson::jint(c.usable));
        }
        cases.push(std::move(o));
    }
    br.set("cases", std::move(cases));
    OJson sliders = OJson::obj();
    for (std::size_t i = 0; i < params.size() && i < pass.bracket.sliders.size(); ++i) {
        OJson o = OJson::obj();
        o.set("central", OJson::jnum(rec_values[i]));
        o.set("min", OJson::jnum(pass.bracket.sliders[i].min));
        o.set("max", OJson::jnum(pass.bracket.sliders[i].max));
        o.set("spread", OJson::jnum(pass.bracket.sliders[i].spread));
        sliders.set(params[i], std::move(o));
    }
    br.set("recommended_sliders", std::move(sliders));
    if (!pass.bracket.common_ok) {
        br.set("in_sample_mean_range", OJson::null());
    } else {
        OJson rng = OJson::obj();
        for (const StageScenarioMeans& m : pass.bracket.in_means) {
            OJson o = OJson::obj();
            o.set("min", OJson::jnum(m.has_range ? m.min : std::numeric_limits<double>::quiet_NaN()));
            o.set("max", OJson::jnum(m.has_range ? m.max : std::numeric_limits<double>::quiet_NaN()));
            rng.set(m.stage, std::move(o));
        }
        br.set("in_sample_mean_range", std::move(rng));
    }
    br.set("common_set_size", OJson::jint(static_cast<long long>(pass.bracket.common_set.size())));
    OJson common = OJson::arr();
    for (int p : pass.bracket.common_set) common.push(OJson::jint(p));
    br.set("common_set", std::move(common));
    if (has_target_outside) br.set("target_outside", OJson::jint(target_outside));
    return br;
}

OJson build_alternatives_json(const std::vector<AltView>& alts) {
    OJson arr = OJson::arr();
    for (const AltView& av : alts) arr.push(alt_json(av));
    return arr;
}

OJson events_only_result(RunContext& ctx) {
    OJson out = OJson::obj();
    out.set("preview_only", OJson::jbool(true));
    out.set("exit_code", OJson::jint(0));
    out.set("orientation", [] {
        OJson o = OJson::obj();
        o.set("ok", OJson::jbool(true));
        return o;
    }());
    finish_event_fields(ctx, out);
    return out;
}

// ---------------- colour separation (report only, route_c41.py) ----------------
constexpr double kSepMinSpread = 0.1;
constexpr int kSepMinPatches = 8;

struct ColourSeparation {
    bool has_error = false;
    std::string error;
    double film_over_model = 0.0;
    double film_over_no_overlap = 0.0;
    int n_patches = 0;
    int n_above_no_overlap = 0;
    int greys = 0;
    struct Patch {
        int number = 0;
        double film_over_model = 0.0;
        double film_over_no_overlap = 0.0;
    };
    std::vector<Patch> patches;
};

// np.interp(x, xp, fp) for xp ascending; the clamped formula is the one Model.cpp uses.
double sep_interp(double x, const double* xp, const double* fp, std::size_t n) {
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

std::vector<double> sep_neutral_exposure(const double* D, int n_greys, const std::vector<double>& x) {
    std::vector<double> E(18 * 3, std::numeric_limits<double>::quiet_NaN());
    std::vector<double> yp(static_cast<std::size_t>(n_greys));
    std::vector<double> fp(static_cast<std::size_t>(n_greys));
    for (int c = 0; c < 3; ++c) {
        for (int i = 0; i < n_greys; ++i) {
            yp[static_cast<std::size_t>(i)] = D[(kGreysFirst + (n_greys - 1 - i)) * 3 + c];
            fp[static_cast<std::size_t>(i)] = x[static_cast<std::size_t>(n_greys - 1 - i)];
        }
        for (int p = 0; p < 18; ++p) {
            const double v = D[p * 3 + c];
            if (v >= yp.front() && v <= yp.back()) {
                E[static_cast<std::size_t>(p) * 3 + c] = sep_interp(v, yp.data(), fp.data(), yp.size());
            }
        }
    }
    return E;
}

double sep_spread(const double* E, int p) {
    const double a = E[p * 3], b = E[p * 3 + 1], c = E[p * 3 + 2];
    if (std::isnan(a) || std::isnan(b) || std::isnan(c)) {
        return std::numeric_limits<double>::quiet_NaN();
    }
    const double hi = std::max(a, std::max(b, c));
    const double lo = std::min(a, std::min(b, c));
    return hi - lo;
}

double sep_median(std::vector<double> v) {
    for (double x : v) {
        if (std::isnan(x)) return std::numeric_limits<double>::quiet_NaN();
    }
    std::sort(v.begin(), v.end());
    const std::size_t n = v.size();
    if (n % 2 == 1) return v[n / 2];
    return (v[n / 2 - 1] + v[n / 2]) / 2.0;
}

ColourSeparation colour_separation(const ChartModel& model, const ModelPack& pack,
                                   const LightCase& light_case, double s0,
                                   const std::vector<double>& D,
                                   const std::vector<char>& usable) {
    ColourSeparation out;
    const std::vector<double> d = model.deltas(pack_reference(pack, light_case.reference),
                                               pack_spd(pack, light_case.light), light_case.cut);
    std::vector<double> M(24 * 3);
    std::vector<double> L(24 * 3);
    for (std::size_t i = 0; i < 24 * 3; ++i) L[i] = s0 + d[i];
    model.scan(L.data(), 24, M.data());
    int n = 0;
    while (n < 6 && usable[static_cast<std::size_t>(kGreysFirst + n)]) ++n;
    if (n < 5) {
        out.has_error = true;
        out.error = "greys 19 to 23 are not all usable";
        return out;
    }
    bool falling = true;
    for (int c = 0; c < 3 && falling; ++c) {
        for (int i = 0; i < n - 1; ++i) {
            const std::size_t a = static_cast<std::size_t>(kGreysFirst + i) * 3 + static_cast<std::size_t>(c);
            const std::size_t b = static_cast<std::size_t>(kGreysFirst + i + 1) * 3 + static_cast<std::size_t>(c);
            if (!(D[b] - D[a] < 0.0) || !(M[b] - M[a] < 0.0)) {
                falling = false;
                break;
            }
        }
    }
    if (!falling) {
        out.has_error = true;
        out.error = "a channel of the grey scale does not fall from white to black";
        return out;
    }
    std::vector<double> x(static_cast<std::size_t>(n));
    for (int i = 0; i < n; ++i) {
        const std::size_t o = static_cast<std::size_t>(kGreysFirst + i) * 3;
        x[static_cast<std::size_t>(i)] = (d[o] + d[o + 1] + d[o + 2]) / 3.0;
    }
    const std::vector<double> ED = sep_neutral_exposure(D.data(), n, x);
    const std::vector<double> EM = sep_neutral_exposure(M.data(), n, x);
    std::vector<int> ok_patches;
    std::vector<double> a, b;
    for (int p = 0; p < 18; ++p) {
        const double film = sep_spread(ED.data(), p);
        const double mod = sep_spread(EM.data(), p);
        const double clean = sep_spread(d.data(), p);
        const bool ok = std::isfinite(film) && std::isfinite(mod) &&
                        usable[static_cast<std::size_t>(p)] && mod > kSepMinSpread;
        if (!ok) continue;
        ok_patches.push_back(p);
        a.push_back(film / mod);
        b.push_back(film / clean);
    }
    if (static_cast<int>(ok_patches.size()) < kSepMinPatches) {
        out.has_error = true;
        out.error = fmt("%d colour patches inside the grey scale's density range, %d needed",
                        static_cast<int>(ok_patches.size()), kSepMinPatches);
        return out;
    }
    out.film_over_model = sep_median(a);
    out.film_over_no_overlap = sep_median(b);
    out.n_patches = static_cast<int>(ok_patches.size());
    for (double v : b) {
        if (v > 1.0) ++out.n_above_no_overlap;
    }
    out.greys = n;
    for (std::size_t i = 0; i < ok_patches.size(); ++i) {
        ColourSeparation::Patch patch;
        patch.number = ok_patches[i] + 1;
        patch.film_over_model = a[i];
        patch.film_over_no_overlap = b[i];
        out.patches.push_back(patch);
    }
    return out;
}

OJson separation_json(const ColourSeparation& q) {
    OJson o = OJson::obj();
    if (q.has_error) {
        o.set("error", OJson::jstr(q.error));
        return o;
    }
    o.set("film_over_model", OJson::jnum(q.film_over_model));
    o.set("film_over_no_overlap", OJson::jnum(q.film_over_no_overlap));
    o.set("n_patches", OJson::jint(q.n_patches));
    o.set("n_above_no_overlap", OJson::jint(q.n_above_no_overlap));
    o.set("greys", OJson::jint(q.greys));
    OJson patches = OJson::arr();
    for (const ColourSeparation::Patch& p : q.patches) {
        OJson po = OJson::obj();
        po.set("number", OJson::jint(p.number));
        po.set("film_over_model", OJson::jnum(p.film_over_model));
        po.set("film_over_no_overlap", OJson::jnum(p.film_over_no_overlap));
        patches.push(std::move(po));
    }
    o.set("patches", std::move(patches));
    return o;
}

std::string separation_text(const ColourSeparation& q) {
    if (q.has_error) return fmt("Colour separation: not available, %s.", q.error.c_str());
    return fmt("Colour separation (information only): the film separates colours %.2f times as much as the model, "
               "and %.2f times as much as a film whose dyes do not overlap (medians of %d colour patches, %d of "
               "them above 1 on the second figure). Causes stay open: interimage, the orange mask, the process, "
               "the light, the input data. No setting depends on it.",
               q.film_over_model, q.film_over_no_overlap, q.n_patches, q.n_above_no_overlap);
}

// ------------- C-41 analysis -------------

OJson run_c41_route(const Request& req, const std::string& project, const std::string& pack_root,
                    RunContext& ctx, std::size_t threads) {
    const std::string setup_rel = pack_rel_join(req.sensor, req.stock, "setup");
    const std::string setup_dir = find_pack_dir(pack_root, {setup_rel}, "filmscan.calib.setup");
    // route_c41.Setup.__init__ order: sensitivity data, then the cube and DCTL
    // files, each "file not found: <path>" before any cube is read.
    {
        const JsonValue manifest = parse_json(read_file_text(setup_dir + "/manifest.json"));
        const JsonValue* route_v = manifest.find("route");
        const std::string stem = route_v && route_v->kind == JsonValue::Kind::Object &&
                                         route_v->find("stem")
                                     ? route_v->find("stem")->string
                                     : std::string();
        const std::string prefix = route_v && route_v->kind == JsonValue::Kind::Object &&
                                           route_v->find("prefix")
                                       ? route_v->find("prefix")->string
                                       : std::string();
        const std::string sens = (fs::path(project) / "data/films" /
                                  (stem + "_spectral_sensitivity.json")).lexically_normal().string();
        if (!fs::is_regular_file(sens)) {
            throw RouteAbort("ABORT: " + fmt("no spectral sensitivity data for %s: the model cannot predict the chart",
                                              stem.c_str()));
        }
        const std::vector<std::string> files = {
            (fs::path(project) / "builds" / req.sensor / "c41" /
             (prefix + "_StatusM.cube")).lexically_normal().string(),
            (fs::path(project) / "builds/print/DisplayP3" /
             (prefix + "_" + req.paper + "_DisplayP3.cube")).lexically_normal().string(),
            (fs::path(project) / "dctl/output/Density Crosstalk.dctl").lexically_normal().string(),
            (fs::path(project) / "dctl/output/Print Adjustment.dctl").lexically_normal().string(),
        };
        for (const std::string& f : files) {
            if (!fs::is_regular_file(f)) throw RouteAbort("ABORT: file not found: " + f);
        }
    }
    RouteSetup setup = RouteSetup::load(setup_dir, project);
    setup.configure_options(!req.no_locus, req.gamma, req.gain);
    if (setup.paper() != req.paper) {
        throw RouteAbort("ABORT: file not found: " +
                         (fs::path(project) / "builds/print/DisplayP3" /
                          setup.paper()).string());
    }

    // Resolve roll/chart/out paths (analysis_main:1138-1146), relative paths
    // against the job's working folder (req.base).
    auto access_path = [&](const fs::path& p) -> fs::path {
        if (p.is_absolute() || req.base.empty()) return p;
        return fs::path(req.base) / p;
    };
    fs::path roll_path(req.roll_dir);
    std::error_code ec;
    if (!fs::is_directory(access_path(roll_path), ec)) {
        throw RouteAbort("ABORT: " + fmt("roll directory %s not found", req.roll_dir.c_str()));
    }
    fs::path chart_path;
    if (fs::is_regular_file(access_path(fs::path(req.chart)), ec)) chart_path = fs::path(req.chart);
    else {
        const std::string leaf = req.chart.size() >= 4 && req.chart.compare(req.chart.size() - 4, 4, ".exr") == 0
                                     ? req.chart
                                     : req.chart + ".exr";
        chart_path = roll_path / leaf;
    }
    if (!fs::is_regular_file(access_path(chart_path), ec)) {
        throw RouteAbort("ABORT: " + fmt("chart frame %s not found", chart_path.string().c_str()));
    }
    // route_c41.Setup.__init__'s gamma and gain checks (range, then step).
    auto check_master_option = [&](const char* opt, const char* name, double v) {
        const RouteControl& c = setup.control(name);
        if (!(c.min <= v && v <= c.max)) {
            throw RouteAbort("ABORT: " + fmt("%s %g lies outside the %s range %g..%g",
                                              opt, v, c.label.c_str(), c.min, c.max));
        }
        if (std::fabs(std::nearbyint(v / c.step) * c.step - v) > 1e-9) {
            throw RouteAbort("ABORT: " + fmt("%s %g is not a multiple of the slider step %g",
                                              opt, v, c.step));
        }
    };
    check_master_option("--gamma", "gamma", req.gamma);
    check_master_option("--gain", "gain", req.gain);
    fs::path out_path = req.out.empty() ? roll_path / "colorchecker_calibration" : fs::path(req.out);
    fs::create_directories(access_path(out_path), ec);
    (void)out_path;

    Scene sc;
    load_scene(ctx, req, access_path(chart_path).string(),
               [&](const double* D, std::vector<double>& kin, std::vector<double>& K,
                   std::vector<char>& clipped, const std::function<void()>& check_cancel) {
                   check_cancel();
                   const RouteMeasure m = setup.measure(D);
                   kin.assign(m.kin.begin(), m.kin.end());
                   K.assign(m.K.begin(), m.K.end());
                   clipped.assign(m.clipped.begin(), m.clipped.end());
                   setup.orientation_check(m.K.data());
                   check_cancel();
               }, sc);
    ctx.chart_check_point();

    const std::string dmax = fmt("%g", setup.dmax());
    (void)dmax;
    if (req.preview_only) {
        ctx.say("patch              scan D (R G B)          Status M D (R G B)      flags");
        for (std::size_t p = 0; p < 24; ++p) {
            const double* Krow = &sc.K[3 * p];
            const double kD[3] = {Krow[0] * setup.dmax(), Krow[1] * setup.dmax(),
                                  Krow[2] * setup.dmax()};
            const std::string flags = join_strings(sc.flags_by_patch[p], " ");
            ctx.say(fmt("%2d %-13s %6.3f %6.3f %6.3f   %6.3f %6.3f %6.3f   %s",
                        static_cast<int>(p) + 1, patch_name(p).c_str(), sc.ex.D[p][0], sc.ex.D[p][1],
                        sc.ex.D[p][2], kD[0], kD[1], kD[2], flags.c_str()));
        }
        ctx.say("wrote " + (out_path / "chart_check.png").string());
        return events_only_result(ctx);
    }
    const N5Result ok5 = n5_admissible(sc.flags_by_patch[kN5Patch]);
    if (!ok5.ok) throw RouteAbort("ABORT: " + ok5.message);
    ctx.say(fmt("  flags so far: %d", static_cast<int>(sc.flag_rows.size())));

    ctx.progress(3, 7, "Building the model targets (light " + req.light + ")", true);
    validate_light_spec(req.light);
    const std::string model_rel = pack_rel_join(req.sensor, req.stock,
                                                req.light == "P:3200" ? "P3200" : req.light);
    const std::string model_dir = find_pack_dir(pack_root, {model_rel}, "");
    const ModelPack pack = load_model_pack(model_dir);
    if (pack.light != req.light) {
        throw std::runtime_error("model pack was built for light " + pack.light + ", not " + req.light);
    }
    ChartModel model(pack, project);
    const std::size_t central = static_cast<std::size_t>(pack.central_index);
    const double n5_g = setup.n5_anchor(sc.K.data());
    const std::vector<BuildTarget> tgts = build_targets(model, n5_g);
    if (central >= tgts.size()) throw std::invalid_argument("model pack has no central light case");
    if (!tgts[central].ok) {
        throw RouteAbort("ABORT: " + fmt("central case: %s", tgts[central].error.c_str()));
    }
    const std::vector<double>& T0 = tgts[central].T;
    const double s0 = tgts[central].s;
    if (T0.size() != 72) throw std::invalid_argument("central target shape");

    sc.usable.assign(24, 0);
    for (std::size_t p = 0; p < 24; ++p) {
        const bool tfin = std::isfinite(T0[3 * p]) && std::isfinite(T0[3 * p + 1]) &&
                          std::isfinite(T0[3 * p + 2]);
        sc.usable[p] = (!sc.nodata[p] && !sc.clipped[p] && !sc.excluded[p] && sc.ex.nonpos[p] == 0 &&
                        !sc.ex.outside[p] && tfin)
                           ? 1
                           : 0;
    }
    const TargetFlags tf = target_flags(model, pack, pack.cases[central], s0);
    for (const TargetFlag& f : tf.flags) {
        add_patch_flag(sc, static_cast<std::size_t>(f.patch), f.flag, f.detail);
    }
    for (std::size_t p = 0; p < 24; ++p) {
        const bool tfin = std::isfinite(T0[3 * p]) && std::isfinite(T0[3 * p + 1]) &&
                          std::isfinite(T0[3 * p + 2]);
        if (!tfin) sc.usable[p] = 0;
    }
    int usable_count = 0, grey_count = 0;
    for (std::size_t p = 0; p < 24; ++p) {
        if (!sc.usable[p]) continue;
        ++usable_count;
        if (p >= static_cast<std::size_t>(kGreysFirst) &&
            p < static_cast<std::size_t>(kGreysFirst + 6)) ++grey_count;
    }
    if (usable_count < kMinUsable || grey_count < 3) {
        throw RouteAbort("ABORT: " + fmt("%d usable patches (%d greys); at least %d and 3 needed",
                                          usable_count, grey_count, kMinUsable));
    }
    // route_c41.colour_separation: after the target flags, before the fit.
    const ColourSeparation sep =
        colour_separation(model, pack, pack.cases[central], s0, sc.D, sc.usable);
    // analysis_main:1236-1240: the C-41 fit needs 4 usable greys (19-23).
    if (setup.density_route()) {
        const RouteStage& grey_stage = setup.stages().back();
        if (!stage_eligible(grey_stage, sc.usable)) {
            throw RouteAbort("ABORT: the C-41 fit needs at least 4 usable patches among "
                             "19-23; usable: " +
                             greys_usable_text(grey_stage, sc.usable));
        }
    }
    ctx.say(fmt("  %d light cases, central %s, exposure %.3f log10; %d of 24 patches usable, %d flags",
                static_cast<int>(pack.cases.size()), case_label_str(pack.cases[central]).c_str(), s0,
                usable_count, static_cast<int>(sc.flag_rows.size())));

    std::vector<double> Kfill(72);
    for (std::size_t i = 0; i < 72; ++i) Kfill[i] = std::isfinite(sc.K[i]) ? sc.K[i] : 0.5;
    // analysis_main:1248-1253: shared contrast moves into Gamma (node 2).
    if (setup.density_route()) {
        const std::optional<double> moved =
            shared_contrast(setup, Kfill.data(), T0.data(), sc.usable);
        if (moved.has_value()) {
            ctx.say(fmt("  Gamma %.2f in place of %.2f: it carries the film's extra contrast",
                        *moved, setup.target_gamma()));
            setup.set_measurement_gamma(*moved);
        }
    }
    RouteWorkspace ws;
    std::vector<double> tlab0(72);
    setup.target_lab(T0.data(), tlab0.data(), ws);
    std::vector<double> Tm0(72), Tm0u(72);
    c41_master_k(setup, T0.data(), 24, true, Tm0.data());
    c41_master_k(setup, T0.data(), 24, false, Tm0u.data());

    std::vector<ScenarioTarget> scenarios(pack.cases.size());
    for (std::size_t c = 0; c < pack.cases.size(); ++c) {
        scenarios[c].light_case = pack.cases[c];
        scenarios[c].has_target = tgts[c].ok;
        if (tgts[c].ok) { scenarios[c].T = tgts[c].T; scenarios[c].s = tgts[c].s; }
        else scenarios[c].error = tgts[c].error;
    }
    const double n5_alt = T0[kN5Patch * 3 + 1] * setup.dmax();
    AlternativesProvider provider = [&](const LightCase& lc, const double* t0) {
        (void)t0;
        std::vector<AlternativeLab> out;
        const std::vector<AlternativeResult> alts = chart_alternatives(model, pack, lc, n5_alt);
        RouteWorkspace rws;
        for (const AlternativeResult& a : alts) {
            AlternativeLab row;
            row.group = a.group;
            row.name = a.name;
            if (!a.has_target) {
                row.has_target = false;
                row.error = a.error;
            } else {
                if (a.T.size() != 72) throw std::invalid_argument("alternative target shape");
                row.has_target = true;
                row.tlab.assign(72, std::numeric_limits<double>::quiet_NaN());
                setup.target_lab(a.T.data(), row.tlab.data(), rws);
                if (setup.density_route()) {
                    row.tk.assign(72, std::numeric_limits<double>::quiet_NaN());
                    setup.target_k(a.T.data(), row.tk.data(), rws);
                }
            }
            out.push_back(std::move(row));
        }
        return out;
    };
    const RecommendedFlagsHook hook = [&](const StageRow& rec, const RouteStage& rec_stage,
                                          std::vector<FlagRow>& out_flags) {
        c41_recommended_flags(setup, Kfill.data(), T0.data(), rec.values.data(), rec_stage,
                              rec.name, sc.usable, tf.bands, out_flags, sc.flags_by_patch);
    };
    const SayCallback on_say = [&](const std::string& line) { ctx.say(line); };
    // colorchecker_calibration.stage_route: S0 shows the chart before any
    // correction, so at the first Gamma.
    std::optional<RouteSetup> before;
    if (setup.gamma() != setup.target_gamma()) {
        before = setup;
        before->set_measurement_gamma(setup.target_gamma());
    }
    CalibrationStagesResult pass =
        calibration_pass_core(setup, pack.cases[central], central, provider, sc.K.data(),
                              Kfill.data(), sc.usable, tlab0.data(), scenarios, threads,
                              [&](int k, int n, const std::string& text, bool step) {
                                  ctx.progress(k, n, text, step);
                              },
                              hook, on_say, [&]() { ctx.check_cancel(); },
                              before ? &*before : nullptr);

    // Stage rows and route extras.
    const std::vector<RouteStage>& stage_table = setup.stages();
    if (pass.recommended >= pass.stages.size() || pass.stages.size() != stage_table.size()) {
        throw std::runtime_error("calibration stage table mismatch");
    }
    const StageRow& rec_row = pass.stages[pass.recommended];
    const RouteStage& rec_stage = stage_table[pass.recommended];
    std::vector<StageExtra> extras(stage_table.size());
    for (std::size_t i = 0; i < stage_table.size(); ++i) {
        const C41StageExtras e =
            c41_stage_extras(before && stage_table[i].fit == "none" ? *before : setup, Kfill.data(), pass.stages[i].values, basis_of_stage(stage_table[i]),
                             sc.usable, Tm0.data(), Tm0u.data());
        extras[i].rms_density = e.rms_density;
        extras[i].rms_density_before = e.rms_density_before;
        extras[i].n_outside = e.n_outside;
    }
    const int target_outside = c41_target_outside(Tm0u.data(), sc.usable);

    // Bracket/alternatives/flags are in pass; build settings.
    std::vector<std::pair<std::string, std::string>> xt_settings, pa_settings;
    {
        const double basis_idx = rec_stage.basis == "stock"
                                     ? c41_menu_index(setup.control("basis"), c41_basis_id(setup))
                                     : 0.0;
        const double stock_idx = setup.locus()
                                     ? c41_menu_index(setup.control("stock"), c41_stock_id(setup))
                                     : 0.0;
        std::map<std::string, double> vals;
        for (std::size_t i = 0; i < setup.params().size(); ++i) vals[setup.params()[i]] = rec_row.values[i];
        vals["hold"] = 0.0;
        vals["basis"] = basis_idx;
        vals["gamma"] = setup.gamma();
        vals["gain"] = setup.gain();
        vals["pivot"] = setup.pivot();
        vals["literal"] = 0.0;
        vals["stock"] = stock_idx;
        for (const RouteControl& c : setup.controls()) {
            if (c.file == "xt") xt_settings.emplace_back(c.label, c41_fval(c, vals[c.name]));
            else if (c.file == "pa") pa_settings.emplace_back(c.label, c41_fval(c, vals[c.name]));
        }
    }

    // Patch columns (route_c41.patch_columns order).
    std::vector<std::pair<std::string, std::vector<double>>> cols;
    {
        const RouteBasis rb = basis_of_stage(rec_stage);
        std::vector<double> Kc(72), Kcu(72);
        full_c41_chain_k(setup, Kfill.data(), 24, rec_row.values.data(), rb, true, Kc.data());
        full_c41_chain_k(setup, Kfill.data(), 24, rec_row.values.data(), rb, false, Kcu.data());
        auto scaled = [&](const std::vector<double>& src, bool is_diff_with_master) {
            std::vector<double> out(72);
            for (std::size_t i = 0; i < 72; ++i) {
                double v;
                if (is_diff_with_master) v = (src[i] - Tm0[i]) * setup.dmax();
                else v = src[i] * setup.dmax();
                out[i] = v;
            }
            return out;
        };
        std::vector<double> measured(72), target(72), corrected, target_master(72), residual, residual_before;
        for (std::size_t i = 0; i < 72; ++i) {
            measured[i] = sc.K[i] * setup.dmax();
            target[i] = T0[i] * setup.dmax();
            corrected.push_back(Kc[i] * setup.dmax());
            target_master[i] = Tm0[i] * setup.dmax();
            residual.push_back((Kc[i] - Tm0[i]) * setup.dmax());
            residual_before.push_back((Kcu[i] - Tm0u[i]) * setup.dmax());
            (void)Kcu;
        }
        const std::vector<char> miss = [&] {
            std::vector<char> m(24, 0);
            for (std::size_t p = 0; p < 24; ++p) {
                m[p] = !(std::isfinite(sc.K[3 * p]) && std::isfinite(sc.K[3 * p + 1]) &&
                         std::isfinite(sc.K[3 * p + 2])) ? 1 : 0;
            }
            return m;
        }();
        for (std::size_t p = 0; p < 24; ++p) {
            if (!miss[p]) continue;
            for (std::size_t c = 0; c < 3; ++c) {
                corrected[3 * p + c] = std::numeric_limits<double>::quiet_NaN();
                residual[3 * p + c] = std::numeric_limits<double>::quiet_NaN();
                residual_before[3 * p + c] = std::numeric_limits<double>::quiet_NaN();
            }
        }
        cols.emplace_back("measured_D", std::move(measured));
        cols.emplace_back("target_D", std::move(target));
        cols.emplace_back("corrected_D", std::move(corrected));
        cols.emplace_back("target_master_D", std::move(target_master));
        cols.emplace_back("residual_D", std::move(residual));
        cols.emplace_back("residual_before_D", std::move(residual_before));
        (void)scaled;
    }
    const std::vector<char> miss = [&] {
        std::vector<char> m(24, 0);
        for (std::size_t p = 0; p < 24; ++p) {
            m[p] = !(std::isfinite(sc.K[3 * p]) && std::isfinite(sc.K[3 * p + 1]) &&
                     std::isfinite(sc.K[3 * p + 2])) ? 1 : 0;
        }
        return m;
    }();

    // Compiled check (step 12).
    ctx.progress(7, 7, "Compiled check, roll frames and report", true);
    std::vector<double> Kuse;
    int nuse = 0;
    for (std::size_t p = 0; p < 24; ++p) {
        if (!sc.usable[p]) continue;
        ++nuse;
        for (int c = 0; c < 3; ++c) Kuse.push_back(Kfill[3 * p + static_cast<std::size_t>(c)]);
    }
    int exit_code = 0;
    double max_dk = std::numeric_limits<double>::quiet_NaN();
    std::string cc_text;
    bool compiled_skipped = false;
    if (!cc_on_path()) {
        compiled_skipped = true;
        cc_text = "COMPILED_CHECK_SKIPPED: cc not found on PATH.";
    } else {
        const std::optional<double> dk_opt =
            c41_compiled_check_f32(setup, Kuse.data(), static_cast<std::size_t>(nuse),
                                   rec_row.values.data(), basis_of_stage(rec_stage), project);
        const double dk = dk_opt.value_or(0.0);
        ChartReport tmp_rep;
        detail::set_compiled_check(tmp_rep, dk, static_cast<std::size_t>(nuse));
        exit_code = tmp_rep.exit_code;
        max_dk = tmp_rep.compiled_check.max_dk;
        cc_text = tmp_rep.compiled_check.text;
    }

    // Colour matrix of each print table (analysis_main:1401-1452): a chart
    // that cannot give one adds a MATRIX_UNAVAILABLE flag. The fit that
    // decides availability is returned in the output so the caller writes it.
    std::vector<FlagRow> matrix_flags;
    struct MatrixResult {
        std::string key, token, file, json;
    };
    std::vector<MatrixResult> matrix_results;
    if (setup.density_route()) {
        for (const auto& table : colour_matrix_tables(setup)) {
            const std::string& key = table.first;
            const std::string& token = table.second;
            const std::string cube_name =
                setup.prefix() + "_" + token + "_DisplayP3.cube";
            std::error_code ec;
            std::string reason;
            if (!fs::is_regular_file(fs::path(project) / "builds" / "print" /
                                         "DisplayP3" / cube_name,
                                     ec)) {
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
                mreq.light = req.light;
                mreq.chart = chart_path.string();
                mreq.measured_D.assign(3 * kRoutePatches,
                                       std::numeric_limits<double>::quiet_NaN());
                for (std::size_t i = 0; i < 3 * kRoutePatches; ++i) {
                    mreq.measured_D[i] = sc.K[i] * setup.dmax();
                }
                mreq.usable = sc.usable;
                bool compiled_ok = true;
                std::string mjson;
                reason = colour_matrix_unavailable_reason(
                    setup, pack, mreq, &compiled_ok,
                    [&]() { ctx.check_cancel(); }, &mjson);
                if (reason.empty() && !compiled_ok) exit_code = 3;
                if (reason.empty()) {
                    const std::string fname = colour_matrix_file_name(key);
                    matrix_results.push_back(MatrixResult{key, token, fname, std::move(mjson)});
                }
            }
            if (!reason.empty()) {
                ctx.say(fmt("  colour matrix %s: unavailable: %s", token.c_str(),
                            reason.c_str()));
                FlagRow flag;
                flag.flag = "MATRIX_UNAVAILABLE";
                flag.where = token;
                flag.detail = reason;
                matrix_flags.push_back(std::move(flag));
            } else {
                const std::string fname = colour_matrix_file_name(key);
                ctx.say(fmt("  colour matrix %s: wrote %s", token.c_str(),
                            (out_path / fname).string().c_str()));
            }
        }
    }

    ctx.say("  writing report.json and report.html");

    // Build output JSON.
    OJson out = OJson::obj();
    OJson rec = OJson::obj();
    rec.set("name", OJson::jstr(rec_row.name));
    rec.set("text", OJson::jstr(rec_stage.text));
    rec.set("basis_label", OJson::jstr(c41_basis_label(setup, rec_stage.basis)));
    out.set("recommended", std::move(rec));

    OJson stages_arr = OJson::arr();
    for (std::size_t i = 0; i < stage_table.size(); ++i) {
        const RouteStage& st = stage_table[i];
        const StageRow& row = pass.stages[i];
        OJson so = OJson::obj();
        so.set("name", OJson::jstr(st.name));
        so.set("text", OJson::jstr(st.text));
        so.set("basis_label", OJson::jstr(c41_basis_label(setup, st.basis)));
        so.set("rms_density", OJson::jnum(extras[i].rms_density));
        so.set("rms_density_before", OJson::jnum(extras[i].rms_density_before));
        so.set("n_outside", OJson::jint(extras[i].n_outside));
        so.set("n_params", OJson::jint(static_cast<long long>(row.n_params)));
        so.set("eligible", OJson::jbool(row.eligible));
        OJson al = OJson::arr();
        for (const std::string& s : row.at_limit) al.push(OJson::jstr(s));
        so.set("at_limit", std::move(al));
        so.set("values", values_json(setup, row.values));
        so.set("in", block_json(row.in_block));
        so.set("loo_mean", OJson::jnum(row.loo_block.mean));
        so.set("loo_colours", OJson::jnum(row.loo_block.colours));
        so.set("loo_greys", OJson::jnum(row.loo_block.greys));
        so.set("loo_max", OJson::jnum(row.loo_block.max));
        so.set("loo", oj_numbers(row.loo));
        so.set("de", oj_numbers(row.de));
        stages_arr.push(std::move(so));
    }
    out.set("stages", std::move(stages_arr));
    out.set("patches", track_patches_json(sc, cols, pass.stages, pass.recommended, sc.usable, miss));

    OJson settings = OJson::obj();
    {
        OJson xt = OJson::obj();
        for (const auto& kv : xt_settings) xt.set(kv.first, OJson::jstr(kv.second));
        settings.set("density_crosstalk", std::move(xt));
        OJson pa = OJson::obj();
        for (const auto& kv : pa_settings) pa.set(kv.first, OJson::jstr(kv.second));
        settings.set("print_adjustment", std::move(pa));
    }
    out.set("settings", std::move(settings));

    OJson light = OJson::obj();
    light.set("label", OJson::jstr(pack.light_label));
    light.set("central", OJson::jstr(case_label_str(pack.cases[central])));
    OJson lcases = OJson::arr();
    for (const LightCase& c : pack.cases) lcases.push(OJson::jstr(case_label_str(c)));
    light.set("cases", std::move(lcases));
    out.set("light", std::move(light));

    out.set("bracket", bracket_json(pass, setup.params(), rec_row.values, true, target_outside));

    std::vector<AltView> alt_views;
    for (const AlternativeRow& r : pass.alternatives) alt_views.push_back(AltView{r, rec_stage.params});
    out.set("alternatives", build_alternatives_json(alt_views));

    std::vector<FlagRow> all_flags = sc.flag_rows;
    for (const FlagRow& f : pass.flags) all_flags.push_back(f);
    if (compiled_skipped) {
        FlagRow row;
        row.flag = "COMPILED_CHECK_SKIPPED";
        row.where = "-";
        row.detail = "cc not found on PATH";
        all_flags.push_back(std::move(row));
    }
    for (const FlagRow& row : matrix_flags) all_flags.push_back(row);
    out.set("flags", flag_json(all_flags));

    OJson cc = OJson::obj();
    cc.set("max_dk", OJson::jnum(max_dk));
    cc.set("text", OJson::jstr(cc_text));
    out.set("compiled_check", std::move(cc));
    out.set("exit_code", OJson::jint(exit_code));
    out.set("exposure_central", OJson::jnum(s0));
    out.set("roll_anchor", OJson::jstr(sc.roll_anchor_text));
    out.set("target_outside", OJson::jint(target_outside));
    {
        OJson ori = OJson::obj();
        ori.set("ok", OJson::jbool(true));
        out.set("orientation", std::move(ori));
    }
    OJson wins = OJson::arr();
    for (const Rect& r : sc.rects) {
        OJson w = OJson::arr();
        w.push(OJson::jint(r.x0)); w.push(OJson::jint(r.y0));
        w.push(OJson::jint(r.x1)); w.push(OJson::jint(r.y1));
        wins.push(std::move(w));
    }
    out.set("windows", std::move(wins));

    // extra_json fields (route_c41.extra_json), as top-level keys and under "extra".
    OJson extra = OJson::obj();
    {
        OJson uv = OJson::obj();
        for (const auto& kv : tf.bands.below) uv.set(kv.first, OJson::jnum(kv.second));
        OJson ir = OJson::obj();
        for (const auto& kv : tf.bands.above) ir.set(kv.first, OJson::jnum(kv.second));
        OJson un = OJson::obj();
        for (const auto& kv : tf.bands.unmeasured) {
            const UntracedBand& b = kv.second;
            OJson o = OJson::obj();
            o.set("first_traced_nm", OJson::jnum(b.first_traced_nm));
            o.set("held_share", OJson::jnum(b.held_share));
            o.set("prior_share", OJson::jnum(b.prior_share));
            OJson refs = OJson::arr();
            for (const std::string& s : b.references) refs.push(OJson::jstr(s));
            o.set("references", std::move(refs));
            OJson ratio = OJson::obj();
            ratio.set("median", OJson::jnum(b.ratio_median));
            ratio.set("min", OJson::jnum(b.ratio_min));
            ratio.set("max", OJson::jnum(b.ratio_max));
            o.set("ratio_at_380", std::move(ratio));
            un.set(kv.first, std::move(o));
        }
        extra.set("uv_omitted_weight", uv);
        extra.set("ir_omitted_weight", ir);
        extra.set("unmeasured_band", un);
        extra.set("colour_separation", separation_json(sep));
        out.set("route", OJson::jstr("c41"));
        // Top-level update like rj.update(jsonable(R["extra"])).
        OJson copy_o = OJson::obj();
        for (const auto& kv : extra.object) copy_o.set(kv.first, kv.second);
        out.set("extra", std::move(extra));
        for (auto& kv : copy_o.object) out.set(kv.first, kv.second);
    }

    // stdout summary lines.
    ctx.say(fmt("Recommended stage: %s (%s)", rec_row.name.c_str(), rec_stage.text.c_str()));
    ctx.say("");
    for (const FlagRow& f : pass.flags) {
        // route_c41.print_settings: the shared-contrast note and the slope
        // limit warning.
        if (f.flag == "CONTRAST_IN_GAMMA") {
            ctx.say("Gamma: " + f.detail + ".");
            ctx.say("");
        }
        if (f.flag == "SLOPE_LIMIT") {
            ctx.say("WARNING: " + f.detail + ".");
            ctx.say("");
        }
    }
    ctx.say("Density Crosstalk.dctl (node 1)");
    for (const auto& kv : xt_settings) ctx.say(fmt("  %-22s %s", kv.first.c_str(), kv.second.c_str()));
    ctx.say("Print Adjustment.dctl (node 2)");
    for (const auto& kv : pa_settings) ctx.say(fmt("  %-22s %s", kv.first.c_str(), kv.second.c_str()));
    for (const auto& mr : matrix_results) {
        const JsonValue M = parse_json(mr.json);
        const JsonValue* inputs = M.find("inputs");
        const JsonValue* settings_v = M.find("settings");
        const JsonValue* nodeb = settings_v ? settings_v->find("node_B_density_crosstalk") : nullptr;
        const JsonValue* comp = M.find("comparison");
        const JsonValue* means = comp ? comp->find("mean_dE2000") : nullptr;
        const JsonValue* warnings = M.find("warnings");
        auto number = [](const JsonValue* v) -> double {
            if (v == nullptr) return 0.0;
            if (v->kind == JsonValue::Kind::Int) return static_cast<double>(v->integer);
            if (v->kind == JsonValue::Kind::Double) return v->number;
            return 0.0;
        };
        auto str = [](const JsonValue* v) -> std::string {
            return v && v->kind == JsonValue::Kind::String ? v->string : std::string();
        };
        ctx.say("Density Crosstalk.dctl (node 3, optional)");
        const JsonValue* cube = inputs ? inputs->find("print_cube") : nullptr;
        ctx.say(fmt("  %-22s %s", "Print table", str(cube).c_str()));
        if (nodeb && nodeb->kind == JsonValue::Kind::Object) {
            for (const std::string& k : nodeb->keys) {
                const auto it = nodeb->object.find(k);
                if (it != nodeb->object.end()) {
                    ctx.say(fmt("  %-22s %s", k.c_str(), str(&it->second).c_str()));
                }
            }
        }
        const double plain = number(means ? means->find("plain") : nullptr);
        const double matrix_v = number(means ? means->find("matrix") : nullptr);
        const double left_out = number(means ? means->find("matrix_left_out") : nullptr);
        ctx.say(fmt("  colour patches, mean dE2000: plain %.2f, matrix %.2f, matrix left-out %.2f",
                    plain, matrix_v, left_out));
        const JsonValue* ws = warnings ? warnings : nullptr;
        bool any_warn = false;
        if (ws && ws->kind == JsonValue::Kind::Array) {
            for (const JsonValue& w : ws->array) {
                if (w.kind == JsonValue::Kind::String) {
                    any_warn = true;
                    ctx.say(fmt("  WARNING %s", w.string.c_str()));
                }
            }
        }
        if (!any_warn) ctx.say("  Warnings: none");
        ctx.say("  Leave this node out to keep the greys correction alone.");
    }
    // route_c41.SHADOWS_NOTE, printed once after every table.
    ctx.say("Place Print Shadows.dctl last, directly before the print table, and set its Paper to the "
            "paper of that table. The fit, the scores and the previews leave it out.");
    ctx.say(separation_text(sep));
    if (rec_row.name == "S0") {
        ctx.print_block_lines("\nno supported improvement over the defaults on this chart");
    }
    ctx.print_block_lines(
        "\nstage  basis       params  mean  colours  greys  max (patch)  rms D(after clamp)  "
        "held-out mean (given N5 anchor and model)  at limit");
    for (std::size_t i = 0; i < stage_table.size(); ++i) {
        const RouteStage& st = stage_table[i];
        const StageRow& row = pass.stages[i];
        const std::string at_text = join_strings(at_limit_labels(setup, st, row.at_limit), ", ");
        const std::string basis_lbl = c41_basis_label(setup, st.basis);
        const std::string mark = stage_mark_text(row, rec_row.name);
        const std::string maxpatch = block_max_patch_text(row.in_block);
        ctx.say(fmt("%-5s %-12s %4d  %5.2f  %6.2f  %5.2f  %5.2f (%s)  %5.3f  %9.2f  %-24s%s",
                    st.name.c_str(), basis_lbl.c_str(), static_cast<int>(row.n_params),
                    row.in_block.mean, row.in_block.colours, row.in_block.greys,
                    row.in_block.max, maxpatch.c_str(), extras[i].rms_density,
                    row.loo_block.mean, at_text.c_str(), mark.c_str()));
    }
    print_alternatives_lines(ctx, setup, alt_views, rec_row.name);
    {
        std::set<std::string> names;
        for (const FlagRow& f : all_flags) names.insert(f.flag);
        std::string joined;
        for (const std::string& n : names) { if (!joined.empty()) joined += ", "; joined += n; }
        ctx.print_block_lines("\nflags: " + (joined.empty() ? std::string("none") : joined));
    }
    ctx.say(cc_text);
    {
        static const auto start_time = std::chrono::steady_clock::now();
        const double elapsed = std::chrono::duration<double>(std::chrono::steady_clock::now() - start_time).count();
        const int dt = static_cast<int>(std::nearbyint(elapsed));
        ctx.say("report: " + (out_path / "report.html").string());
        ctx.say(fmt("done in %d min %d s", dt / 60, dt % 60));
    }
    if (setup.density_route()) {
        OJson matrices = OJson::arr();
        OJson matrix_files = OJson::arr();
        for (const MatrixResult& mr : matrix_results) {
            OJson entry = OJson::obj();
            entry.set("key", OJson::jstr(mr.key));
            entry.set("table", OJson::jstr(mr.token));
            entry.set("file", OJson::jstr(mr.file));
            entry.set("result_json", OJson::jstr(mr.json));
            matrices.push(std::move(entry));
            matrix_files.push(OJson::jstr(mr.file));
        }
        out.set("matrices", std::move(matrices));
        out.set("matrix_files", std::move(matrix_files));
        out.set("gamma", OJson::jnum(setup.gamma()));
        if (setup.target_gamma() != setup.gamma()) {
            out.set("target_gamma", OJson::jnum(setup.target_gamma()));
        }
    }
    finish_event_fields(ctx, out);
    return out;
}

}  // namespace

namespace {

int layer_pos(const std::string& layer) {
    if (layer == "cyan") return 0;
    if (layer == "magenta") return 1;
    if (layer == "yellow") return 2;
    throw std::runtime_error("unknown layer " + layer);
}

struct Ecn2Diag {
    bool ready = false;
    std::array<double, 2> ab_s0{}, ab_rec{}, ab_trim{};
    double trimR = 0.0, trimG = 0.0, trimB = 0.0;
    std::array<double, 2> cont{};
    bool converged = false, in_range = false;
};

void ecn2_make_C(const double* values, double C[9]) {
    static const int idx[9] = {3, 6, 7, 8, 4, 9, 10, 11, 5};
    for (int i = 0; i < 9; ++i) C[i] = values[idx[i]];
}

void ecn2_n5_diag(const Ecn2Route& route, const double* Kfill, const double* values,
                  RouteBasis rb, Ecn2Diag& dg) {
    const double* x = Kfill + kN5Patch * 3;
    double C[9] = {0, 0, 0, 0, 0, 0, 0, 0, 0};
    const bool xt_on = route.crosstalk();
    if (xt_on) ecn2_make_C(values, C);
    const bool layer = rb == RouteBasis::Stock;
    RouteWorkspace ws;
    auto chain_one = [&](const double* trims, const double* xt, double* out) {
        route.chain_cv_rows(x, 1, trims, false, xt, layer, out, ws);
    };
    auto lab_of_row = [&](const double* trims, const double* xt) {
        double cvrow[3];
        chain_one(trims, xt, cvrow);
        double lab[3];
        route.lab_rows(cvrow, 1, lab);
        return std::array<double, 3>{lab[0], lab[1], lab[2]};
    };
    const double zero[3] = {0.0, 0.0, 0.0};
    const std::array<double, 3> lab0 = lab_of_row(zero, nullptr);
    const std::array<double, 3> labr = lab_of_row(values, xt_on ? C : nullptr);
    auto resid = [&](const double* tb, double out[2]) {
        const double tr[3] = {tb[0], 0.0, tb[1]};
        double cvrow[3];
        chain_one(tr, xt_on ? C : nullptr, cvrow);
        double ap0[3];
        route.adx16_to_aces(cvrow, 1, ap0);
        out[0] = ap0[0] - ap0[1];
        out[1] = ap0[2] - ap0[1];
    };
    const double sqrt_eps = 1.4901161193847656e-08;
    ResidualFunction fun = [&](const double* xx, double* out) { resid(xx, out); };
    JacobianFunction jac = [&](const double* xx, double* out) {
        double f0[2];
        resid(xx, f0);
        for (int j = 0; j < 2; ++j) {
            double h = sqrt_eps * (xx[j] >= 0.0 ? 1.0 : -1.0) * std::max(1.0, std::fabs(xx[j]));
            double xp[2] = {xx[0], xx[1]};
            xp[j] += h;
            double f1[2];
            resid(xp, f1);
            const double dx = xp[j] - xx[j];
            out[0 * 2 + j] = (f1[0] - f0[0]) / dx;
            out[1 * 2 + j] = (f1[1] - f0[1]) / dx;
        }
    };
    // Start at the densities that give the three channels equal code values:
    // from 0, a large error can end on a false root.
    double c0[3];
    chain_one(zero, xt_on ? C : nullptr, c0);
    static const double pl_scale[3] = {1.00 * 8000.0 / 65535.0, 0.92 * 8000.0 / 65535.0,
                                       0.95 * 8000.0 / 65535.0};
    const double x0[2] = {(c0[1] - c0[0]) / pl_scale[0], (c0[1] - c0[2]) / pl_scale[2]};
    const double lb[2] = {-std::numeric_limits<double>::infinity(),
                          -std::numeric_limits<double>::infinity()};
    const double ub[2] = {std::numeric_limits<double>::infinity(),
                          std::numeric_limits<double>::infinity()};
    LeastSquaresOptions options;
    options.ftol = 1e-14;
    options.xtol = 1e-14;
    options.gtol = 1e-14;
    const LeastSquaresResult sol = bounded_least_squares_trf(2, 2, x0, lb, ub, fun, jac, options);
    const std::array<double, 3> nt = {sol.x[0], 0.0, sol.x[1]};
    const RouteBound b = route.bound("trimR");
    Ecn2Diag out;
    out.ready = true;
    out.ab_s0 = {lab0[1], lab0[2]};
    out.ab_rec = {labr[1], labr[2]};
    out.trimR = route.round_value("trimR", nt[0]);
    out.trimG = 0.0;
    out.trimB = route.round_value("trimB", nt[2]);
    out.cont = {nt[0], nt[2]};
    double maxfun = 0.0;
    for (double v : sol.fun) maxfun = std::max(maxfun, std::fabs(v));
    out.converged = (sol.status > 0) && maxfun < 1e-9;
    out.in_range = true;
    for (int i = 0; i < 3; ++i) {
        if (!(nt[static_cast<std::size_t>(i)] >= b.min && nt[static_cast<std::size_t>(i)] <= b.max)) {
            out.in_range = false;
        }
    }
    const double ent[3] = {out.trimR, 0.0, out.trimB};
    const std::array<double, 3> labn = lab_of_row(ent, xt_on ? C : nullptr);
    out.ab_trim = {labn[1], labn[2]};
    dg = out;
}

OJson ecn2_uv_json(const std::vector<Ecn2UvEntry>& uv) {
    OJson o = OJson::obj();
    for (const Ecn2UvEntry& e : uv) {
        if (!e.traced) o.set(e.layer, OJson::null());
        else o.set(e.layer, OJson::jnum(e.share));
    }
    return o;
}

std::string ecn2_basis_label(bool crosstalk, const std::string& basis) {
    if (!crosstalk) return "-";
    return basis == "stock" ? "Layer Basis on" : "Layer Basis off";
}

OJson run_ecn2_route(const Request& req, const std::string& project, const std::string& pack_root,
                     RunContext& ctx, std::size_t threads) {
    const std::string ecn2_rel = req.sensor + "/ecn2/" + req.stock;
    const std::string pack_dir = find_pack_dir(pack_root, {ecn2_rel}, "filmscan.calib.ecn2");
    const std::optional<double> exposure =
        req.has_exposure ? std::optional<double>(req.exposure) : std::nullopt;
    std::unique_ptr<Ecn2Route> route =
        Ecn2Route::load(req.stock, req.sensor, exposure, !req.no_locus, req.crosstalk,
                        req.grey_lift, pack_dir, project);

    // Resolve roll/chart/out paths (analysis_main:1138-1146), relative paths
    // against the job's working folder (req.base).
    auto access_path = [&](const fs::path& p) -> fs::path {
        if (p.is_absolute() || req.base.empty()) return p;
        return fs::path(req.base) / p;
    };
    fs::path roll_path(req.roll_dir);
    std::error_code ec;
    if (!fs::is_directory(access_path(roll_path), ec)) {
        throw RouteAbort("ABORT: " + fmt("roll directory %s not found", req.roll_dir.c_str()));
    }
    fs::path chart_path;
    if (fs::is_regular_file(access_path(fs::path(req.chart)), ec)) chart_path = fs::path(req.chart);
    else {
        const std::string leaf = req.chart.size() >= 4 && req.chart.compare(req.chart.size() - 4, 4, ".exr") == 0
                                     ? req.chart
                                     : req.chart + ".exr";
        chart_path = roll_path / leaf;
    }
    if (!fs::is_regular_file(access_path(chart_path), ec)) {
        throw RouteAbort("ABORT: " + fmt("chart frame %s not found", chart_path.string().c_str()));
    }
    fs::path out_path = req.out.empty() ? roll_path / "colorchecker_calibration" : fs::path(req.out);
    fs::create_directories(access_path(out_path), ec);

    Scene sc;
    load_scene(ctx, req, access_path(chart_path).string(),
               [&](const double* D, std::vector<double>& kin, std::vector<double>& K,
                   std::vector<char>& clipped, const std::function<void()>& check_cancel) {
                   check_cancel();
                   const Ecn2Route::MeasureResult m = route->measure(D);
                   kin = m.kin;
                   K = m.K;
                   clipped = m.clipped;
                   route->orientation_check(m.K.data());
                   check_cancel();
               }, sc);
    ctx.chart_check_point();


    if (req.preview_only) {
        ctx.say("patch              scan D (R G B)          APD (R G B)             flags");
        for (std::size_t p = 0; p < 24; ++p) {
            double apd[3];
            route->unenc_rows(&sc.K[3 * p], 1, apd);
            const std::string flags = join_strings(sc.flags_by_patch[p], " ");
            ctx.say(fmt("%2d %-13s %6.3f %6.3f %6.3f   %6.3f %6.3f %6.3f   %s",
                        static_cast<int>(p) + 1, patch_name(p).c_str(), sc.ex.D[p][0], sc.ex.D[p][1],
                        sc.ex.D[p][2], apd[0], apd[1], apd[2], flags.c_str()));
        }
        ctx.say("wrote " + (out_path / "chart_check.png").string());
        return events_only_result(ctx);
    }
    const N5Result ok5 = n5_admissible(sc.flags_by_patch[kN5Patch]);
    if (!ok5.ok) throw RouteAbort("ABORT: " + ok5.message);
    ctx.say(fmt("  flags so far: %d", static_cast<int>(sc.flag_rows.size())));

    ctx.progress(3, 7, "Building the model targets (light " + req.light + ")", true);
    for (const std::string& line : route->pack().warnings) ctx.say(line);
    Ecn2Model model(route->pack(), route->cube());
    const Ecn2LightSet light = ecn2_light_set(route->pack(), req.light);
    const double n5_g = route->n5_anchor(sc.K.data());
    struct Tgt {
        bool ok = false;
        std::vector<double> T;
        double s = 0.0;
        std::string error;
    };
    std::vector<Tgt> tgts;
    tgts.reserve(light.cases.size());
    for (const LightCase& lc : light.cases) {
        ctx.check_cancel();
        const std::vector<double>& R = route->pack().refs.at(lc.reference);
        const std::vector<double>& S = light.spds.at(lc.light);
        const Ecn2Model::TargetResult tr = model.target(R, S, lc.cut, n5_g);
        Tgt t;
        t.ok = tr.ok;
        t.T = tr.T;
        t.s = tr.s;
        t.error = tr.error;
        tgts.push_back(std::move(t));
    }
    if (light.central_index < 0 || static_cast<std::size_t>(light.central_index) >= tgts.size()) {
        throw std::invalid_argument("central light case index out of range");
    }
    const std::size_t central = static_cast<std::size_t>(light.central_index);
    if (!tgts[central].ok) {
        throw RouteAbort("ABORT: " + fmt("central case: %s", tgts[central].error.c_str()));
    }
    const std::vector<double>& T0 = tgts[central].T;
    const double s0 = tgts[central].s;
    if (T0.size() != 72) throw std::invalid_argument("central target shape");

    sc.usable.assign(24, 0);
    for (std::size_t p = 0; p < 24; ++p) {
        const bool tfin = std::isfinite(T0[3 * p]) && std::isfinite(T0[3 * p + 1]) &&
                          std::isfinite(T0[3 * p + 2]);
        sc.usable[p] = (!sc.nodata[p] && !sc.clipped[p] && !sc.excluded[p] && sc.ex.nonpos[p] == 0 &&
                        !sc.ex.outside[p] && tfin)
                           ? 1
                           : 0;
    }
    // target_flags: UV weights and per-patch target-admissibility flags.
    const LightCase& central_case = light.cases[central];
    const std::vector<double>& central_spd = light.spds.at(central_case.light);
    const std::vector<Ecn2UvEntry> uv_weight =
        ecn2_uv_weight(route->pack(), central_case.light, central_spd);
    {
        const std::vector<double>& R = route->pack().refs.at(central_case.reference);
        const std::vector<std::string> reasons =
            model.reasons(R, central_spd, central_case.cut, s0);
        for (std::size_t p = 0; p < 24; ++p) {
            if (reasons[p].empty()) continue;
            std::string detail;
            if (reasons[p] == "OUTSIDE_SUPPORT") {
                detail = "a layer's log exposure lies outside the sheet's support in the central case";
            } else if (reasons[p] == "OUTSIDE_CUBE") {
                detail = "the model's scanner density leaves the cube domain in the central case";
            } else {
                detail = "the model needs a negative dye amount in a layer at this exposure (signed toe amounts); no target";
            }
            add_patch_flag(sc, p, reasons[p], detail);
        }
    }
    for (std::size_t p = 0; p < 24; ++p) {
        const bool tfin = std::isfinite(T0[3 * p]) && std::isfinite(T0[3 * p + 1]) &&
                          std::isfinite(T0[3 * p + 2]);
        if (!tfin) sc.usable[p] = 0;
    }
    int usable_count = 0, grey_count = 0;
    for (std::size_t p = 0; p < 24; ++p) {
        if (!sc.usable[p]) continue;
        ++usable_count;
        if (p >= static_cast<std::size_t>(kGreysFirst) &&
            p < static_cast<std::size_t>(kGreysFirst + 6)) ++grey_count;
    }
    if (usable_count < kMinUsable || grey_count < 3) {
        throw RouteAbort("ABORT: " + fmt("%d usable patches (%d greys); at least %d and 3 needed",
                                          usable_count, grey_count, kMinUsable));
    }
    ctx.say(fmt("  %d light cases, central %s, exposure %.3f log10; %d of 24 patches usable, %d flags",
                static_cast<int>(light.cases.size()), case_label_str(central_case).c_str(), s0,
                usable_count, static_cast<int>(sc.flag_rows.size())));

    RouteWorkspace ws;
    std::vector<double> tlab0(72);
    route->target_lab(T0.data(), tlab0.data(), ws);
    std::vector<double> Kfill(72);
    for (std::size_t i = 0; i < 72; ++i) Kfill[i] = std::isfinite(sc.K[i]) ? sc.K[i] : 0.5;
    std::vector<double> ref(72);
    route->target_cv(T0.data(), 24, ref.data(), ws);

    std::vector<ScenarioTarget> scenarios(light.cases.size());
    for (std::size_t c = 0; c < light.cases.size(); ++c) {
        scenarios[c].light_case = light.cases[c];
        scenarios[c].has_target = tgts[c].ok;
        if (tgts[c].ok) { scenarios[c].T = tgts[c].T; scenarios[c].s = tgts[c].s; }
        else scenarios[c].error = tgts[c].error;
    }

    // ECN2 alternatives provider (route_ecn2.Ecn2Route.alternatives).
    AlternativesProvider provider = [&](const LightCase& lc, const double* t0) {
        (void)t0;
        std::vector<AlternativeLab> out;
        const std::vector<double>& R = route->pack().refs.at(lc.reference);
        const std::vector<double>& S = light.spds.at(lc.light);
        const std::size_t wn = route->pack().wn;
        const double n5 = route->n5_anchor(T0.data());
        struct Spec {
            std::string group, name;
            std::vector<double> sens, extra;
            bool has_extra = false;
        };
        std::vector<Spec> specs;
        const std::vector<double> original_sens = model.sens();
        for (const TailFill& t : route->pack().short_tails) {
            Spec sp;
            sp.group = "short-wave tail";
            sp.name = fmt("%s below %g nm", t.layer.c_str(), t.edge);
            sp.sens = original_sens;
            const std::size_t row = static_cast<std::size_t>(layer_pos(t.layer)) * wn;
            for (std::size_t j = 0; j < wn; ++j) {
                if (route->pack().wl[j] < t.edge) sp.sens[row + j] = t.fill[j];
            }
            specs.push_back(std::move(sp));
        }
        if (!route->pack().long_tails.empty()) {
            Spec sp;
            sp.group = "long-wave tail";
            sp.name = "all layers above their last traced sample";
            sp.sens = original_sens;
            for (const TailFill& t : route->pack().long_tails) {
                const std::size_t row = static_cast<std::size_t>(layer_pos(t.layer)) * wn;
                for (std::size_t j = 0; j < wn; ++j) {
                    if (route->pack().wl[j] > t.edge) sp.sens[row + j] = t.fill[j];
                }
            }
            specs.push_back(std::move(sp));
        }
        bool below_err = false;
        if (lc.cut <= route->pack().wl.front()) {
            std::vector<double> contrib;
            const bool ok = ecn2_light_below_exposure(route->pack(), lc.light, S, contrib);
            if (!ok) {
                below_err = true;
            } else {
                Spec sp;
                sp.group = "below 380 nm";
                sp.name = "patch reflectance held at 380 nm";
                sp.sens = original_sens;
                sp.has_extra = true;
                sp.extra.assign(72, 0.0);
                for (std::size_t p = 0; p < 24; ++p) {
                    for (int l = 0; l < 3; ++l) {
                        sp.extra[p * 3 + static_cast<std::size_t>(l)] =
                            R[p * wn + 0] * contrib[static_cast<std::size_t>(l)];
                    }
                }
                specs.push_back(std::move(sp));
            }
        }
        try {
            for (const Spec& sp : specs) {
                model.set_sens(sp.sens);
                const Ecn2Model::TargetResult r =
                    model.target(R, S, lc.cut, n5, sp.has_extra ? &sp.extra : nullptr);
                AlternativeLab row;
                row.group = sp.group;
                row.name = sp.name;
                if (!r.ok) {
                    row.has_target = false;
                    row.error = r.error;
                } else {
                    row.has_target = true;
                    row.tlab.assign(72, std::numeric_limits<double>::quiet_NaN());
                    route->target_lab(r.T.data(), row.tlab.data(), ws);
                }
                out.push_back(std::move(row));
            }
        } catch (...) {
            model.set_sens(original_sens);
            throw;
        }
        model.set_sens(original_sens);
        if (below_err) {
            AlternativeLab row;
            row.group = "below 380 nm";
            row.name = "patch reflectance held at 380 nm";
            row.has_target = false;
            row.error = "no traced sensitivity below 380 nm on this stock";
            out.push_back(std::move(row));
        }
        return out;
    };

    Ecn2Diag diag;
    const RecommendedFlagsHook hook = [&](const StageRow& rec, const RouteStage& rec_stage,
                                          std::vector<FlagRow>& out_flags) {
        const RouteBasis rb = basis_of_stage(rec_stage);
        double C[9];
        if (route->crosstalk()) ecn2_make_C(rec.values.data(), C);
        const bool layer = rb == RouteBasis::Stock;
        if (route->locus() && route->exposure() + route->lift() != 0.0) {
            std::vector<double> Xm(72);
            for (std::size_t i = 0; i < 72; ++i) Xm[i] = Kfill[i];
            if (route->crosstalk()) {
                std::vector<double> xtout(72);
                route->xt_transform_rows(Kfill.data(), 24, C, layer, xtout.data());
                Xm = xtout;
            }
            const Ecn2StockTable& tab = route->stock_table();
            double lo[3], hi[3];
            for (int c = 0; c < 3; ++c) {
                lo[c] = tab.series[static_cast<std::size_t>(c)].stops.front();
                hi[c] = tab.series[static_cast<std::size_t>(c)].stops.back();
            }
            double lo_max = std::max(lo[0], std::max(lo[1], lo[2]));
            double hi_min = std::min(hi[0], std::min(hi[1], hi[2]));
            const char* which[2] = {"measurement", "target"};
            for (int w = 0; w < 2; ++w) {
                std::vector<double> un(72);
                route->unenc_rows(w == 0 ? Xm.data() : T0.data(), 24, un.data());
                for (std::size_t p = 0; p < 24; ++p) {
                    if (!sc.usable[p]) continue;
                    bool input_out = false, dest_out = false;
                    for (int c = 0; c < 3; ++c) {
                        const Ecn2Series& ser = tab.series[static_cast<std::size_t>(c)];
                        const double h =
                            ecn2_chords(un[3 * p + static_cast<std::size_t>(c)], ser.density, ser.stops);
                        if (h < lo[c] || h > hi[c]) input_out = true;
                        const double dest = h + route->exposure() + route->lift();
                        if (dest < lo[c] || dest > hi[c]) dest_out = true;
                    }
                    std::vector<std::string> ends;
                    if (input_out) ends.push_back("input");
                    if (dest_out) ends.push_back("destination");
                    if (ends.empty()) continue;
                    std::string joined;
                    for (std::size_t i = 0; i < ends.size(); ++i) {
                        if (i) joined += " and ";
                        joined += ends[i];
                    }
                    FlagRow row;
                    row.flag = "LOCUS_FALLBACK";
                    row.where = fmt("patch %d (%s)", static_cast<int>(p) + 1, patch_name(p).c_str());
                    row.detail = fmt("%s %s outside the neutral series, %g to %g stops from mid-grey; the series goes on straight",
                                     which[w], joined.c_str(), lo_max, hi_min);
                    out_flags.push_back(std::move(row));
                    std::vector<std::string>& list = sc.flags_by_patch[p];
                    if (std::find(list.begin(), list.end(), "LOCUS_FALLBACK") == list.end()) {
                        list.push_back("LOCUS_FALLBACK");
                    }
                }
            }
        }
        ecn2_n5_diag(*route, Kfill.data(), rec.values.data(), rb, diag);
        (void)rec;
    };
    const SayCallback on_say = [&](const std::string& line) { ctx.say(line); };
    CalibrationStagesResult pass =
        calibration_pass_core(*route, central_case, central, provider, sc.K.data(), Kfill.data(),
                              sc.usable, tlab0.data(), scenarios, threads,
                              [&](int k, int n, const std::string& text, bool step) {
                                  ctx.progress(k, n, text, step);
                              },
                              hook, on_say, [&]() { ctx.check_cancel(); });

    const std::vector<RouteStage>& stage_table = route->stages();
    if (pass.recommended >= pass.stages.size() || pass.stages.size() != stage_table.size()) {
        throw std::runtime_error("calibration stage table mismatch");
    }
    const StageRow& rec_row = pass.stages[pass.recommended];
    const RouteStage& rec_stage = stage_table[pass.recommended];
    const RouteBasis rec_basis = basis_of_stage(rec_stage);
    std::vector<double> extras_rms(stage_table.size(),
                                   std::numeric_limits<double>::quiet_NaN());
    for (std::size_t i = 0; i < stage_table.size(); ++i) {
        double rms = 0.0;
        route->stage_extras(Kfill.data(), pass.stages[i].values.data(), basis_of_stage(stage_table[i]),
                            sc.usable, ref.data(), rms);
        extras_rms[i] = rms;
    }

    // Settings.
    std::vector<std::pair<std::string, std::string>> pl_settings, xt_settings;
    {
        std::map<std::string, double> vals;
        const std::vector<std::string>& params = route->params();
        for (std::size_t i = 0; i < params.size(); ++i) vals[params[i]] = rec_row.values[i];
        std::string stock_id = "LS_VISION3_";
        for (char ch : req.stock) stock_id.push_back(static_cast<char>(std::toupper(static_cast<unsigned char>(ch))));
        const double stock_val = route->locus() ? route->menu_index_value("stock", stock_id) : 0.0;
        for (const Ecn2Control& c : route->pl_controls()) {
            double v;
            if (c.name == "encoding" || c.name == "shadows") v = 0.0;
            else if (c.name == "stock") v = stock_val;
            else if (c.name == "exposure") v = route->exposure();
            else if (c.name == "greylift") v = route->menu_index_value("greylift", route->grey_lift());
            else v = vals[c.name];
            pl_settings.emplace_back(c.label, route->fval(c.name, v));
        }
        if (route->crosstalk()) {
            const std::map<std::string, double> xv = route->xt_values(rec_row.values.data(), rec_basis);
            for (const Ecn2Control& c : route->xt_controls()) {
                xt_settings.emplace_back(c.label, route->xt_fval(c.name, xv.at(c.name)));
            }
        }
    }

    // Patch columns (route_ecn2.patch_columns order).
    std::vector<std::pair<std::string, std::vector<double>>> cols;
    {
        std::vector<double> Kc(72);
        route->chain_for_values(Kfill.data(), 24, rec_row.values.data(), rec_basis, true,
                                Kc.data(), ws);
        std::vector<double> meas(72), tgt(72), tmaster(72), cor(72), resD(72);
        route->unenc_rows(sc.K.data(), 24, meas.data());
        route->unenc_rows(T0.data(), 24, tgt.data());
        route->unenc_rows(ref.data(), 24, tmaster.data());
        route->unenc_rows(Kc.data(), 24, cor.data());
        for (std::size_t i = 0; i < 72; ++i) resD[i] = cor[i] - tmaster[i];
        std::vector<char> miss(24, 0);
        for (std::size_t p = 0; p < 24; ++p) {
            miss[p] = !(std::isfinite(sc.K[3 * p]) && std::isfinite(sc.K[3 * p + 1]) &&
                        std::isfinite(sc.K[3 * p + 2])) ? 1 : 0;
            if (!miss[p]) continue;
            for (std::size_t c = 0; c < 3; ++c) {
                cor[3 * p + c] = std::numeric_limits<double>::quiet_NaN();
                resD[3 * p + c] = std::numeric_limits<double>::quiet_NaN();
            }
        }
        cols.emplace_back("measured_APD", std::move(meas));
        cols.emplace_back("target_APD", std::move(tgt));
        cols.emplace_back("target_node_APD", std::move(tmaster));
        cols.emplace_back("corrected_APD", std::move(cor));
        cols.emplace_back("residual_D", std::move(resD));
    }
    const std::vector<char> miss = [&] {
        std::vector<char> m(24, 0);
        for (std::size_t p = 0; p < 24; ++p) {
            m[p] = !(std::isfinite(sc.K[3 * p]) && std::isfinite(sc.K[3 * p + 1]) &&
                     std::isfinite(sc.K[3 * p + 2])) ? 1 : 0;
        }
        return m;
    }();

    // Compiled check.
    ctx.progress(7, 7, "Compiled check, roll frames and report", true);
    std::vector<double> Kuse;
    int nuse = 0;
    for (std::size_t p = 0; p < 24; ++p) {
        if (!sc.usable[p]) continue;
        ++nuse;
        for (int c = 0; c < 3; ++c) Kuse.push_back(Kfill[3 * p + static_cast<std::size_t>(c)]);
    }
    int exit_code = 0;
    OJson cc = OJson::obj();
    std::vector<FlagRow> final_flags = sc.flag_rows;
    for (const FlagRow& f : pass.flags) final_flags.push_back(f);
    {
        const std::optional<double> dk = route->compiled_check(
            Kuse.data(), static_cast<std::size_t>(nuse), rec_row.values.data(), rec_basis, project);
        if (!dk.has_value()) {
            cc.set("max_dk", OJson::null());
            cc.set("text", OJson::jstr("COMPILED_CHECK_SKIPPED: cc not found on PATH."));
            FlagRow row;
            row.flag = "COMPILED_CHECK_SKIPPED";
            row.where = "-";
            row.detail = "cc not found on PATH";
            final_flags.push_back(std::move(row));
        } else if (*dk > Ecn2Route::kCompiledTol) {
            exit_code = 3;
            cc.set("max_dk", OJson::jnum(*dk));
            cc.set("text", OJson::jstr(route->cc_fail_text(*dk)));
        } else {
            cc.set("max_dk", OJson::jnum(*dk));
            cc.set("text", OJson::jstr(route->cc_pass_text(*dk, static_cast<std::size_t>(nuse))));
        }
    }

    ctx.say("  writing report.json and report.html");

    OJson out = OJson::obj();
    OJson rec = OJson::obj();
    rec.set("name", OJson::jstr(rec_row.name));
    rec.set("text", OJson::jstr(rec_stage.text));
    if (route->crosstalk()) rec.set("basis_label", OJson::jstr(ecn2_basis_label(true, rec_stage.basis)));
    out.set("recommended", std::move(rec));

    OJson stages_arr = OJson::arr();
    for (std::size_t i = 0; i < stage_table.size(); ++i) {
        const RouteStage& st = stage_table[i];
        const StageRow& row = pass.stages[i];
        OJson so = OJson::obj();
        so.set("name", OJson::jstr(st.name));
        so.set("text", OJson::jstr(st.text));
        if (route->crosstalk()) so.set("basis_label", OJson::jstr(ecn2_basis_label(true, st.basis)));
        so.set("rms_density", OJson::jnum(extras_rms[i]));
        so.set("n_params", OJson::jint(static_cast<long long>(row.n_params)));
        so.set("eligible", OJson::jbool(row.eligible));
        OJson al = OJson::arr();
        for (const std::string& s : row.at_limit) al.push(OJson::jstr(s));
        so.set("at_limit", std::move(al));
        so.set("values", values_json(*route, row.values));
        so.set("in", block_json(row.in_block));
        so.set("loo_mean", OJson::jnum(row.loo_block.mean));
        so.set("loo_colours", OJson::jnum(row.loo_block.colours));
        so.set("loo_greys", OJson::jnum(row.loo_block.greys));
        so.set("loo_max", OJson::jnum(row.loo_block.max));
        so.set("loo", oj_numbers(row.loo));
        so.set("de", oj_numbers(row.de));
        stages_arr.push(std::move(so));
    }
    out.set("stages", std::move(stages_arr));
    out.set("patches", track_patches_json(sc, cols, pass.stages, pass.recommended, sc.usable, miss));

    OJson settings = OJson::obj();
    {
        OJson plo = OJson::obj();
        for (const auto& kv : pl_settings) plo.set(kv.first, OJson::jstr(kv.second));
        settings.set("printer_lights", std::move(plo));
        if (route->crosstalk()) {
            OJson xto = OJson::obj();
            for (const auto& kv : xt_settings) xto.set(kv.first, OJson::jstr(kv.second));
            settings.set("density_crosstalk", std::move(xto));
        }
    }
    out.set("settings", std::move(settings));

    OJson light_obj = OJson::obj();
    light_obj.set("label", OJson::jstr(light.label));
    light_obj.set("central", OJson::jstr(case_label_str(central_case)));
    OJson lcases = OJson::arr();
    for (const LightCase& c : light.cases) lcases.push(OJson::jstr(case_label_str(c)));
    light_obj.set("cases", std::move(lcases));
    out.set("light", std::move(light_obj));

    out.set("bracket", bracket_json(pass, route->params(), rec_row.values, false, 0));

    std::vector<AltView> alt_views;
    for (const AlternativeRow& r : pass.alternatives) alt_views.push_back(AltView{r, rec_stage.params});
    out.set("alternatives", build_alternatives_json(alt_views));
    out.set("flags", flag_json(final_flags));
    out.set("compiled_check", OJson(cc));
    out.set("exit_code", OJson::jint(exit_code));
    out.set("exposure_central", OJson::jnum(s0));
    out.set("roll_anchor", OJson::jstr(sc.roll_anchor_text));
    out.set("target_outside", OJson::null());
    {
        OJson ori = OJson::obj();
        ori.set("ok", OJson::jbool(true));
        out.set("orientation", std::move(ori));
    }
    OJson wins = OJson::arr();
    for (const Rect& r : sc.rects) {
        OJson w = OJson::arr();
        w.push(OJson::jint(r.x0)); w.push(OJson::jint(r.y0));
        w.push(OJson::jint(r.x1)); w.push(OJson::jint(r.y1));
        wins.push(std::move(w));
    }
    out.set("windows", std::move(wins));

    OJson extra = OJson::obj();
    {
        extra.set("n5_exposure_stops",
                  OJson::jnum((s0 - model.logH_mid()) / std::log10(2.0)));
        extra.set("uv_omitted_weight", ecn2_uv_json(uv_weight));
        if (diag.ready) {
            extra.set("n5_lab_ab_s0", [&] {
                OJson a = OJson::arr();
                a.push(OJson::jnum(diag.ab_s0[0]));
                a.push(OJson::jnum(diag.ab_s0[1]));
                return a;
            }());
            extra.set("n5_lab_ab_recommended", [&] {
                OJson a = OJson::arr();
                a.push(OJson::jnum(diag.ab_rec[0]));
                a.push(OJson::jnum(diag.ab_rec[1]));
                return a;
            }());
            OJson nt = OJson::obj();
            nt.set("trimR", OJson::jnum(diag.trimR));
            nt.set("trimG", OJson::jnum(diag.trimG));
            nt.set("trimB", OJson::jnum(diag.trimB));
            extra.set("n5_neutral_trims", std::move(nt));
            OJson cont = OJson::arr();
            cont.push(OJson::jnum(diag.cont[0]));
            cont.push(OJson::jnum(diag.cont[1]));
            extra.set("n5_neutral_trims_continuous", std::move(cont));
            extra.set("n5_neutral_solve_converged", OJson::jbool(diag.converged));
            extra.set("n5_neutral_trims_in_range", OJson::jbool(diag.in_range));
            OJson abt = OJson::arr();
            abt.push(OJson::jnum(diag.ab_trim[0]));
            abt.push(OJson::jnum(diag.ab_trim[1]));
            extra.set("n5_lab_ab_neutral_trims", std::move(abt));
        }
        OJson copy_o = OJson::obj();
        for (const auto& kv : extra.object) copy_o.set(kv.first, kv.second);
        out.set("route", OJson::jstr("ecn2"));
        out.set("extra", std::move(extra));
        for (auto& kv : copy_o.object) out.set(kv.first, kv.second);
    }

    // stdout summary.
    ctx.say(fmt("Recommended stage: %s (%s)", rec_row.name.c_str(), rec_stage.text.c_str()));
    ctx.say("");
    if (!xt_settings.empty()) {
        ctx.say("Density Crosstalk ADX16 (EXPERIMENTAL): Density Crosstalk ADX16.dctl");
        for (const auto& kv : xt_settings)
            ctx.say(fmt("  %-22s %s", kv.first.c_str(), kv.second.c_str()));
        ctx.say("Chain: Vision3 to ADX16.cube -> Density Crosstalk ADX16 -> Printer Lights ADX -> ADX (16-bit)");
    }
    ctx.say("Printer Lights ADX.dctl");
    for (const auto& kv : pl_settings)
        ctx.say(fmt("  %-22s %s", kv.first.c_str(), kv.second.c_str()));
    if (diag.ready) {
        const std::string suffix = diag.in_range ? "" : " (outside the slider range: nearest settings)";
        ctx.print_block_lines(fmt("\nNeutral 5 neutral trims (diagnostic): Trim R %.3f, Trim G %.3f, Trim B %.3f -> N5 a* %.2f, b* %.2f%s",
                                  diag.trimR, diag.trimG, diag.trimB, diag.ab_trim[0],
                                  diag.ab_trim[1], suffix.c_str()));
    }
    if (rec_row.name == "S0") {
        ctx.print_block_lines("\nno supported improvement over the defaults on this chart");
    }
    if (route->crosstalk()) {
        ctx.print_block_lines(
            "\nstage  basis           params  mean  colours  greys  max (patch)  rms D  "
            "held-out mean (given N5 anchor and model)  at limit");
    } else {
        ctx.print_block_lines(
            "\nstage  params  mean  colours  greys  max (patch)  rms D  "
            "held-out mean (given N5 anchor and model)  at limit");
    }
    for (std::size_t i = 0; i < stage_table.size(); ++i) {
        const RouteStage& st = stage_table[i];
        const StageRow& row = pass.stages[i];
        const std::string at_text = join_strings(at_limit_labels(*route, st, row.at_limit), ", ");
        const std::string mark = stage_mark_text(row, rec_row.name);
        const std::string maxpatch = block_max_patch_text(row.in_block);
        if (route->crosstalk()) {
            const std::string bl = ecn2_basis_label(true, st.basis);
            ctx.say(fmt("%-5s %-14s %4d  %5.2f  %6.2f  %5.2f  %5.2f (%s)  %5.3f  %9.2f  %-16s%s",
                        st.name.c_str(), bl.c_str(), static_cast<int>(row.n_params),
                        row.in_block.mean, row.in_block.colours, row.in_block.greys,
                        row.in_block.max, maxpatch.c_str(), extras_rms[i], row.loo_block.mean,
                        at_text.c_str(), mark.c_str()));
        } else {
            ctx.say(fmt("%-5s %4d  %5.2f  %6.2f  %5.2f  %5.2f (%s)  %5.3f  %9.2f  %-16s%s",
                        st.name.c_str(), static_cast<int>(row.n_params), row.in_block.mean,
                        row.in_block.colours, row.in_block.greys, row.in_block.max,
                        maxpatch.c_str(), extras_rms[i], row.loo_block.mean, at_text.c_str(),
                        mark.c_str()));
        }
    }
    print_alternatives_lines(ctx, *route, alt_views, rec_row.name);
    {
        std::set<std::string> names;
        for (const FlagRow& f : final_flags) names.insert(f.flag);
        std::string joined;
        for (const std::string& n : names) { if (!joined.empty()) joined += ", "; joined += n; }
        ctx.print_block_lines("\nflags: " + (joined.empty() ? std::string("none") : joined));
    }
    // The compiled check text is emitted from the built compiled_check object.
    {
        const std::string text = cc.object.empty() ? std::string() : [&] {
            for (const auto& kv : cc.object) if (kv.first == "text") return kv.second.string;
            return std::string();
        }();
        ctx.say(text);
    }
    {
        const auto now = std::chrono::steady_clock::now();
        (void)now;
        ctx.say("report: " + (out_path / "report.html").string());
        ctx.say(fmt("done in %d min %d s", 0, 0));
    }
    finish_event_fields(ctx, out);
    return out;
}

}  // namespace

CalibrateRunResult run_calibrate_request(const std::string& request_json,
                                         const ProgressCallback& progress,
                                         const std::function<bool()>& cancel) {
    RunContext ctx;
    ctx.progress_cb = progress;
    ctx.cancel = cancel;
    const Request req = parse_request(request_json);
    const std::string project = norm_root(req.project);
    const std::string pack_root = req.pack;
    if (req.crosstalk) require_crosstalk(project);
    const std::string route = route_of_or_fail(req.stock);
    if (route == "c41") {
        if (!req.has_paper) throw RouteAbort("ABORT: --paper is required for a C-41 stock");
        if (req.has_exposure) throw RouteAbort("ABORT: --exposure applies to ECN-2 stocks only");
        if (req.has_grey_lift) throw RouteAbort("ABORT: --grey-lift applies to ECN-2 stocks only");
        if (req.crosstalk) {
            throw RouteAbort("ABORT: " + fmt("--crosstalk applies to ECN-2 stocks only; C-41 stock %s has its own Density Crosstalk node",
                                              req.stock.c_str()));
        }
    } else {
        if (req.has_paper) {
            throw RouteAbort("ABORT: " + fmt("--paper applies to C-41 stocks only; ECN-2 stock %s has no print paper",
                                              req.stock.c_str()));
        }
        if (req.gamma != 1.0 || req.gain != 0.0) {
            throw RouteAbort("ABORT: --gamma and --gain apply to C-41 stocks only");
        }
    }
    // The jobs line is printed after the route option checks
    // and before the roll and chart folder checks.
    if (!req.jobs_line.empty()) ctx.say(req.jobs_line);
    const std::size_t threads =
        req.jobs > 0 ? static_cast<std::size_t>(std::max(1, req.jobs)) : scan_workers();
    OJson out = route == "c41" ? run_c41_route(req, project, pack_root, ctx, threads)
                               : run_ecn2_route(req, project, pack_root, ctx, threads);
    CalibrateRunResult result;
    result.json = dump_ojson(out);
    return result;
}

int render_calibrate_request(const std::string& request_json, const float* pixels,
                             int height, int width, unsigned char* out_rgb8) {
    const JsonValue j = parse_json(request_json);
    if (j.kind != JsonValue::Kind::Object) throw std::invalid_argument("render: expected an object");
    auto get_string = [&](const char* key, bool required) -> std::string {
        const JsonValue* v = j.find(key);
        if (v == nullptr || v->is_null()) {
            if (required) throw std::invalid_argument(std::string("render: missing ") + key);
            return std::string();
        }
        if (v->kind != JsonValue::Kind::String) throw std::invalid_argument(std::string("render: ") + key);
        return v->string;
    };
    const std::string route = get_string("route", true);
    const std::string stock = get_string("stock", true);
    std::string camera = get_string("camera", false);
    if (camera.empty()) camera = get_string("sensor", false);
    if (camera.empty()) throw std::invalid_argument("render: missing camera");
    std::string paper = get_string("paper", false);
    std::string project = get_string("project", false);
    if (project.empty()) {
        for (const char* key : {"project_root", "engine_root", "project_dir"}) {
            if (const JsonValue* v = j.find(key)) {
                if (v->kind == JsonValue::Kind::String) { project = v->string; break; }
            }
        }
    }
    if (project.empty()) {
        if (const char* env = std::getenv("FILMSCAN_PROJECT")) project = env;
    }
    project = norm_root(project);
    std::string pack = get_string("pack", false);
    if (pack.empty()) {
        for (const char* key : {"pack_dir", "pack_root", "packs", "packs_dir"}) {
            if (const JsonValue* v = j.find(key)) {
                if (v->kind == JsonValue::Kind::String) { pack = v->string; break; }
            }
        }
    }
    if (pack.empty()) {
        if (const char* env = std::getenv("FILMSCAN_CALIB_PACKS")) pack = env;
    }
    const std::string basis = get_string("basis", false);
    std::string phase = get_string("phase", false);
    bool before = false;
    if (const JsonValue* v = j.find("before")) {
        if (v->kind == JsonValue::Kind::Bool) before = v->boolean;
        else if (v->kind == JsonValue::Kind::Int) before = v->integer != 0;
    } else if (!phase.empty()) {
        before = phase == "before";
    } else {
        for (const char* key : {"when", "which", "render", "time"}) {
            if (const JsonValue* v = j.find(key)) {
                if (v->kind == JsonValue::Kind::String) {
                    before = v->string == "before";
                    break;
                }
                if (v->kind == JsonValue::Kind::Bool) {
                    before = v->boolean;
                    break;
                }
            }
        }
    }
    const JsonValue* values_json = j.find("values");
    if (height < 0 || width < 0) throw std::invalid_argument("render: bad image shape");
    const std::size_t n = static_cast<std::size_t>(height) * static_cast<std::size_t>(width);
    if (n > 0 && (pixels == nullptr || out_rgb8 == nullptr)) {
        throw std::invalid_argument("render: null pixel buffer");
    }
    if (route == "c41") {
        const std::string setup_dir = find_pack_dir(pack, {camera + "/" + stock + "/setup"}, "filmscan.calib.setup");
        RouteSetup setup = RouteSetup::load(setup_dir, project);
        setup.use_paper(paper, project);
        bool locus = true;
        double gamma = 1.0, gain = 0.0;
        if (const JsonValue* v = j.find("locus")) {
            if (v->kind == JsonValue::Kind::Bool) locus = v->boolean;
        }
        if (const JsonValue* v = j.find("gamma")) {
            if (v->kind == JsonValue::Kind::Int) gamma = static_cast<double>(v->integer);
            else if (v->kind == JsonValue::Kind::Double) gamma = v->number;
        }
        if (const JsonValue* v = j.find("gain")) {
            if (v->kind == JsonValue::Kind::Int) gain = static_cast<double>(v->integer);
            else if (v->kind == JsonValue::Kind::Double) gain = v->number;
        }
        if (const JsonValue* v = j.find("master")) {
            if (!v->is_null()) {
                if (v->kind == JsonValue::Kind::Object) {
                    if (const JsonValue* g = v->find("gamma")) {
                        if (g->kind == JsonValue::Kind::Int) gamma = static_cast<double>(g->integer);
                        else if (g->kind == JsonValue::Kind::Double) gamma = g->number;
                    }
                    if (const JsonValue* g2 = v->find("gain")) {
                        if (g2->kind == JsonValue::Kind::Int) gain = static_cast<double>(g2->integer);
                        else if (g2->kind == JsonValue::Kind::Double) gain = g2->number;
                    }
                }
            }
        }
        setup.configure_options(locus, gamma, gain);
        std::vector<double> values = values_from_dict(setup, values_json, before);
        RouteBasis rb = RouteBasis::Identity;
        if (!before && basis == "stock") rb = RouteBasis::Stock;
        c41_render(setup, pixels, n, values.data(), rb, out_rgb8);
        return 0;
    }
    if (route == "ecn2") {
        std::optional<double> exposure;
        if (const JsonValue* v = j.find("exposure")) {
            if (v->kind == JsonValue::Kind::Int) exposure = static_cast<double>(v->integer);
            else if (v->kind == JsonValue::Kind::Double) exposure = v->number;
        }
        std::string grey_lift;
        if (const JsonValue* v = j.find("grey_lift")) {
            if (v->kind == JsonValue::Kind::String) grey_lift = v->string;
        }
        bool locus = true;
        if (const JsonValue* v = j.find("locus")) {
            if (v->kind == JsonValue::Kind::Bool) locus = v->boolean;
        }
        bool crosstalk = false;
        if (const JsonValue* v = j.find("crosstalk")) {
            if (v->kind == JsonValue::Kind::Bool) crosstalk = v->boolean;
            else if (v->kind == JsonValue::Kind::Int) crosstalk = v->integer != 0;
        } else if (values_json != nullptr && values_json->kind == JsonValue::Kind::Object) {
            for (const char* k : {"cRR", "cGG", "cBB", "cRG", "cRB", "cGR", "cGB", "cBR", "cBG"}) {
                if (values_json->find(k) != nullptr) { crosstalk = true; break; }
            }
        }
        const std::string pack_dir = find_pack_dir(pack, {camera + "/ecn2/" + stock}, "filmscan.calib.ecn2");
        std::unique_ptr<Ecn2Route> rt =
            Ecn2Route::load(stock, camera, exposure, locus, crosstalk, grey_lift, pack_dir, project);
        std::vector<double> values = before ? std::vector<double>(rt->defaults())
                                            : values_from_dict(*rt, values_json, false);
        std::vector<double> trims(3, 0.0);
        double C[9];
        bool layer = false;
        const double* xt_C = nullptr;
        if (!before) {
            trims[0] = values[0];
            trims[1] = values[1];
            trims[2] = values[2];
            if (rt->crosstalk()) {
                static const int idx[9] = {3, 6, 7, 8, 4, 9, 10, 11, 5};
                for (int i = 0; i < 9; ++i) C[i] = values[idx[i]];
                xt_C = C;
                layer = basis == "stock";
            }
        }
        rt->render(pixels, n, trims.data(), xt_C, layer, out_rgb8);
        return 0;
    }
    throw std::invalid_argument("render: unknown route " + route);
}

}  // namespace scancore
