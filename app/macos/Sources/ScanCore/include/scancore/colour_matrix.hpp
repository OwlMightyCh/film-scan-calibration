#pragma once

#include <cstddef>
#include <functional>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

#include "scancore/fit_stages.hpp"
#include "scancore/residuals.hpp"
#include "scancore/spectra.hpp"

namespace scancore {

// Colour matrix option of the C-41 ColorChecker calibration
// (engine/colorchecker/colour_matrix.py): the greys stage on the registry
// paper, then a colour matrix for a print table fitted to the roll's own
// chart, with leave-one-out folds and the other viewing targets named by the
// setup pack.

// Raised where colour_matrix.py raises MatrixUnavailable: the chart or its
// print table cannot give a colour matrix.
class ColourMatrixUnavailable : public std::runtime_error {
public:
    explicit ColourMatrixUnavailable(const std::string& message)
        : std::runtime_error(message) {}
};

// Inputs of one run (colour_matrix.py Roll and calibrate).
struct ColourMatrixRequest {
    double gamma = 1.0;
    double gain = 0.0;
    // Node 2 Gamma of the target (colour_matrix.py Roll's target_gamma ratio);
    // NaN keeps gamma.
    double target_gamma = 0.0;
    bool has_target_gamma = false;
    double strength = 1.0;
    std::string matrix = "own";      // "own" or "off"
    std::string table = "own";       // key of the setup pack's matrix tables
    std::vector<double> measured_D;  // 24 x 3 Status M densities, NaN for missing
    std::vector<char> usable;        // 24
    std::string chart;               // chart_file path; result chart is its last 3 parts
    std::string light;               // report light spec, echoed in inputs.light
    bool has_full = false;
    std::vector<double> full;        // 6 sliders in OFFD order: no fit, strength only
};

// Values of one run beside the reply JSON, for the parity tests.
struct ColourMatrixOutcome {
    std::string json;                   // CM result() without generated
    double frame_gain_unrounded = 0.0;  // chart frame Gain (c["gain"])
    std::vector<double> va;             // 12 greys-fit values in RouteSetup::params() order
    std::vector<double> a;              // 24 x 3 node A output on Kfill
    std::vector<double> sliders;        // 6 scaled rounded sliders (c["sliders"])
    std::vector<double> node_b_matrix;  // 9, CM matrix(sliders) row-major
    std::vector<double> chart_lab;      // 24 x 3 lab(sliders, gain)
    std::vector<double> own_raw;        // 6 unrounded fitted sliders before rounding
    std::vector<std::vector<double>> cases_raw;  // each other target fit's unrounded sliders
    std::vector<std::vector<double>> folds_raw;  // one per usable colour patch
    bool clear_gain = false;
    double diff = 0.0;
    double diff_se = 0.0;
    bool compiled_passed = true;        // result()'s compiled_check passed
};

// Runs the colour matrix calibration on a setup pack (with its matrix object)
// and a model pack. request.measured_D (24 x 3) and request.usable (24) are
// used by the greys fit and the matrix fit; with has_full only the greys fit
// and the strength-dependent values run.
ColourMatrixOutcome run_colour_matrix(const RouteSetup& setup, const ModelPack& model_pack,
                                      const std::string& project_root,
                                      const ColourMatrixRequest& request,
                                      const std::function<void()>& check_cancel = {});

// Orders (key, token) of the stock paper's print tables
// (colour_matrix.tables_for).
std::vector<std::pair<std::string, std::string>> colour_matrix_tables(
    const RouteSetup& setup);

// Result file name of a table key (colour_matrix.py OUTPUT: own ->
// matrix.json, sp3000 -> matrix_sp3000.json, premier -> matrix_premier.json);
// empty for a key OUTPUT does not name.
std::string colour_matrix_file_name(const std::string& key);

// "" when the chart gives a matrix for the requested table, else
// colour_matrix.py's MatrixUnavailable text. Runs the fit without writing
// anything; compiled_passed (may be null) receives the compiled check result.
std::string colour_matrix_unavailable_reason(const RouteSetup& setup,
                                             const ModelPack& model_pack,
                                             const ColourMatrixRequest& request,
                                             bool* compiled_passed,
                                             const std::function<void()>& check_cancel = {},
                                             std::string* result_json = nullptr);

// Parses the C API request JSON (scancore_calibrate.h), loads the packs and
// runs run_colour_matrix. A chart that cannot give a matrix returns the JSON
// object {"unavailable": "<colour_matrix.py's reason>"}.
std::string run_colour_matrix_request(const std::string& request_json,
                                      const std::function<void()>& check_cancel = {});

// route_c41.py node2a_k with the greys slopes (Layer Basis Off): PIVOT +
// (K - PIVOT) @ (Sn @ C @ N).T for K rows x 3. va is in RouteSetup::params()
// order (all nine Density Crosstalk sliders present).
std::vector<double> colour_matrix_node2a_k(const RouteSetup& setup, const double* K,
                                           std::size_t n, const std::vector<double>& va);

// colour_matrix.py k_out: the node 3 transform with the chart frame gain
// and the greys trims, then the matrix of the six sliders about the pivot,
// unclipped (the cube clips its input). a is n rows x 3 (node A output);
// sliders is in OFFD order (cRG, cRB, cGR, cGB, cBR, cBG).
std::vector<double> colour_matrix_k_out(const RouteSetup& setup, const double* a,
                                        std::size_t n, const std::vector<double>& va,
                                        double gain, const double* sliders);

}  // namespace scancore
