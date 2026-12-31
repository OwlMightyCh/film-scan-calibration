#pragma once

#include <cstddef>
#include <map>
#include <string>
#include <vector>

namespace scancore {

// Print Adjustment / Density Crosstalk pivot.
constexpr double kPrintPivot = 0.22;

// One DEFINE_UI_PARAMS control parsed from a DCTL file
// (colorchecker_calibration.py:137 parse_controls).
struct Control {
    enum class Type { SliderFloat, CheckBox, Combo };
    Type type = Type::CheckBox;
    std::string label;
    double default_value = 0.0;
    double min_value = 0.0;
    double max_value = 0.0;
    double step = 0.0;
    std::vector<std::string> ids;     // Combo only
    std::vector<std::string> labels;  // Combo only
};

struct Controls {
    std::vector<std::string> names;  // file order
    std::vector<Control> items;
    bool contains(const std::string& name) const;
    const Control& at(const std::string& name) const;  // throws when absent
};

// Layer basis of Density Crosstalk.dctl (route_c41.py:99 parse_bases): Sn and
// its inverse N.
struct Basis {
    double sn[3][3];
    double n[3][3];
};

// Locus curve of Print Adjustment.dctl (chart_model.py:302 parse_dctl,
// locus_follow_dctl.py:222 Curve).
struct Curve {
    std::vector<double> g;
    std::vector<double> r;
    std::vector<double> b;
    // s_ext(x) (locus_follow_dctl.py:226): clamp to support, linear
    // interpolation, departure from the diagonal held constant outside it.
    void s_ext(double x, double out[3]) const;
};

// Control overrides carried by a recipe.
using ControlValues = std::map<std::string, double>;

// Per-row arithmetic of the calibration compiled check, double
// precision. n is the number of RGB triples.

// Density crosstalk: 3x3 matrix about the 0.22 pivot,
// in the selected layer basis, with the optional hold-diagonal correction.
void density_crosstalk(const double* k, size_t n, const ControlValues& values,
                       const Controls& controls, const std::map<std::string, Basis>& bases,
                       const std::string& stem, double* out);

// Print adjustment: literal pow or darkroom transform
// (Locus Stock curve or plain), Gain R/G/B trims, clamp [0, 1].
void print_adjustment(const double* k, size_t n, const ControlValues& values,
                      const Controls& controls, const std::map<std::string, Curve>& curves,
                      const std::string& stem, double* out);

}  // namespace scancore
