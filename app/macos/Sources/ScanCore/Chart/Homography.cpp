#include "Internal.hpp"

#include <cstring>
#include <stdexcept>

namespace scancore {

ChartError::ChartError(Kind kind, const std::string& message)
    : std::runtime_error(message), kind_(kind) {}

namespace chart_detail {

double pairwise_sum(const double* a, std::size_t n) {
    if (n < 8) {
        double res = 0.0;
        for (std::size_t i = 0; i < n; ++i) res += a[i];
        return res;
    }
    if (n <= 128) {
        double r[8];
        for (int i = 0; i < 8; ++i) r[i] = a[i];
        std::size_t i = 8;
        for (; i < n - (n % 8); i += 8) {
            for (int k = 0; k < 8; ++k) r[k] += a[i + static_cast<std::size_t>(k)];
        }
        double res = ((r[0] + r[1]) + (r[2] + r[3])) + ((r[4] + r[5]) + (r[6] + r[7]));
        for (; i < n; ++i) res += a[i];
        return res;
    }
    std::size_t n2 = n / 2;
    n2 -= n2 % 8;
    return pairwise_sum(a, n2) + pairwise_sum(a + n2, n - n2);
}

double numpy_mean(const double* a, std::size_t n) {
    return pairwise_sum(a, n) / static_cast<double>(n);
}

std::int64_t py_round_int(double x) {
    if (std::isnan(x)) {
        throw ChartError(ChartError::Kind::ValueError,
                         "cannot convert float NaN to integer");
    }
    if (std::isinf(x)) {
        throw ChartError(ChartError::Kind::OverflowError,
                         "cannot convert float infinity to integer");
    }
    // Python round(float): nearest integer, exact .5 ties to even.
    const double fl = std::floor(x);
    const double diff = x - fl;
    double r;
    if (diff > 0.5) {
        r = fl + 1.0;
    } else if (diff < 0.5) {
        r = fl;
    } else {
        r = (std::fmod(fl, 2.0) == 0.0) ? fl : fl + 1.0;
    }
    constexpr double kMax = 9223372036854775807.0;   // 2^63 - 1 (not representable; rounds to 2^63)
    constexpr double kMin = -9223372036854775808.0;  // -2^63
    if (r >= kMax || r >= 9223372036854775808.0) return std::numeric_limits<std::int64_t>::max();
    if (r <= kMin) return std::numeric_limits<std::int64_t>::min();
    return static_cast<std::int64_t>(r);
}

std::int64_t floor_div_step(std::int64_t v) {
    std::int64_t q = v / kDensStep;
    if (v % kDensStep != 0 && v < 0) --q;
    return q;
}

Mat3 invert3(const Mat3& H) {
    // numpy.linalg.inv through LAPACK dgesv (Accelerate ILP64), matching numpy's
    // inverse bits on ill-conditioned matrices.
    double a[9];  // column-major, Fortran
    for (int i = 0; i < 3; ++i) {
        for (int j = 0; j < 3; ++j) a[j * 3 + i] = H[i][j];
    }
    double b[9] = {1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0};
    __LAPACK_int n = 3, nrhs = 3, lda = 3, ldb = 3, info = 0;
    __LAPACK_int ipiv[3];
    dgesv_(&n, &nrhs, a, &lda, ipiv, b, &ldb, &info);
    if (info != 0) {
        throw ChartError(ChartError::Kind::LinAlgError, "Singular matrix");
    }
    Mat3 inv{};
    for (int i = 0; i < 3; ++i) {
        for (int j = 0; j < 3; ++j) inv[i][j] = b[j * 3 + i];
    }
    return inv;
}

std::array<double, 9> last_right_singular(const std::vector<double>& A, int m) {
    const int n = 9;
    if (m <= 0) {
        throw ChartError(ChartError::Kind::LinAlgError, "SVD did not converge");
    }
    // Fortran column-major copy of A (m x 9): AT[j*m + i] = A[i*9 + j].
    std::vector<double> af(static_cast<std::size_t>(m) * n);
    for (int i = 0; i < m; ++i) {
        for (int j = 0; j < n; ++j) {
            af[static_cast<std::size_t>(j) * m + i] = A[static_cast<std::size_t>(i) * n + j];
        }
    }
    char jobz = 'A';
    __LAPACK_int mm = m, nn = n, lda = std::max(1, m), info = 0;
    const int minmn = std::min(m, n);
    std::vector<double> S(static_cast<std::size_t>(minmn));
    std::vector<double> U(static_cast<std::size_t>(m) * static_cast<std::size_t>(std::max(1, m)));
    std::vector<double> VT(static_cast<std::size_t>(n) * static_cast<std::size_t>(n));
    __LAPACK_int lwork = -1;
    double workq = 0.0;
    dgesdd_(&jobz, &mm, &nn, af.data(), &lda, S.data(), U.data(), &mm, VT.data(), &nn,
            &workq, &lwork, nullptr, &info);
    if (info != 0) {
        throw ChartError(ChartError::Kind::LinAlgError, "SVD did not converge");
    }
    lwork = static_cast<__LAPACK_int>(workq);
    std::vector<double> work(static_cast<std::size_t>(lwork));
    std::vector<__LAPACK_int> iwork(static_cast<std::size_t>(std::max(1, 8 * minmn)));
    dgesdd_(&jobz, &mm, &nn, af.data(), &lda, S.data(), U.data(), &mm, VT.data(), &nn,
            work.data(), &lwork, iwork.data(), &info);
    if (info != 0) {
        throw ChartError(ChartError::Kind::LinAlgError, "SVD did not converge");
    }
    // Vt is n x n column-major; last row (index 8) is Vt[8][k] = VT[k*9 + 8].
    std::array<double, 9> out{};
    for (int k = 0; k < n; ++k) out[static_cast<std::size_t>(k)] = VT[static_cast<std::size_t>(k) * n + 8];
    return out;
}

bool window_inside_inv(const Mat3& Hinv, int c, int r, const Rect& rect) {
    const std::vector<Vec2> pts = {
        {static_cast<double>(rect.x0), static_cast<double>(rect.y0)},
        {static_cast<double>(rect.x1), static_cast<double>(rect.y0)},
        {static_cast<double>(rect.x0), static_cast<double>(rect.y1)},
        {static_cast<double>(rect.x1), static_cast<double>(rect.y1)},
    };
    const std::vector<Vec2> g = apply_h(Hinv, pts);
    for (const Vec2& p : g) {
        if (!(std::fabs(p[0] - static_cast<double>(c)) <= kWindowHalfMax)) return false;
    }
    for (const Vec2& p : g) {
        if (!(std::fabs(p[1] - static_cast<double>(r)) <= kWindowHalfMax)) return false;
    }
    return true;
}

}  // namespace chart_detail

namespace {
using chart_detail::pairwise_sum;

// chart_model.py:357 _normalise.
Mat3 normalise(const std::vector<Vec2>& pts) {
    const std::size_t n = pts.size();
    std::vector<double> xs(n), ys(n), rs(n);
    for (std::size_t i = 0; i < n; ++i) {
        xs[i] = pts[i][0];
        ys[i] = pts[i][1];
    }
    const double cx = chart_detail::numpy_mean(xs.data(), n);
    const double cy = chart_detail::numpy_mean(ys.data(), n);
    for (std::size_t i = 0; i < n; ++i) {
        const double dx = pts[i][0] - cx;
        const double dy = pts[i][1] - cy;
        rs[i] = std::sqrt(dx * dx + dy * dy);
    }
    const double mean_r = chart_detail::numpy_mean(rs.data(), n);
    const double s = std::sqrt(2.0) / mean_r;
    Mat3 T{};
    T[0] = {s, 0.0, -s * cx};
    T[1] = {0.0, s, -s * cy};
    T[2] = {0.0, 0.0, 1.0};
    return T;
}
}  // namespace

std::vector<Vec2> apply_h(const Mat3& H, const std::vector<Vec2>& pts) {
    const std::size_t n = pts.size();
    std::vector<Vec2> out(n);
    if (n == 0) return out;
    // numpy: np.c_[pts, ones] @ np.asarray(H, float).T through cblas_dgemm.
    std::vector<double> P(n * 3);
    for (std::size_t i = 0; i < n; ++i) {
        P[i * 3] = pts[i][0];
        P[i * 3 + 1] = pts[i][1];
        P[i * 3 + 2] = 1.0;
    }
    double Hr[9];
    for (int i = 0; i < 3; ++i) {
        for (int j = 0; j < 3; ++j) Hr[i * 3 + j] = H[i][j];
    }
    std::vector<double> ph(n * 3);
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasTrans, static_cast<int>(n), 3, 3, 1.0,
                P.data(), 3, Hr, 3, 0.0, ph.data(), 3);
    for (std::size_t i = 0; i < n; ++i) {
        out[i][0] = ph[i * 3] / ph[i * 3 + 2];
        out[i][1] = ph[i * 3 + 1] / ph[i * 3 + 2];
    }
    return out;
}

