#pragma once

#include <cstddef>
#include <functional>
#include <string>
#include <vector>

#include "scancore/fit_stages.hpp"
#include "scancore/residuals.hpp"
#include "scancore/spectra.hpp"

namespace scancore {

// Minilab calibration option of the C-41 ColorChecker calibration
// (engine/colorchecker/minilab_calibration.py): the greys method on the
// registry paper, then a colour matrix for the stock's plain minilab cube
// fitted to the roll's own chart, with leave-one-out folds and the other
// viewing targets named by the setup pack.

// Inputs of one run (minilab_calibration.py Roll and calibrate).
struct MinilabRequest {
    double gamma = 0.80;
    double strength = 1.0;
    std::string matrix = "own";      // "own" or "off"
    std::string scanner = "own";     // "own" or "sp3000" (the table's cube)
    std::vector<double> measured_D;  // 24 x 3 Status M densities, NaN for missing
    std::vector<char> usable;        // 24
    std::string chart;               // chart_file path; result chart is its last 3 parts
    std::string light;               // report light spec, echoed in inputs.light
    bool has_full = false;
    std::vector<double> full;        // 6 sliders in OFFD order: no fit, strength only
};

// Values of one run beside the reply JSON, for the parity tests.
struct MinilabOutcome {
    std::string json;                   // ML result() without generated
    double frame_gain_unrounded = 0.0;  // chart frame Gain (c["gain"])
    std::vector<double> va;             // 12 greys-fit values in RouteSetup::params() order
    std::vector<double> a;              // 24 x 3 node A output on Kfill
    std::vector<double> sliders;        // 6 scaled rounded sliders (c["sliders"])
    std::vector<double> node_b_matrix;  // 9, ML matrix(sliders) row-major
    std::vector<double> chart_lab;      // 24 x 3 lab(sliders, gain)
    std::vector<double> own_raw;        // 6 unrounded fitted sliders before rounding
    std::vector<std::vector<double>> cases_raw;  // each other target fit's unrounded sliders
    std::vector<std::vector<double>> folds_raw;  // one per usable colour patch
    bool clear_gain = false;
    double diff = 0.0;
    double diff_se = 0.0;
};

// Runs the Minilab calibration on a setup pack (with its minilab object) and
// a model pack. request.measured_D (24 x 3) and request.usable (24) are used
// by the greys fit and the matrix fit; with has_full only the greys fit and
// the strength-dependent values run.
MinilabOutcome run_minilab(const RouteSetup& setup, const ModelPack& model_pack,
                           const std::string& project_root,
                           const MinilabRequest& request,
                           const std::function<void()>& check_cancel = {});

// Parses the C API request JSON (scancore_calibrate.h), loads the packs and
// runs run_minilab.
std::string run_minilab_request(const std::string& request_json,
                                const std::function<void()>& check_cancel = {});

// route_c41.py:480 node2a_k with the greys slopes (Layer Basis Off): PIVOT +
// (K - PIVOT) @ (Sn @ C @ N).T for K rows x 3. va is in RouteSetup::params()
// order (all nine Density Crosstalk sliders present).
std::vector<double> minilab_node2a_k(const RouteSetup& setup, const double* K, std::size_t n,
                                     const std::vector<double>& va);

// minilab_calibration.py:103 k_out: the node 3 transform with the chart
// frame gain and the greys trims, then the matrix of the six sliders about
// the pivot, unclipped (the cube clips its input). a is n rows x 3 (node A
// output); sliders is in OFFD order (cRG, cRB, cGR, cGB, cBR, cBG).
std::vector<double> minilab_k_out(const RouteSetup& setup, const double* a, std::size_t n,
                                  const std::vector<double>& va, double gain,
                                  const double* sliders);

}  // namespace scancore
