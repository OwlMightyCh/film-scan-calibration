#pragma once

#include <cstddef>
#include <optional>
#include <string>

#include "scancore/residuals.hpp"

namespace scancore {

// True when a C compiler is named cc on PATH (shutil.which("cc")).
bool cc_on_path();

// C-41 compiled check (route_c41.compiled_check): evaluates the shipped
// Density Crosstalk.dctl and Print Adjustment.dctl equations in float32 as the
// compiled harness does and returns max |dk| against the double chain_k on K
// rows; nullopt when cc is not on PATH.
std::optional<double> c41_compiled_check_f32(const RouteSetup& setup, const double* K,
                                             std::size_t n, const double* values,
                                             RouteBasis basis, const std::string& project_root);

// Colour matrix compiled chain in float32 (colour_matrix.py:179): node A
// Density Crosstalk with the greys slopes (cRR, cGG, cBB; Hold Neutral Off,
// Layer Basis Off), Print Adjustment with the Locus Stock curve, gamma and
// chart frame gain, then node B Density Crosstalk with the matrix (diagonal 1
// and the six sliders, Hold Neutral On, Layer Basis Off). sliders is in OFFD
// order (cRG, cRB, cGR, cGB, cBR, cBG); trims is Gain R/G/B; stock_index is
// the Print Adjustment Locus Stock menu index (0 = Off). out receives n rows
// of the 9-significant-digit decimals of the float32 result.
void colour_matrix_chain_f32(const RouteSetup& setup, const double* K, std::size_t n,
                       const double a_diag[3], const double sliders[6], double gain,
                       const double trims[3], int stock_index,
                       const std::string& project_root, double* out);

}  // namespace scancore