Mat3 dlt_homography(const std::vector<Vec2>& src, const std::vector<Vec2>& dst) {
    const Mat3 Ts = normalise(src);
    const Mat3 Td = normalise(dst);
    const std::vector<Vec2> s = apply_h(Ts, src);
    const std::vector<Vec2> d = apply_h(Td, dst);
    const std::size_t np = std::min(s.size(), d.size());
    const int m = static_cast<int>(2 * np);
    std::vector<double> A(static_cast<std::size_t>(m) * 9);
    for (std::size_t i = 0; i < np; ++i) {
        const double x = s[i][0], y = s[i][1], u = d[i][0], v = d[i][1];
        double* r0 = A.data() + (2 * i) * 9;
        double* r1 = r0 + 9;
        r0[0] = -x; r0[1] = -y; r0[2] = -1.0;
        r0[3] = 0.0; r0[4] = 0.0; r0[5] = 0.0;
        r0[6] = u * x; r0[7] = u * y; r0[8] = u;
        r1[0] = 0.0; r1[1] = 0.0; r1[2] = 0.0;
        r1[3] = -x; r1[4] = -y; r1[5] = -1.0;
        r1[6] = v * x; r1[7] = v * y; r1[8] = v;
    }
    const std::array<double, 9> vlast = chart_detail::last_right_singular(A, m);
    double Hraw[9];
    for (int i = 0; i < 9; ++i) Hraw[i] = vlast[static_cast<std::size_t>(i)];
    const Mat3 invTd = chart_detail::invert3(Td);
    double invr[9], Tsr[9];
    for (int i = 0; i < 3; ++i) {
        for (int j = 0; j < 3; ++j) {
            invr[i * 3 + j] = invTd[i][j];
            Tsr[i * 3 + j] = Ts[i][j];
        }
    }
    double tmp[9], res[9];
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, 3, 3, 3, 1.0, invr, 3,
                Hraw, 3, 0.0, tmp, 3);
    cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, 3, 3, 3, 1.0, tmp, 3,
                Tsr, 3, 0.0, res, 3);
    Mat3 H{};
    const double w = res[8];
    for (int i = 0; i < 3; ++i) {
        for (int j = 0; j < 3; ++j) H[i][j] = res[i * 3 + j] / w;
    }
    return H;
}

