#pragma once

#ifndef ACCELERATE_NEW_LAPACK
#define ACCELERATE_NEW_LAPACK
#endif
#ifndef ACCELERATE_LAPACK_ILP64
#define ACCELERATE_LAPACK_ILP64
#endif

#include <Accelerate/Accelerate.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <limits>
#include <vector>

#include "scancore/chart.hpp"

namespace scancore::chart_detail {

// Python round(float) without ndigits: ties to even, saturated to int64.
std::int64_t py_round_int(double x);
// Python float // 4 for an integer coordinate.
std::int64_t floor_div_step(std::int64_t v);

// numpy pairwise sum (loops.c pairwise_sum_DOUBLE): blocks of 8 up to 128.
double pairwise_sum(const double* a, std::size_t n);
double numpy_mean(const double* a, std::size_t n);

// numpy.linalg.inv on 3x3 through LAPACK dgetrf/dgetri; throws LinAlgError
// "Singular matrix" when singular.
Mat3 invert3(const Mat3& H);

// numpy.linalg.svd(A)[2][-1] for an m x 9 matrix through LAPACK dgesdd
// (same Accelerate ILP64 call as numpy); throws LinAlgError on failure.
std::array<double, 9> last_right_singular(const std::vector<double>& A, int m);

// window_inside with H already inverted.
bool window_inside_inv(const Mat3& Hinv, int c, int r, const Rect& rect);

// colorchecker_calibration.py:530 _med_density over [x0,x1) x [y0,y1).
struct MedDensity {
    Vec3 med{};
    int bad = 0;
};
MedDensity med_density_rect(const ChartImage& img, int x0, int y0, int x1, int y1);

// np.median of a non-empty array with no NaNs.
double median_inplace(std::vector<double>& vals);

}  // namespace scancore::chart_detail
