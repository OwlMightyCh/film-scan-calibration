#include "scancore/dctl_f32.hpp"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <regex>
#include <stdexcept>
#include <string>
#include <vector>
#include <unistd.h>

namespace scancore {
namespace {

namespace fs = std::filesystem;

std::string read_text(const std::string& path) {
    std::ifstream in(path, std::istream::binary);
    if (!in) throw std::runtime_error("cannot open " + path);
    return std::string((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
}

std::string trim(const std::string& s) {
    std::size_t a = 0, b = s.size();
    while (a < b && std::isspace(static_cast<unsigned char>(s[a]))) ++a;
    while (b > a && std::isspace(static_cast<unsigned char>(s[b - 1]))) --b;
    return s.substr(a, b - a);
}

float to_f32(const std::string& s) { return std::strtof(s.c_str(), nullptr); }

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

std::string upper(const std::string& s) {
    std::string out = s;
    for (char& c : out) c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
    return out;
}

struct Seg {
    bool has_upper = false;
    float upper = 0.0f, r0 = 0.0f, gi = 0.0f, sr = 0.0f, b0 = 0.0f, sb = 0.0f;
};

struct StockCurve {
    bool ok = false;
    float lo = 0.0f, hi = 0.0f;
    std::vector<Seg> segs;
};

StockCurve parse_print_adjustment_stock(const std::string& text, const std::string& ident) {
    static const std::regex clamp_re(
        R"(h = _fminf\(_fmaxf\(x, (-?\d+\.\d+)f\), (-?\d+\.\d+)f\);)");
    static const std::regex seg_re(
        R"((if \(h <= (-?\d+\.\d+)f\) )?\{ hr = (-?\d+\.\d+)f \+ \(h ([+-]) (\d+\.\d+)f\) \* (-?\d+\.\d+e[+-]\d+)f; hb = (-?\d+\.\d+)f \+ \(h [+-] \d+\.\d+f\) \* (-?\d+\.\d+e[+-]\d+)f; \})");
    StockCurve out;
    const std::string needle = "stock == " + ident + ")";
    std::size_t pos = 0;
    std::vector<std::string> blocks;
    while ((pos = text.find(needle, pos)) != std::string::npos) {
        const std::size_t line_start = text.rfind('\n', pos) == std::string::npos ? 0 : text.rfind('\n', pos) + 1;
        const std::string prefix = trim(text.substr(line_start, pos - line_start));
        if (prefix != "if (" && prefix != "else if (") { pos += needle.size(); continue; }
        std::size_t p = pos + needle.size();
        while (p < text.size() && (text[p] == ' ' || text[p] == '\t')) ++p;
        if (p >= text.size() || text[p] != '\n') { pos += needle.size(); continue; }
        ++p;
        while (p < text.size() && (text[p] == ' ' || text[p] == '\t')) ++p;
        if (p >= text.size() || text[p] != '{') { pos += needle.size(); continue; }
        const std::size_t body_start = p + 1;
        std::size_t q = body_start;
        std::size_t body_end = std::string::npos, close_pos = std::string::npos;
        while (q < text.size()) {
            const std::size_t nl = text.find('\n', q);
            if (nl == std::string::npos) break;
            std::size_t r = nl + 1;
            while (r < text.size() && (text[r] == ' ' || text[r] == '\t')) ++r;
            if (r < text.size() && text[r] == '}') { body_end = nl; close_pos = r; break; }
            q = nl + 1;
        }
        if (body_end == std::string::npos) break;
        const std::string body = text.substr(body_start, body_end - body_start);
        if (std::regex_search(body, clamp_re)) blocks.push_back(body);
        pos = close_pos + 1;
    }
    if (blocks.size() != 1) return out;
    const std::string& body = blocks[0];
    std::smatch cm;
    if (!std::regex_search(body, cm, clamp_re)) return out;
    out.lo = to_f32(cm[1].str());
    out.hi = to_f32(cm[2].str());
    for (auto it = std::sregex_iterator(body.begin(), body.end(), seg_re);
         it != std::sregex_iterator(); ++it) {
        const std::smatch& m = *it;
        Seg s;
        s.has_upper = m[1].matched;
        if (s.has_upper) s.upper = to_f32(m[2].str());
        s.r0 = to_f32(m[3].str());
        const double gabs = std::strtod(m[5].str().c_str(), nullptr);
        s.gi = m[4].str() == "-" ? static_cast<float>(gabs) : -static_cast<float>(gabs);
        s.sr = to_f32(m[6].str());
        s.b0 = to_f32(m[7].str());
        s.sb = to_f32(m[8].str());
        out.segs.push_back(s);
    }
    out.ok = !out.segs.empty();
    return out;
}

void parse_basis_block(const std::string& text, const std::string& ident, float m[3][3],
                       float n[3][3]) {
    for (int i = 0; i < 3; ++i)
        for (int j = 0; j < 3; ++j) {
            n[i][j] = (i == j) ? 1.0f : 0.0f;
        }
    for (int i = 0; i < 3; ++i)
        for (int j = 0; j < 3; ++j) m[i][j] = 0.0f;
    const std::string needle = "basis == " + ident + ")";
    const std::size_t pos = text.find(needle);
    if (pos == std::string::npos) return;
    std::size_t p = pos + needle.size();
    while (p < text.size() && std::isspace(static_cast<unsigned char>(text[p]))) ++p;
    if (p >= text.size() || text[p] != '{') return;
    const std::size_t end = text.find("\n    }", p + 1);
    if (end == std::string::npos) return;
    const std::string body = text.substr(p + 1, end - p - 1);
    static const std::regex assign_re(R"(\b([mn]\d\d) = (-?\d+\.\d+(?:e[+-]\d+)?)f)");
    static const char* const off_names[6] = {"m01", "m02", "m10", "m12", "m20", "m21"};
    for (auto it = std::sregex_iterator(body.begin(), body.end(), assign_re);
         it != std::sregex_iterator(); ++it) {
        const std::string name = (*it)[1].str();
        const float v = to_f32((*it)[2].str());
        if (name == "m01") m[0][1] = v;
        else if (name == "m02") m[0][2] = v;
        else if (name == "m10") m[1][0] = v;
        else if (name == "m12") m[1][2] = v;
        else if (name == "m20") m[2][0] = v;
        else if (name == "m21") m[2][1] = v;
        else if (name.size() == 3 && name[0] == 'n')
            n[name[1] - '0'][name[2] - '0'] = v;
    }
    (void)off_names;
}

void xt_f32(float pR, float pG, float pB, const float C[9], const float m[3][3],
            const float n[3][3], bool hold, float out[3]) {
    const float eye[9] = {1, 0, 0, 0, 1, 0, 0, 0, 1};
    bool ident = true;
    for (int i = 0; i < 9; ++i) if (C[i] != eye[i]) { ident = false; break; }
    if (ident) { out[0] = pR; out[1] = pG; out[2] = pB; return; }
    const float cRR = C[0], cRG = C[1], cRB = C[2];
    const float cGR = C[3], cGG = C[4], cGB = C[5];
    const float cBR = C[6], cBG = C[7], cBB = C[8];
    const float m01 = m[0][1], m02 = m[0][2], m10 = m[1][0], m12 = m[1][2], m20 = m[2][0], m21 = m[2][1];
    const float n00 = n[0][0], n01 = n[0][1], n02 = n[0][2];
    const float n10 = n[1][0], n11 = n[1][1], n12 = n[1][2];
    const float n20 = n[2][0], n21 = n[2][1], n22 = n[2][2];
    const float t00 = std::fma(cRB, n20, std::fma(cRR, n00, cRG * n10));
    const float t01 = std::fma(cRB, n21, std::fma(cRR, n01, cRG * n11));
    const float t02 = std::fma(cRB, n22, std::fma(cRR, n02, cRG * n12));
    const float t10 = std::fma(cGB, n20, std::fma(cGR, n00, cGG * n10));
    const float t11 = std::fma(cGB, n21, std::fma(cGR, n01, cGG * n11));
    const float t12 = std::fma(cGB, n22, std::fma(cGR, n02, cGG * n12));
    const float t20 = std::fma(cBB, n20, std::fma(cBR, n00, cBG * n10));
    const float t21 = std::fma(cBB, n21, std::fma(cBR, n01, cBG * n11));
    const float t22 = std::fma(cBB, n22, std::fma(cBR, n02, cBG * n12));
    float M00 = std::fma(m02, t20, std::fma(m01, t10, t00));
    float M01 = std::fma(m02, t21, std::fma(m01, t11, t01));
    float M02 = std::fma(m02, t22, std::fma(m01, t12, t02));
    float M10 = std::fma(m12, t20, std::fma(m10, t00, t10));
    float M11 = std::fma(m12, t21, std::fma(m10, t01, t11));
    float M12 = std::fma(m12, t22, std::fma(m10, t02, t12));
    float M20 = std::fma(m20, t00, m21 * t10) + t20;
    float M21 = std::fma(m20, t01, m21 * t11) + t21;
    float M22 = std::fma(m20, t02, m21 * t12) + t22;
    if (hold) {
        M00 = M00 + (1.0f - (M00 + M01 + M02));
        M11 = M11 + (1.0f - (M10 + M11 + M12));
        M22 = M22 + (1.0f - (M20 + M21 + M22));
    }
    const float ur = pR - 0.22f;
    const float ug = pG - 0.22f;
    const float ub = pB - 0.22f;
    out[0] = std::fma(M02, ub, std::fma(M01, ug, std::fma(M00, ur, 0.22f)));
    out[1] = std::fma(M12, ub, std::fma(M11, ug, std::fma(M10, ur, 0.22f)));
    out[2] = std::fma(M22, ub, std::fma(M21, ug, std::fma(M20, ur, 0.22f)));
}

void pa_f32(float pR, float pG, float pB, const StockCurve& curve, bool has_curve, float gamma,
            float gain, float pivot, float gainR, float gainG, float gainB, float out[3]) {
    if (gamma == 1.0f && gain == 0.0f && gainR == 0.0f && gainG == 0.0f && gainB == 0.0f) {
        out[0] = pR; out[1] = pG; out[2] = pB;
        return;
    }
    float r = pR, g = pG, b = pB;
    if (!has_curve) {
        r = std::fma(r - pivot, gamma, pivot) + gain;
        g = std::fma(g - pivot, gamma, pivot) + gain;
        b = std::fma(b - pivot, gamma, pivot) + gain;
    } else {
        const float gout = std::fma(g - pivot, gamma, pivot) + gain;
        float dr0 = 0.0f, db0 = 0.0f, dr1 = 0.0f, db1 = 0.0f;
        for (int e = 0; e < 2; ++e) {
            const float x = e == 1 ? gout : g;
            const float h = std::fminf(std::fmaxf(x, curve.lo), curve.hi);
            float hr = x, hb = x;
            for (const Seg& s : curve.segs) {
                if (!s.has_upper || h <= s.upper) {
                    hr = std::fma(h - s.gi, s.sr, s.r0);
                    hb = std::fma(h - s.gi, s.sb, s.b0);
                    break;
                }
            }
            if (e == 0) { dr0 = hr - h; db0 = hb - h; }
            else { dr1 = hr - h; db1 = hb - h; }
        }
        r = std::fma(r - (g + dr0), gamma, gout + dr1);
        b = std::fma(b - (g + db0), gamma, gout + db1);
        g = gout;
    }
    r = r + gainR;
    g = g + gainG;
    b = b + gainB;
    out[0] = std::fminf(std::fmaxf(r, 0.0f), 1.0f);
    out[1] = std::fminf(std::fmaxf(g, 0.0f), 1.0f);
    out[2] = std::fminf(std::fmaxf(b, 0.0f), 1.0f);
}

}  // namespace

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
            if (fs::is_regular_file(candidate, ec) && ::access(candidate.c_str(), X_OK) == 0) {
                return true;
            }
        }
        if (end == p.size()) break;
        start = end + 1;
    }
    return false;
}

