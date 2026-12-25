#include "scancore/ecn2.hpp"

#include <algorithm>
#include <cctype>
#include <charconv>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <regex>
#include <sstream>
#include <stdexcept>

namespace scancore {
namespace {

std::string read_text(const std::string& path) {
    std::ifstream in(path, std::ios::binary);
    if (!in) throw std::runtime_error("cannot open " + path);
    return std::string((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
}

std::vector<std::string> split_lines(const std::string& text) {
    std::vector<std::string> out;
    std::size_t start = 0;
    while (start <= text.size()) {
        const std::size_t nl = text.find('\n', start);
        if (nl == std::string::npos) {
            if (start < text.size()) out.push_back(text.substr(start));
            break;
        }
        out.push_back(text.substr(start, nl - start));
        start = nl + 1;
    }
    return out;
}

std::string trim(const std::string& s) {
    std::size_t a = 0, b = s.size();
    while (a < b && std::isspace(static_cast<unsigned char>(s[a]))) ++a;
    while (b > a && std::isspace(static_cast<unsigned char>(s[b - 1]))) --b;
    return s.substr(a, b - a);
}

std::vector<std::string> split(const std::string& s, char delim) {
    std::vector<std::string> out;
    std::size_t start = 0;
    while (true) {
        const std::size_t pos = s.find(delim, start);
        if (pos == std::string::npos) {
            out.push_back(s.substr(start));
            break;
        }
        out.push_back(s.substr(start, pos - start));
        start = pos + 1;
    }
    return out;
}

std::string basename(const std::string& path) {
    return std::filesystem::path(path).filename().string();
}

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

// Python repr(float).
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
        if (ch == quote) { out.push_back('\\'); out.push_back(quote); }
        else if (ch == '\\') out += "\\\\";
        else if (ch == '\n') out += "\\n";
        else out.push_back(ch);
    }
    out.push_back(quote);
    return out;
}

std::string py_list(const std::vector<double>& v) {
    std::string out = "[";
    for (std::size_t i = 0; i < v.size(); ++i) {
        if (i > 0) out += ", ";
        out += py_float_repr(v[i]);
    }
    return out + "]";
}

// np.interp on ascending knots with FMA, explicit left/right values.
double np_interp(double x, const double* xp, const double* fp, std::size_t n,
                 bool has_left, double left, bool has_right, double right) {
    if (std::isnan(x)) return x;
    if (x < xp[0]) return has_left ? left : fp[0];
    if (x > xp[n - 1]) return has_right ? right : fp[n - 1];
    if (x == xp[n - 1]) return fp[n - 1];
    std::size_t lo = 0, hi = n - 1;
    while (hi - lo > 1) {
        const std::size_t mid = (lo + hi) / 2;
        if (xp[mid] <= x) lo = mid;
        else hi = mid;
    }
    const double slope = (fp[hi] - fp[lo]) / (xp[hi] - xp[lo]);
    return std::fma(slope, x - xp[lo], fp[lo]);
}

double interp_range(double x, const std::vector<double>& xp, const std::vector<double>& fp,
                    bool has_left, double left, bool has_right, double right) {
    return np_interp(x, xp.data(), fp.data(), xp.size(), has_left, left, has_right, right);
}

double planck_value(double wavelength_nm, double T) {
    // colour.colorimetry.blackbody.planck_law with c1=3.741771e-16,
    // c2=0.014388, n=1, multiplied by 1e-9 as sd_blackbody does.
    const double c1 = 3.741771e-16;
    const double c2 = 0.014388;
    const double n = 1.0;
    const double l = wavelength_nm * 1e-9;
    double lpow = std::pow(l, -5.0);
    const double d = 1.0 / std::expm1(c2 / (n * l * T));
    const double p = ((c1 * std::pow(n, -2.0) * lpow) / 3.14159265358979323846) * d;
    return p * 1e-9;
}

void daylight_series(const Ecn2Pack& pack, double cct, std::vector<double>& wavelengths,
                     std::vector<double>& values, bool report_warning = false) {
    (void)report_warning;
    const double T = cct * 1.4388 / 1.4380;
    double x;
    if (T <= 7000.0) {
        const double T3 = T * T * T, T2 = T * T;
        x = -4.607e9 / T3 + 2.9678e6 / T2 + 0.09911e3 / T + 0.244063;
    } else {
        const double T3 = T * T * T, T2 = T * T;
        x = -2.0064e9 / T3 + 1.9018e6 / T2 + 0.24748e3 / T + 0.23704;
    }
    const double y = -3.000 * x * x + 2.870 * x - 0.275;
    const double M = 0.0241 + 0.2562 * x - 0.7341 * y;
    double M1 = (-1.3515 - 1.7703 * x + 5.9114 * y) / M;
    double M2 = (0.0300 - 31.4424 * x + 30.0717 * y) / M;
    // np.around(M, 3)
    M1 = std::rint(M1 * 1000.0) / 1000.0;
    M2 = std::rint(M2 * 1000.0) / 1000.0;
    wavelengths = pack.daylight_basis_wl;
    values.resize(wavelengths.size());
    for (std::size_t i = 0; i < wavelengths.size(); ++i) {
        values[i] = pack.s0[i] + M1 * pack.s1[i] + M2 * pack.s2[i];
    }
}

std::string id_upper(const std::string& s) {
    std::string out = s;
    for (char& c : out) c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
    return out;
}

double to_double(const std::string& s) {
    return std::strtod(s.c_str(), nullptr);
}

const char* kLayerNames[3] = {"cyan", "magenta", "yellow"};

}  // namespace

void Ecn2Curve::s_ext(double x, double out[3]) const {
    double h = x;
    if (h < g.front()) h = g.front();
    if (h > g.back()) h = g.back();
    const double r = np_interp(h, g.data(), R.data(), g.size(), true, R.front(), true, R.back());
    const double b = np_interp(h, g.data(), B.data(), g.size(), true, B.front(), true, B.back());
    out[0] = x + r - h;
    out[1] = x;
    out[2] = x + b - h;
}

std::vector<Ecn2Control> ecn2_parse_controls(const std::string& path) {
    const std::string name = basename(path);
    std::string text;
    try {
        text = read_text(path);
    } catch (const std::exception&) {
        throw RouteAbort("ABORT: file not found: " + path);
    }
    static const std::regex re(
        R"(^DEFINE_UI_PARAMS\(\s*(\w+)\s*,\s*([^,]+?)\s*,\s*(DCTLUI_\w+)\s*,\s*(.*)\)\s*$)");
    std::vector<Ecn2Control> out;
    for (const std::string& line : split_lines(text)) {
        std::smatch m;
        if (!std::regex_match(line, m, re)) continue;
        Ecn2Control c;
        c.name = m[1].str();
        c.label = trim(m[2].str());
        c.type = m[3].str();
        const std::string rest = m[4].str();
        if (c.type == "DCTLUI_SLIDER_FLOAT") {
            c.kind = Ecn2Control::Kind::Slider;
            const std::vector<std::string> parts = split(rest, ',');
            if (parts.size() != 4) {
                throw RouteAbort("ABORT: " + fmt("%s: slider %s has %d numbers", name.c_str(),
                                                  c.name.c_str(), static_cast<int>(parts.size())));
            }
            c.default_value = to_double(parts[0]);
            c.min = to_double(parts[1]);
            c.max = to_double(parts[2]);
            c.step = to_double(parts[3]);
        } else if (c.type == "DCTLUI_CHECK_BOX") {
            c.kind = Ecn2Control::Kind::CheckBox;
            c.default_value = to_double(trim(rest));
        } else if (c.type == "DCTLUI_COMBO_BOX") {
            c.kind = Ecn2Control::Kind::ComboBox;
            std::vector<std::string> lists;
            for (std::size_t p = 0; p < rest.size();) {
                const std::size_t a = rest.find('{', p);
                if (a == std::string::npos) break;
                const std::size_t b = rest.find('}', a + 1);
                if (b == std::string::npos) break;
                lists.push_back(rest.substr(a + 1, b - a - 1));
                p = b + 1;
            }
            if (lists.size() != 2) {
                throw RouteAbort("ABORT: " + fmt("%s: combo %s has %d lists", name.c_str(),
                                                  c.name.c_str(), static_cast<int>(lists.size())));
            }
            for (const std::string& s : split(lists[0], ',')) c.ids.push_back(trim(s));
            for (const std::string& s : split(lists[1], ',')) c.labels.push_back(trim(s));
            if (c.ids.size() != c.labels.size()) {
                throw RouteAbort("ABORT: " + fmt("%s: combo %s has %d identifiers and %d labels",
                                                  name.c_str(), c.name.c_str(),
                                                  static_cast<int>(c.ids.size()),
                                                  static_cast<int>(c.labels.size())));
            }
            c.default_value = to_double(split(rest, ',')[0]);
        } else {
            throw RouteAbort("ABORT: " + fmt("%s: control %s has unknown type %s", name.c_str(),
                                              c.name.c_str(), c.type.c_str()));
        }
        out.push_back(std::move(c));
    }
    if (out.empty()) {
        throw RouteAbort("ABORT: " + fmt("%s: no DEFINE_UI_PARAMS found", name.c_str()));
    }
    return out;
}

std::map<std::string, Ecn2StockTable> ecn2_parse_printer_lights(const std::string& path) {
    const std::string text = read_text(path);
    const std::string fname = basename(path);
    const std::vector<std::string> lines = split_lines(text);
    static const std::regex legend_re(
        R"(^//\s+(\d+)\s+Vision3 (\S+)\s+(\d+) knots, support g (-?\d+\.\d+)-(-?\d+\.\d+) D; grey trims R/G/B ([+-]\d+\.\d+)/([+-]\d+\.\d+)/([+-]\d+\.\d+) D\s*$)");
    struct Legend {
        std::string nk, s0, s1, lr, lg, lb;
    };
    std::map<std::string, Legend> legend;
    for (const std::string& line : lines) {
        std::smatch m;
        if (std::regex_match(line, m, legend_re)) {
            legend[m[2].str()] = Legend{m[3].str(), m[4].str(), m[5].str(), m[6].str(), m[7].str(), m[8].str()};
        }
    }
    static const std::regex grey_re(
        R"((?:else )?if \(stock == (LS_VISION3_\w+)\) \{ br = (-?\d+\.\d+(?:e[+-]\d+)?)f; bg = (-?\d+\.\d+(?:e[+-]\d+)?)f; bb = (-?\d+\.\d+(?:e[+-]\d+)?)f; \})");
    std::map<std::string, std::array<double, 3>> greys;
    for (const std::string& line : lines) {
        std::smatch m;
        if (std::regex_search(line, m, grey_re)) {
            greys[m[1].str()] = {to_double(m[2].str()), to_double(m[3].str()), to_double(m[4].str())};
        }
    }
    static const std::regex clamp_re(
        R"(h = _fminf\(_fmaxf\(x, (-?\d+\.\d+)f\), (-?\d+\.\d+)f\);)");
    static const std::regex seg_re(
        R"((if \(h <= (-?\d+\.\d+)f\) )?\{ hr = (-?\d+\.\d+)f \+ \(h ([+-]) (\d+\.\d+)f\) \* (-?\d+\.\d+e[+-]\d+)f; hb = (-?\d+\.\d+)f \+ \(h [+-] \d+\.\d+f\) \* (-?\d+\.\d+e[+-]\d+)f; \})");
    const char* stocks[4] = {"50D", "250D", "200T", "500T"};
    std::map<std::string, Ecn2StockTable> out;
    for (const char* key : stocks) {
        const std::string k = key;
        auto lit = legend.find(k);
        if (lit == legend.end()) {
            throw std::invalid_argument(fmt("%s: stock %s absent from the legend comment", fname.c_str(), k.c_str()));
        }
        const std::string ident = "LS_VISION3_" + id_upper(k);
        std::vector<std::string> blocks;
        const std::string needle = "stock == " + ident + ")";
        std::size_t pos = 0;
        while ((pos = text.find(needle, pos)) != std::string::npos) {
            // (?:^|\n)[ \t]*(?:else )?if (stock == IDENT)[ \t]*\n[ \t]*\{
            const std::size_t line_start = text.rfind('\n', pos) == std::string::npos ? 0 : text.rfind('\n', pos) + 1;
            const std::string prefix = trim(text.substr(line_start, pos - line_start));
            if (prefix != "if" && prefix != "if (" && prefix != "else if" && prefix != "else if (") {
                pos += needle.size();
                continue;
            }
            std::size_t p = pos + needle.size();
            while (p < text.size() && (text[p] == ' ' || text[p] == '\t')) ++p;
            if (p >= text.size() || text[p] != '\n') { pos += needle.size(); continue; }
            ++p;
            while (p < text.size() && (text[p] == ' ' || text[p] == '\t')) ++p;
            if (p >= text.size() || text[p] != '{') { pos += needle.size(); continue; }
            const std::size_t body_start = p + 1;
            std::size_t q = body_start;
            std::size_t body_end = std::string::npos;
            std::size_t close_pos = std::string::npos;
            while (q < text.size()) {
                const std::size_t nl = text.find('\n', q);
                if (nl == std::string::npos) break;
                std::size_t r = nl + 1;
                while (r < text.size() && (text[r] == ' ' || text[r] == '\t')) ++r;
                if (r < text.size() && text[r] == '}') {
                    body_end = nl;
                    close_pos = r;
                    break;
                }
                q = nl + 1;
            }
            if (body_end == std::string::npos) break;
            const std::string body = text.substr(body_start, body_end - body_start);
            if (std::regex_search(body, clamp_re)) blocks.push_back(body);
            pos = close_pos + 1;
        }
        if (blocks.size() != 1) {
            throw std::invalid_argument(fmt("%s: %d locus blocks in the DCTL", k.c_str(),
                                            static_cast<int>(blocks.size())));
        }
        const std::string& body = blocks[0];
        std::smatch cm;
        std::vector<double> g, R, B;
        double lo = 0.0, hi = 0.0;
        bool saw_clamp = false;
        std::size_t last_sr_idx = 0, last_sb_idx = 0;
        std::vector<double> seg_sr, seg_sb;
        std::vector<double> seg_upper;
        std::vector<Ecn2Segment> segs_out;
        bool first = true;
        for (auto it = std::sregex_iterator(body.begin(), body.end(), seg_re);
             it != std::sregex_iterator(); ++it) {
            const std::smatch& m = *it;
            const bool has_upper = m[1].matched;
            const double upper = has_upper ? to_double(m[2].str()) : 0.0;
            const double r0 = to_double(m[3].str());
            const std::string sign = m[4].str();
            const double gabs = to_double(m[5].str());
            const double gi = sign == "-" ? gabs : -gabs;
            const double sr = to_double(m[6].str());
            const double b0 = to_double(m[7].str());
            const double sb = to_double(m[8].str());
            seg_upper.push_back(upper);
            seg_sr.push_back(sr);
            seg_sb.push_back(sb);
            g.push_back(gi);
            R.push_back(r0);
            B.push_back(b0);
            last_sr_idx = seg_sr.size() - 1;
            last_sb_idx = seg_sb.size() - 1;
            first = false;
            segs_out.push_back({has_upper, upper, r0, gi, sr, b0, sb});
        }
        if (!first) {
            const std::size_t clpos = body.find("_fminf");
            if (clpos != std::string::npos) {
                std::smatch c2;
                if (std::regex_search(body, c2, clamp_re)) {
                    lo = to_double(c2[1].str());
                    hi = to_double(c2[2].str());
                    saw_clamp = true;
                }
            }
        }
        if (!saw_clamp || g.empty()) {
            throw std::invalid_argument(fmt("%s: block does not parse", k.c_str()));
        }
        const double dg = hi - g.back();
        g.push_back(hi);
        R.push_back(R.back() + dg * seg_sr[last_sr_idx]);
        B.push_back(B.back() + dg * seg_sb[last_sb_idx]);
        const Legend& lg = lit->second;
        if (std::fabs(g.front() - lo) > 1e-9 || static_cast<int>(g.size()) != std::stoi(lg.nk)) {
            throw std::invalid_argument(fmt("%s: %d knots parsed (clamp low %g vs g[0] %g), legend says %s",
                                            k.c_str(), static_cast<int>(g.size()), lo, g.front(), lg.nk.c_str()));
        }
        if (std::fabs(g.front() - to_double(lg.s0)) > 6e-5 || std::fabs(g.back() - to_double(lg.s1)) > 6e-5) {
            throw std::invalid_argument(fmt("%s: support %g-%g differs from legend %s-%s",
                                            k.c_str(), g.front(), g.back(), lg.s0.c_str(), lg.s1.c_str()));
        }
        for (std::size_t i = 0; i + 1 < seg_upper.size(); ++i) {
            if (std::fabs(seg_upper[i] - g[i + 1]) > 1e-6) {
                throw std::invalid_argument(fmt("%s: segment %d upper bound %g differs from knot %g",
                                                k.c_str(), static_cast<int>(i), seg_upper[i], g[i + 1]));
            }
        }
        auto git = greys.find(ident);
        if (git == greys.end()) {
            throw std::invalid_argument(fmt("%s: no grey trim line for %s", k.c_str(), ident.c_str()));
        }
        const std::array<double, 3>& gt = git->second;
        const double gl[3] = {to_double(lg.lr), to_double(lg.lg), to_double(lg.lb)};
        if (std::fabs(gt[0] - gl[0]) > 6e-5 || std::fabs(gt[1] - gl[1]) > 6e-5 ||
            std::fabs(gt[2] - gl[2]) > 6e-5) {
            throw std::invalid_argument(fmt("%s: grey trims %s differ from legend %s/%s/%s",
                                            k.c_str(), py_list({gt[0], gt[1], gt[2]}).c_str(),
                                            lg.lr.c_str(), lg.lg.c_str(), lg.lb.c_str()));
        }
        Ecn2StockTable tab;
        tab.curve.g = std::move(g);
        tab.curve.R = std::move(R);
        tab.curve.B = std::move(B);
        tab.grey = gt;
        tab.id = ident;
        tab.clamp_lo = lo;
        tab.clamp_hi = hi;
        tab.segs = std::move(segs_out);
        out[k] = std::move(tab);
    }
    return out;
}

std::map<std::string, Ecn2CrosstalkTable> ecn2_parse_crosstalk(const std::string& path) {
    const std::string text = read_text(path);
    const std::string fname = basename(path);
    static const std::regex legend_re(
        R"(^//\s+(\d+)\s+Vision3 (\S+)\s+pivot APD R/G/B (-?\d+\.\d+)/(-?\d+\.\d+)/(-?\d+\.\d+) D; neutral direction R/G/B (-?\d+\.\d+)/1/(-?\d+\.\d+); Sn off-diagonals m01 m02 m10 m12 m20 m21 = ((?:-?\d+\.\d+ ){5}-?\d+\.\d+), cond2 (\d+\.\d+)\s*$)");
    struct Legend {
        std::array<double, 3> pivot{};
        std::array<double, 3> t{};
        std::array<double, 6> sn{};
    };
    std::map<std::string, Legend> legend;
    for (const std::string& line : split_lines(text)) {
        std::smatch m;
        if (std::regex_match(line, m, legend_re)) {
            Legend lg;
            lg.pivot = {to_double(m[3].str()), to_double(m[4].str()), to_double(m[5].str())};
            lg.t = {to_double(m[6].str()), 1.0, to_double(m[7].str())};
            std::istringstream ss(m[8].str());
            for (int i = 0; i < 6; ++i) {
                std::string tok;
                ss >> tok;
                lg.sn[i] = to_double(tok);
            }
            legend[m[2].str()] = lg;
        }
    }
    // blocks: if (stock == XS_VISION3_... ) { ... \n    }
    std::map<std::string, std::string> blocks;
    const std::string needle = "if (stock == ";
    std::size_t pos = 0;
    while ((pos = text.find(needle, pos)) != std::string::npos) {
        std::size_t p = pos + needle.size();
        std::size_t id_end = p;
        while (id_end < text.size() &&
               (std::isalnum(static_cast<unsigned char>(text[id_end])) || text[id_end] == '_')) ++id_end;
        const std::string ident = text.substr(p, id_end - p);
        p = id_end;
        while (p < text.size() && (text[p] == ' ' || text[p] == '\t' || text[p] == '\n' ||
                                   text[p] == '\r')) ++p;
        if (p < text.size() && text[p] == ')') ++p;
        while (p < text.size() && (text[p] == ' ' || text[p] == '\t' || text[p] == '\n' ||
                                   text[p] == '\r')) ++p;
        if (p < text.size() && text[p] == '{') {
            const std::size_t body_start = p + 1;
            const std::size_t end = text.find("\n    }", body_start);
            if (end != std::string::npos) {
                blocks[ident] = text.substr(body_start, end - body_start);
                pos = end + 6;
                continue;
            }
        }
        pos += needle.size();
    }
    static const std::regex assign_re(
        R"(\b([pmnt]\w+) = (-?\d+\.\d+(?:e[+-]\d+)?)f)");
    const char* stocks[4] = {"50D", "250D", "200T", "500T"};
    std::map<std::string, Ecn2CrosstalkTable> out;
    for (const char* key : stocks) {
        const std::string k = key;
        const std::string ident = "XS_VISION3_" + id_upper(k);
        auto lit = legend.find(k);
        if (lit == legend.end()) {
            throw std::invalid_argument(fmt("%s: stock %s absent from the legend comment", fname.c_str(), k.c_str()));
        }
        auto bit = blocks.find(ident);
        if (bit == blocks.end()) {
            throw std::invalid_argument(fmt("%s: no block for %s", fname.c_str(), ident.c_str()));
        }
        std::map<std::string, double> v;
        for (auto it = std::sregex_iterator(bit->second.begin(), bit->second.end(), assign_re);
             it != std::sregex_iterator(); ++it) {
            v[(*it)[1].str()] = to_double((*it)[2].str());
        }
        const char* need[] = {"pR", "pG", "pB", "tR", "tB", "m01", "m02", "m10", "m12", "m20", "m21",
                              "n00", "n01", "n02", "n10", "n11", "n12", "n20", "n21", "n22"};
        for (const char* n : need) {
            if (!v.count(n)) {
                throw std::invalid_argument(fmt("%s: block %s is incomplete", fname.c_str(), ident.c_str()));
            }
        }
        Ecn2CrosstalkTable tab;
        tab.P = {v["pR"], v["pG"], v["pB"]};
        tab.t = {v["tR"], 1.0, v["tB"]};
        double Sn[3][3] = {{1.0, v["m01"], v["m02"]}, {v["m10"], 1.0, v["m12"]}, {v["m20"], v["m21"], 1.0}};
        double N[3][3];
        for (int i = 0; i < 3; ++i) {
            for (int j = 0; j < 3; ++j) {
                tab.Sn[i][j] = Sn[i][j];
                N[i][j] = v["n" + std::to_string(i) + std::to_string(j)];
                tab.N[i][j] = N[i][j];
            }
        }
        double err = 0.0;
        for (int i = 0; i < 3; ++i) {
            for (int j = 0; j < 3; ++j) {
                double sum = 0.0;
                for (int t = 0; t < 3; ++t) sum += Sn[i][t] * N[t][j];
                const double d = std::fabs(sum - (i == j ? 1.0 : 0.0));
                if (d > err) err = d;
            }
        }
        if (err >= 1e-6) {
            throw std::invalid_argument(fmt("%s: Sn N differs from I by %.3g", ident.c_str(), err));
        }
        const Legend& lg = lit->second;
        const std::array<double, 6> pm = {Sn[0][1], Sn[0][2], Sn[1][0], Sn[1][2], Sn[2][0], Sn[2][1]};
        auto compare = [&](const char* label, const std::vector<double>& a, const std::vector<double>& b) {
            double m = 0.0;
            for (std::size_t i = 0; i < a.size(); ++i) m = std::max(m, std::fabs(a[i] - b[i]));
            if (m > 6e-5) {
                throw std::invalid_argument(fmt("%s: %s %s differs from legend %s", k.c_str(), label,
                                                py_list(a).c_str(), py_list(b).c_str()));
            }
        };
        compare("pivot", {tab.P[0], tab.P[1], tab.P[2]}, {lg.pivot[0], lg.pivot[1], lg.pivot[2]});
        compare("neutral direction", {tab.t[0], tab.t[1], tab.t[2]}, {lg.t[0], lg.t[1], lg.t[2]});
        compare("Sn off-diagonals", {pm[0], pm[1], pm[2], pm[3], pm[4], pm[5]},
                {lg.sn[0], lg.sn[1], lg.sn[2], lg.sn[3], lg.sn[4], lg.sn[5]});
        tab.id = ident;
        out[k] = std::move(tab);
    }
    return out;
}

bool ecn2_light_on(const Ecn2Pack& pack, const std::string& light_name,
                   const std::vector<double>& wl, std::vector<double>& out) {
    out.resize(wl.size());
    auto ill = pack.illums.find(light_name);
    if (ill != pack.illums.end()) {
        for (std::size_t i = 0; i < wl.size(); ++i) {
            out[i] = interp_range(wl[i], pack.illum_wl, ill->second, true, 0.0, false, 0.0);
        }
        return true;
    }
    if (light_name.rfind("P", 0) == 0) {
        const double cct = to_double(light_name.substr(1));
        for (std::size_t i = 0; i < wl.size(); ++i) out[i] = planck_value(wl[i], cct);
        return true;
    }
    if (light_name.rfind("D", 0) == 0) {
        const double cct = to_double(light_name.substr(1));
        std::vector<double> bw, bv;
        daylight_series(pack, cct, bw, bv);
        for (std::size_t i = 0; i < wl.size(); ++i) {
            out[i] = interp_range(wl[i], bw, bv, true, 0.0, false, 0.0);
        }
        return true;
    }
    return false;
}

bool ecn2_light_below_exposure(const Ecn2Pack& pack, const std::string& light_name,
                               const std::vector<double>& spd_wl, std::vector<double>& out) {
    bool any = false;
    for (int l = 0; l < 3; ++l) {
        const auto& w = pack.layers[static_cast<std::size_t>(l)].traced_wl;
        if (!w.empty() && w.front() < pack.wl.front()) any = true;
    }
    if (!any) return false;
    std::vector<double> ge(81);
    for (int i = 0; i < 81; ++i) ge[static_cast<std::size_t>(i)] = 300.0 + i;
    std::vector<double> ext;
    if (!ecn2_light_on(pack, light_name, ge, ext)) return false;
    const double scale = ext.back() > 0.0 ? spd_wl[0] / ext.back() : 1.0;
    std::vector<double> lo(80);
    for (int i = 0; i < 80; ++i) lo[static_cast<std::size_t>(i)] = ext[static_cast<std::size_t>(i)] * scale;
    out.assign(3, 0.0);
    for (int l = 0; l < 3; ++l) {
        const auto& lay = pack.layers[static_cast<std::size_t>(l)];
        double sum = 0.0;
        for (int i = 0; i < 80; ++i) {
            const double g = 300.0 + static_cast<double>(i);
            sum += np_interp(g, lay.traced_wl.data(), lay.traced_val.data(),
                             lay.traced_wl.size(), true, 0.0, true, 0.0) * lo[static_cast<std::size_t>(i)];
        }
        out[static_cast<std::size_t>(l)] = sum;
    }
    return true;
}

Ecn2LightSet ecn2_light_set(const Ecn2Pack& pack, const std::string& spec) {
    Ecn2LightSet out;
    auto illum = [&](const std::string& name) -> std::vector<double> {
        auto it = pack.illums.find(name);
        if (it == pack.illums.end()) throw std::runtime_error("ecn2 pack: missing illuminant " + name);
        std::vector<double> vals(pack.wn);
        for (std::size_t j = 0; j < pack.wn; ++j) {
            double v = interp_range(pack.wl[j], pack.illum_wl, it->second, true, 0.0, true, 0.0);
            v = std::max(v, 0.0);
            vals[j] = v;
        }
        return vals;
    };
    auto d_series = [&](double cct) {
        std::vector<double> wl, vals;
        daylight_series(pack, cct, wl, vals);
        std::vector<double> out_vals(pack.wn);
        for (std::size_t j = 0; j < pack.wn; ++j) {
            double v = interp_range(pack.wl[j], wl, vals, true, 0.0, true, 0.0);
            out_vals[j] = std::max(v, 0.0);
        }
        return out_vals;
    };
    auto planck_series = [&](double cct) {
        std::vector<double> out_vals(pack.wn);
        for (std::size_t j = 0; j < pack.wn; ++j) {
            out_vals[j] = std::max(planck_value(pack.wl[j], cct), 0.0);
        }
        return out_vals;
    };
    const char* refs[2] = {"babel_average", "cc_ohta"};
    if (spec == "daylight") {
        out.label = "daylight";
        const char* ill[3] = {"D50", "D55", "D65"};
        for (const char* r : refs) {
            for (const char* i : ill) {
                out.cases.push_back(LightCase{r, i, 380.0});
                out.cases.push_back(LightCase{r, i, 400.0});
            }
        }
        out.central_index = 2;
        for (const char* i : ill) out.spds[i] = illum(i);
        return out;
    }
    std::string name;
    std::vector<double> spd;
    if (spec == "A") {
        out.label = "A";
        name = "A";
        spd = illum("A");
    } else if (spec.rfind("D:", 0) == 0) {
        const std::string rest = spec.substr(2);
        char* end = nullptr;
        const double cct = std::strtod(rest.c_str(), &end);
        if (end == rest.c_str() || *end != '\0') {
            throw RouteAbort("ABORT: --light " + py_str_repr(spec) + ": D:<CCT> needs a number");
        }
        out.label = spec;
        name = fmt("D%g", cct);
        spd = d_series(cct);
    } else if (spec.rfind("P:", 0) == 0) {
        const std::string rest = spec.substr(2);
        char* end = nullptr;
        const double cct = std::strtod(rest.c_str(), &end);
        if (end == rest.c_str() || *end != '\0') {
            throw RouteAbort("ABORT: --light " + py_str_repr(spec) + ": P:<CCT> needs a number");
        }
        out.label = spec;
        name = fmt("P%g", cct);
        spd = planck_series(cct);
    } else {
        throw RouteAbort("ABORT: --light must be daylight, D:<CCT>, A or P:<CCT>");
    }
    for (const char* r : refs) {
        out.cases.push_back(LightCase{r, name, 380.0});
        out.cases.push_back(LightCase{r, name, 400.0});
    }
    out.central_index = 0;
    out.spds[name] = std::move(spd);
    return out;
}

std::vector<Ecn2UvEntry> ecn2_uv_weight(const Ecn2Pack& pack, const std::string& light_name,
                                        const std::vector<double>& spd_wl) {
    std::vector<double> ge(81);
    for (int i = 0; i < 81; ++i) ge[static_cast<std::size_t>(i)] = 300.0 + i;
    std::vector<double> ext;
    auto ill = pack.illums.find(light_name);
    if (ill != pack.illums.end()) {
        ext.resize(81);
        for (int i = 0; i < 81; ++i) {
            ext[static_cast<std::size_t>(i)] = interp_range(
                ge[static_cast<std::size_t>(i)], pack.illum_wl, ill->second, true, 0.0, false, 0.0);
        }
    } else if (light_name.rfind("P", 0) == 0) {
        const double cct = to_double(light_name.substr(1));
        ext.resize(81);
        for (int i = 0; i < 81; ++i) ext[static_cast<std::size_t>(i)] = planck_value(ge[static_cast<std::size_t>(i)], cct);
    } else if (light_name.rfind("D", 0) == 0) {
        const double cct = to_double(light_name.substr(1));
        std::vector<double> wl, vals;
        daylight_series(pack, cct, wl, vals);
        ext.resize(81);
        for (int i = 0; i < 81; ++i) {
            ext[static_cast<std::size_t>(i)] = interp_range(
                ge[static_cast<std::size_t>(i)], wl, vals, true, 0.0, false, 0.0);
        }
    } else {
        return {};
    }
    const double scale = ext[80] > 0.0 ? spd_wl[0] / ext[80] : 1.0;
    std::vector<double> lo(80);
    for (int i = 0; i < 80; ++i) lo[static_cast<std::size_t>(i)] = ext[static_cast<std::size_t>(i)] * scale;
    std::vector<Ecn2UvEntry> out;
    for (int l = 0; l < 3; ++l) {
        Ecn2UvEntry e;
        e.layer = kLayerNames[l];
        const Ecn2Pack::Layer& lay = pack.layers[l];
        const std::vector<double>& w = lay.uv_wl;
        const std::vector<double>& v = lay.uv_val;
        if (w.empty() || !(w.front() < pack.wl.front())) {
            e.traced = false;
            out.push_back(e);
            continue;
        }
        e.traced = true;
        double sum_lo = 0.0;
        for (int i = 0; i < 80; ++i) {
            const double g = static_cast<double>(i) + 300.0;
            double sv = np_interp(g, w.data(), v.data(), w.size(), true, 0.0, true, 0.0);
            if (!(g >= w.front())) sv = 0.0;
            sum_lo += sv * lo[static_cast<std::size_t>(i)];
        }
        double sum_in = 0.0;
        for (std::size_t j = 0; j < pack.wn; ++j) {
            const double sv = np_interp(pack.wl[j], w.data(), v.data(), w.size(), true, 0.0, true, 0.0);
            sum_in += sv * spd_wl[j];
        }
        e.share = sum_lo + sum_in > 0.0 ? sum_lo / (sum_lo + sum_in) : 0.0;
        out.push_back(e);
    }
    return out;
}

}  // namespace scancore
