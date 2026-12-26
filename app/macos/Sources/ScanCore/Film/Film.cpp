#include "scancore/film.hpp"

#include <cctype>
#include <cmath>
#include <stdexcept>
#include <string>

namespace scancore {
namespace {

double value_of(const ControlValues& values, const Controls& controls, const char* name) {
    auto it = values.find(name);
    if (it != values.end()) return it->second;
    return controls.at(name).default_value;
}

// Print Adjustment curve lookup key: the stock's own stem when the selected
// Locus Stock matches it, else the legend stem whose LS_ identifier matches.
const Curve* pick_curve(const Controls& controls, const std::map<std::string, Curve>& curves,
                        const std::string& stem, double stock_value) {
    long stock = static_cast<long>(std::rint(stock_value));
    if (stock == 0) return nullptr;
    const Control& sc = controls.at("stock");
    if (stock < 0 || stock >= static_cast<long>(sc.ids.size())) {
        throw std::runtime_error("Locus Stock index " + std::to_string(stock) + " out of range");
    }
    const std::string& ident = sc.ids[static_cast<size_t>(stock)];
    std::string key;
    std::string upper_stem = stem;
    for (char& c : upper_stem) c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
    if (ident == "LS_" + upper_stem) {
        key = stem;
    } else {
        for (const auto& kv : curves) {
            std::string name = kv.first;
            for (char& c : name) c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
            if ("LS_" + name == ident) {
                key = kv.first;
                break;
            }
        }
        if (key.empty()) throw std::runtime_error("unknown Locus Stock " + ident);
    }
    auto it = curves.find(key);
    if (it == curves.end()) throw std::runtime_error("missing Locus curve " + key);
    return &it->second;
}

}  // namespace

void density_crosstalk(const double* k, size_t n, const ControlValues& values,
                       const Controls& controls, const std::map<std::string, Basis>& bases,
                       const std::string& /*stem*/, double* out) {
    static const char* const names[9] = {"cRR", "cRG", "cRB", "cGR", "cGG",
                                         "cGB", "cBR", "cBG", "cBB"};
    double C[3][3];
    bool identity = true;
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 3; ++c) {
            C[r][c] = value_of(values, controls, names[3 * r + c]);
            if (C[r][c] != (r == c ? 1.0 : 0.0)) identity = false;
        }
    }
    if (identity) {
        for (size_t i = 0; i < 3 * n; ++i) out[i] = k[i];
        return;
    }
    const Control& basis_ctrl = controls.at("basis");
    long basis = static_cast<long>(std::rint(value_of(values, controls, "basis")));
    if (basis < 0 || basis >= static_cast<long>(basis_ctrl.ids.size())) {
        throw std::runtime_error("Layer Basis index " + std::to_string(basis) + " out of range");
    }
    const std::string& ident = basis_ctrl.ids[static_cast<size_t>(basis)];
    double Sn[3][3];
    double N[3][3];
    if (ident == "LB_OFF") {
        for (int r = 0; r < 3; ++r) {
            for (int c = 0; c < 3; ++c) {
                Sn[r][c] = r == c ? 1.0 : 0.0;
                N[r][c] = r == c ? 1.0 : 0.0;
            }
        }
    } else {
        auto it = bases.find(ident);
        if (it == bases.end()) throw std::runtime_error("unknown layer basis " + ident);
        for (int r = 0; r < 3; ++r) {
            for (int c = 0; c < 3; ++c) {
                Sn[r][c] = it->second.sn[r][c];
                N[r][c] = it->second.n[r][c];
            }
        }
    }
    double t[3][3];  // C @ N
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 3; ++c) {
            t[r][c] = C[r][0] * N[0][c] + C[r][1] * N[1][c] + C[r][2] * N[2][c];
        }
    }
    double M[3][3];  // Sn @ (C @ N)
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 3; ++c) {
            M[r][c] = Sn[r][0] * t[0][c] + Sn[r][1] * t[1][c] + Sn[r][2] * t[2][c];
        }
    }
    if (std::rint(value_of(values, controls, "hold")) != 0.0) {
        for (int r = 0; r < 3; ++r) {
            M[r][r] += 1.0 - (M[r][0] + M[r][1] + M[r][2]);
        }
    }
    for (size_t p = 0; p < n; ++p) {
        const double* q = k + 3 * p;
        double u0 = q[0] - kPrintPivot;
        double u1 = q[1] - kPrintPivot;
        double u2 = q[2] - kPrintPivot;
        double* o = out + 3 * p;
        o[0] = kPrintPivot + (M[0][0] * u0 + M[0][1] * u1 + M[0][2] * u2);
        o[1] = kPrintPivot + (M[1][0] * u0 + M[1][1] * u1 + M[1][2] * u2);
        o[2] = kPrintPivot + (M[2][0] * u0 + M[2][1] * u1 + M[2][2] * u2);
    }
}

void print_adjustment(const double* k, size_t n, const ControlValues& values,
                      const Controls& controls, const std::map<std::string, Curve>& curves,
                      const std::string& stem, double* out) {
    double gamma = value_of(values, controls, "gamma");
    double gain = value_of(values, controls, "gain");
    double pivot = value_of(values, controls, "pivot");
    double trim[3] = {value_of(values, controls, "gainR"), value_of(values, controls, "gainG"),
                      value_of(values, controls, "gainB")};
    if (gamma == 1.0 && gain == 0.0 && trim[0] == 0.0 && trim[1] == 0.0 && trim[2] == 0.0) {
        for (size_t i = 0; i < 3 * n; ++i) out[i] = k[i];
        return;
    }
    if (std::rint(value_of(values, controls, "literal")) != 0.0) {
        double m = 1.0 + gain;
        for (size_t p = 0; p < n; ++p) {
            for (int c = 0; c < 3; ++c) {
                double x = k[3 * p + c];
                if (x < 0.0) x = 0.0;  // max(x, 0.0)
                double v = m * std::pow(x, gamma) + trim[c];
                if (v < 0.0) v = 0.0;
                if (v > 1.0) v = 1.0;
                out[3 * p + c] = v;
            }
        }
        return;
    }
    const Curve* curve = pick_curve(controls, curves, stem, value_of(values, controls, "stock"));
    bool fast = gamma == 1.0 && gain == 0.0 && trim[0] == 0.0 && trim[1] == 0.0 && trim[2] == 0.0;
    for (size_t p = 0; p < n; ++p) {
        const double* q = k + 3 * p;
        double v[3];
        if (curve == nullptr) {
            // locus_follow_dctl.py:265 plain Print Adjustment
            for (int c = 0; c < 3; ++c) v[c] = pivot + (q[c] - pivot) * gamma + gain;
        } else {
            // locus_follow_dctl.py:267-269
            double g = q[1];
            double gout = pivot + gamma * (g - pivot) + gain;
            double s_out[3];
            double s_in[3];
            curve->s_ext(gout, s_out);
            curve->s_ext(g, s_in);
            for (int c = 0; c < 3; ++c) v[c] = s_out[c] + gamma * (q[c] - s_in[c]);
        }
        for (int c = 0; c < 3; ++c) {
            double o = v[c] + trim[c];
            if (!fast) {
                if (o < 0.0) o = 0.0;
                if (o > 1.0) o = 1.0;
            }
            out[3 * p + c] = fast ? q[c] : o;
        }
    }
}

}  // namespace scancore