std::optional<double> c41_compiled_check_f32(const RouteSetup& setup, const double* K,
                                             std::size_t n, const double* values,
                                             RouteBasis basis, const std::string& project_root) {
    if (!cc_on_path()) return std::nullopt;
    const fs::path root(project_root);
    const std::string xt_text = read_text((root / "dctl/output/Density Crosstalk.dctl").string());
    const std::string pa_text = read_text((root / "dctl/output/Print Adjustment.dctl").string());
    const std::string stem_upper = upper(setup.stem());
    float m[3][3], nb[3][3];
    parse_basis_block(xt_text, basis == RouteBasis::Stock ? ("LB_" + stem_upper) : std::string("LB_OFF"), m, nb);
    const StockCurve curve = parse_print_adjustment_stock(pa_text, "LS_" + stem_upper);
    // Control values.
    const std::vector<std::string>& params = setup.params();
    auto pv = [&](const char* name) -> double {
        for (std::size_t i = 0; i < params.size(); ++i) if (params[i] == name) return values[i];
        return 0.0;
    };
    const float C[9] = {static_cast<float>(pv("cRR")), static_cast<float>(pv("cRG")),
                        static_cast<float>(pv("cRB")), static_cast<float>(pv("cGR")),
                        static_cast<float>(pv("cGG")), static_cast<float>(pv("cGB")),
                        static_cast<float>(pv("cBR")), static_cast<float>(pv("cBG")),
                        static_cast<float>(pv("cBB"))};
    const bool have_stock = setup.locus();
    const float gamma = static_cast<float>(setup.gamma());
    const float gain = static_cast<float>(setup.gain());
    const float pivot = 0.22f;
    const float gainR = static_cast<float>(pv("gainR"));
    const float gainG = static_cast<float>(pv("gainG"));
    const float gainB = static_cast<float>(pv("gainB"));
    // Double emulation: chain_k clip true (same as route_c41.compiled_check).
    std::vector<double> k2(3 * n);
    extern void c41_chain_k(const RouteSetup&, const double*, std::size_t, const double*,
                            RouteBasis, bool, double*);
    c41_chain_k(setup, K, n, values, basis, true, k2.data());
    double dk = 0.0;
    for (std::size_t p = 0; p < n; ++p) {
        float cur[3] = {decimal_to_f32(K[3 * p]), decimal_to_f32(K[3 * p + 1]),
                        decimal_to_f32(K[3 * p + 2])};
        float x1[3];
        xt_f32(cur[0], cur[1], cur[2], C, m, nb, false, x1);
        float x2[3];
        pa_f32(x1[0], x1[1], x1[2], curve, have_stock && curve.ok, gamma, gain, pivot, gainR,
               gainG, gainB, x2);
        for (int c = 0; c < 3; ++c) {
            const double got = f32_to_decimal(static_cast<double>(x2[c]));
            const double d = std::fabs(got - k2[3 * p + static_cast<std::size_t>(c)]);
            if (d > dk) dk = d;
        }
    }
    return dk;
}