Mat3 grid_homography(const std::vector<Vec2>& corners) {
    if (corners.size() != 4) {
        throw ChartError(ChartError::Kind::Fail, "ABORT: --corners needs four X,Y pairs");
    }
    // colorchecker_calibration.py:485 GRID_PTS: patches 1, 6, 19, 24.
    const std::vector<Vec2> grid_pts = {{0.0, 0.0}, {5.0, 0.0}, {0.0, 3.0}, {5.0, 3.0}};
    return dlt_homography(grid_pts, corners);
}

std::vector<Vec2> patch_centres(const Mat3& H) {
    std::vector<Vec2> pts;
    pts.reserve(24);
    for (int p = 0; p < 24; ++p) {
        pts.push_back({static_cast<double>(p % 6), static_cast<double>(p / 6)});
    }
    return apply_h(H, pts);
}

double patch_pitch(const Mat3& H, int c, int r) {
    const Vec2 ctr = apply_h(H, {{static_cast<double>(c), static_cast<double>(r)}})[0];
    std::vector<Vec2> nb;
    const int dc[4] = {1, -1, 0, 0};
    const int dr[4] = {0, 0, 1, -1};
    for (int k = 0; k < 4; ++k) {
        if (c + dc[k] >= 0 && c + dc[k] < 6 && r + dr[k] >= 0 && r + dr[k] < 4) {
            nb.push_back({static_cast<double>(c + dc[k]), static_cast<double>(r + dr[k])});
        }
    }
    const std::vector<Vec2> mapped = apply_h(H, nb);
    std::vector<double> dist(mapped.size());
    for (std::size_t i = 0; i < mapped.size(); ++i) {
        const double dx = mapped[i][0] - ctr[0];
        const double dy = mapped[i][1] - ctr[1];
        dist[i] = std::sqrt(dx * dx + dy * dy);
    }
    return pairwise_sum(dist.data(), dist.size()) / static_cast<double>(dist.size());
}

Rect window_rect(const Mat3& H, int c, int r, double window) {
    const Vec2 ctr = apply_h(H, {{static_cast<double>(c), static_cast<double>(r)}})[0];
    const double half = 0.5 * window * patch_pitch(H, c, r);
    Rect out;
    out.x0 = chart_detail::py_round_int(ctr[0] - half);
    out.y0 = chart_detail::py_round_int(ctr[1] - half);
    out.x1 = chart_detail::py_round_int(ctr[0] + half);
    out.y1 = chart_detail::py_round_int(ctr[1] + half);
    return out;
}

bool window_inside(const Mat3& H, int c, int r, const Rect& rect) {
    return chart_detail::window_inside_inv(chart_detail::invert3(H), c, r, rect);
}

}  // namespace scancore