void colour_matrix_chain_f32(const RouteSetup& setup, const double* K, std::size_t n,
                       const double a_diag[3], const double sliders[6], double gain,
                       const double trims[3], int stock_index,
                       const std::string& project_root, double* out) {
    const fs::path root(project_root);
    const std::string pa_text = read_text((root / "dctl/output/Print Adjustment.dctl").string());
    const std::string stem_upper = upper(setup.stem());
    const StockCurve curve = parse_print_adjustment_stock(pa_text, "LS_" + stem_upper);
    const bool have_curve = stock_index != 0;
    if (have_curve && !curve.ok) {
        throw std::runtime_error("colour matrix chain: no Locus Stock curve in Print Adjustment.dctl");
    }
    const float md[3][3] = {{1.0f, 0.0f, 0.0f}, {0.0f, 1.0f, 0.0f}, {0.0f, 0.0f, 1.0f}};
    const float C_a[9] = {static_cast<float>(a_diag[0]), 0.0f, 0.0f,
                          0.0f, static_cast<float>(a_diag[1]), 0.0f,
                          0.0f, 0.0f, static_cast<float>(a_diag[2])};
    const float C_b[9] = {1.0f, static_cast<float>(sliders[0]), static_cast<float>(sliders[1]),
                          static_cast<float>(sliders[2]), 1.0f, static_cast<float>(sliders[3]),
                          static_cast<float>(sliders[4]), static_cast<float>(sliders[5]), 1.0f};
    const float gamma = static_cast<float>(setup.gamma());
    const float gain_f = static_cast<float>(gain);
    const float pivot = 0.22f;
    const float trim_f[3] = {static_cast<float>(trims[0]), static_cast<float>(trims[1]),
                             static_cast<float>(trims[2])};
    for (std::size_t p = 0; p < n; ++p) {
        float cur[3] = {decimal_to_f32(K[3 * p]), decimal_to_f32(K[3 * p + 1]),
                        decimal_to_f32(K[3 * p + 2])};
        float x1[3];
        xt_f32(cur[0], cur[1], cur[2], C_a, md, md, false, x1);
        float x2[3];
        pa_f32(x1[0], x1[1], x1[2], curve, have_curve, gamma, gain_f, pivot, trim_f[0],
               trim_f[1], trim_f[2], x2);
        float x3[3];
        xt_f32(x2[0], x2[1], x2[2], C_b, md, md, true, x3);
        for (int c = 0; c < 3; ++c) {
            out[3 * p + static_cast<std::size_t>(c)] =
                f32_to_decimal(static_cast<double>(x3[c]));
        }
    }
}

}  // namespace scancore
