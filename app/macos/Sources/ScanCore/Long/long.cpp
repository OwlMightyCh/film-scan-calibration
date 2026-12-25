#include "scancore/long.hpp"

#include <algorithm>
#include <charconv>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#include <Accelerate/Accelerate.h>
#pragma clang diagnostic pop
#include <map>
#include <set>
#include <string>
#include <utility>
#include <vector>

namespace scancore {
namespace {

using cplx = std::complex<double>;

// ---------------------------------------------------------------------------
// Small text and rounding helpers matching Python semantics.
// ---------------------------------------------------------------------------

std::string leaf_name(const std::string& path) {
    const std::size_t slash = path.find_last_of('/');
    return slash == std::string::npos ? path : path.substr(slash + 1);
}

// Python repr of a float for messages (shortest round-trip, .0 for integrals).
std::string py_float_str(double value) {
    char buf[64];
    const auto r = std::to_chars(buf, buf + sizeof buf, value);
    std::string out(buf, r.ptr);
    if (out.find_first_of(".eEn") == std::string::npos) {
        out += ".0";
    }
    return out;
}

// Python round(x, digits): round the exact binary value to decimal digits with
// ties to even.
double round_decimals(double value, int digits) {
    if (!std::isfinite(value)) {
        return value;
    }
    char buf[512];
    const int n = std::snprintf(buf, sizeof buf, "%.*f", digits, value);
    if (n < 0 || static_cast<std::size_t>(n) >= sizeof buf) {
        return value;
    }
    return std::strtod(buf, nullptr);
}

std::string format_fixed(double value, int digits) {
    char buf[64];
    std::snprintf(buf, sizeof buf, "%.*f", digits, value);
    return std::string(buf);
}

std::string format_g3(double value) {
    char buf[64];
    std::snprintf(buf, sizeof buf, "%.3g", value);
    return std::string(buf);
}

// ---------------------------------------------------------------------------
// NumPy float32 reductions: pairwise summation order of add.reduce, and the
// float32 log of np.log.
// ---------------------------------------------------------------------------

float pairwise_sum_f32(const float* a, std::size_t n) {
    if (n < 8) {
        float res = 0.0f;
        for (std::size_t i = 0; i < n; ++i) {
            res += a[i];
        }
        return res;
    }
    if (n <= 128) {
        float r[8] = {0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f};
        std::size_t i = 0;
        for (; i < n - (n % 8); i += 8) {
            for (int j = 0; j < 8; ++j) {
                r[j] += a[i + static_cast<std::size_t>(j)];
            }
        }
        float res = ((r[0] + r[1]) + (r[2] + r[3])) +
                    ((r[4] + r[5]) + (r[6] + r[7]));
        for (; i < n; ++i) {
            res += a[i];
        }
        return res;
    }
    std::size_t n2 = n / 2;
    n2 -= n2 % 8;
    return pairwise_sum_f32(a, n2) + pairwise_sum_f32(a + n2, n - n2);
}

float mean_f32(const float* a, std::size_t n) {
    return pairwise_sum_f32(a, n) / static_cast<float>(n);
}

// NumPy reduces a non-contiguous array through an 8192-element buffer: each
// contiguous chunk is pairwise-summed, then the chunk sums accumulate in
// float32 order. A strided tile view in _window takes this path.
float mean_f32_buffered(const float* a, std::size_t n) {
    constexpr std::size_t kChunk = 8192;
    if (n <= kChunk) {
        return mean_f32(a, n);
    }
    float acc = 0.0f;
    bool first = true;
    for (std::size_t off = 0; off < n; off += kChunk) {
        const std::size_t len = std::min(kChunk, n - off);
        const float cs = pairwise_sum_f32(a + off, len);
        if (first) {
            acc = cs;
            first = false;
        } else {
            acc += cs;
        }
    }
    return acc / static_cast<float>(n);
}

std::vector<double> windowed_with_mean(const float* a, int height,
                                       int width, float mean) {
    const std::size_t h = static_cast<std::size_t>(height);
    const std::size_t w = static_cast<std::size_t>(width);
    const std::size_t n = h * w;
    std::vector<double> wh(h), ww(w);
    if (h <= 1) {
        wh[0] = 1.0;
    } else {
        for (std::size_t i = 0; i < h; ++i) {
            const double angle = (2.0 * 3.14159265358979323846 *
                                   static_cast<double>(i)) /
                                  static_cast<double>(h - 1);
            wh[i] = 0.5 - 0.5 * std::cos(angle);
        }
    }
    if (w <= 1) {
        ww[0] = 1.0;
    } else {
        for (std::size_t i = 0; i < w; ++i) {
            const double angle = (2.0 * 3.14159265358979323846 *
                                   static_cast<double>(i)) /
                                  static_cast<double>(w - 1);
            ww[i] = 0.5 - 0.5 * std::cos(angle);
        }
    }
    std::vector<double> out(n);
    for (std::size_t y = 0; y < h; ++y) {
        for (std::size_t x = 0; x < w; ++x) {
            const std::size_t i = y * w + x;
            const double v = static_cast<double>(a[i] - mean);
            out[i] = v * (wh[y] * ww[x]);
        }
    }
    return out;
}

// ---------------------------------------------------------------------------
// Double-precision complex FFT: iterative radix-2 for powers of two and
// Bluestein for any other length. Forward is unnormalised, inverse scales by
// 1/n, matching np.fft.
// ---------------------------------------------------------------------------

const std::vector<cplx>& radix_roots(std::size_t len) {
    thread_local std::map<std::size_t, std::vector<cplx>> cache;
    auto it = cache.find(len);
    if (it == cache.end()) {
        std::vector<cplx> roots(len / 2);
        for (std::size_t j = 0; j < len / 2; ++j) {
            const double angle =
                -2.0 * 3.14159265358979323846 * static_cast<double>(j) /
                static_cast<double>(len);
            roots[j] = cplx(std::cos(angle), std::sin(angle));
        }
        it = cache.emplace(len, std::move(roots)).first;
    }
    return it->second;
}

void fft_radix2(cplx* x, std::size_t n) {
    for (std::size_t i = 1, j = 0; i < n; ++i) {
        std::size_t bit = n >> 1;
        for (; j & bit; bit >>= 1) {
            j ^= bit;
        }
        j ^= bit;
        if (i < j) {
            std::swap(x[i], x[j]);
        }
    }
    for (std::size_t len = 2; len <= n; len <<= 1) {
        const std::vector<cplx>& roots = radix_roots(len);
        for (std::size_t i = 0; i < n; i += len) {
            for (std::size_t j = 0; j < len / 2; ++j) {
                const cplx u = x[i + j];
                const cplx v = x[i + j + len / 2] * roots[j];
                x[i + j] = u + v;
                x[i + j + len / 2] = u - v;
            }
        }
    }
}

struct BluesPlan {
    std::size_t n = 0;
    std::size_t m = 0;
    std::vector<cplx> w;     // exp(-i pi j^2 / n), j < n
    std::vector<cplx> bfft;  // FFT of the chirp kernel
};

const BluesPlan& blues_plan(std::size_t n) {
    thread_local std::map<std::size_t, BluesPlan> cache;
    auto it = cache.find(n);
    if (it == cache.end()) {
        BluesPlan plan;
        plan.n = n;
        std::size_t m = 1;
        while (m < 2 * n - 1) {
            m <<= 1;
        }
        plan.m = m;
        plan.w.resize(n);
        const unsigned long long two_n = 2ULL * n;
        for (std::size_t j = 0; j < n; ++j) {
            const unsigned long long jj =
                (static_cast<unsigned long long>(j) * j) % two_n;
            const double angle = -3.14159265358979323846 *
                                 static_cast<double>(jj) /
                                 static_cast<double>(n);
            plan.w[j] = cplx(std::cos(angle), std::sin(angle));
        }
        std::vector<cplx> b(m, cplx(0.0, 0.0));
        b[0] = cplx(1.0, 0.0);
        for (std::size_t j = 1; j < n; ++j) {
            const cplx v = std::conj(plan.w[j]);
            b[j] = v;
            b[m - j] = v;
        }
        fft_radix2(b.data(), m);
        plan.bfft = std::move(b);
        it = cache.emplace(n, std::move(plan)).first;
    }
    return it->second;
}

void bluestein_forward(std::vector<cplx>& x) {
    const std::size_t n = x.size();
    const BluesPlan& plan = blues_plan(n);
    const std::size_t m = plan.m;
    thread_local std::vector<cplx> a;
    a.assign(m, cplx(0.0, 0.0));
    for (std::size_t j = 0; j < n; ++j) {
        a[j] = x[j] * plan.w[j];
    }
    fft_radix2(a.data(), m);
    for (std::size_t k = 0; k < m; ++k) {
        a[k] *= plan.bfft[k];
    }
    for (std::size_t k = 0; k < m; ++k) {
        a[k] = std::conj(a[k]);
    }
    fft_radix2(a.data(), m);
    const double inv_m = 1.0 / static_cast<double>(m);
    for (std::size_t k = 0; k < n; ++k) {
        x[k] = (std::conj(a[k]) * inv_m) * plan.w[k];
    }
}

void fft_1d(cplx* p, std::size_t n, bool inverse) {
    if (n <= 1) {
        return;
    }
    if (inverse) {
        for (std::size_t i = 0; i < n; ++i) {
            p[i] = std::conj(p[i]);
        }
    }
    if ((n & (n - 1)) == 0) {
        fft_radix2(p, n);
    } else {
        thread_local std::vector<cplx> tmp;
        tmp.assign(p, p + n);
        bluestein_forward(tmp);
        std::copy(tmp.begin(), tmp.end(), p);
    }
    if (inverse) {
        const double inv_n = 1.0 / static_cast<double>(n);
        for (std::size_t i = 0; i < n; ++i) {
            p[i] = std::conj(p[i]) * inv_n;
        }
    }
}

void fft2(std::vector<cplx>& data, int height, int width, bool inverse) {
    const std::size_t h = static_cast<std::size_t>(height);
    const std::size_t w = static_cast<std::size_t>(width);
    for (std::size_t r = 0; r < h; ++r) {
        fft_1d(data.data() + r * w, w, inverse);
    }
    std::vector<cplx> col(h);
    for (std::size_t c = 0; c < w; ++c) {
        for (std::size_t r = 0; r < h; ++r) {
            col[r] = data[r * w + c];
        }
        fft_1d(col.data(), h, inverse);
        for (std::size_t r = 0; r < h; ++r) {
            data[r * w + c] = col[r];
        }
    }
}

// np.fft.fftfreq(n) value at index i: integer frequency * (1 / n).
double fftfreq_at(std::size_t i, std::size_t n) {
    const double k = i <= (n - 1) / 2 ? static_cast<double>(i)
                                       : static_cast<double>(i) -
                                             static_cast<double>(n);
    return k * (1.0 / static_cast<double>(n));
}

std::vector<double> numpy_arange(double start, double stop, double step) {
    const long count =
        static_cast<long>(std::ceil((stop - start) / step - 1e-12));
    std::vector<double> out(count > 0 ? static_cast<std::size_t>(count) : 0);
    for (std::size_t i = 0; i < out.size(); ++i) {
        out[i] = start + static_cast<double>(i) * step;
    }
    return out;
}

double median_double(std::vector<double> v) {
    std::sort(v.begin(), v.end());
    const std::size_t n = v.size();
    if (n == 0) {
        return 0.0;
    }
    if (n % 2 == 1) {
        return v[n / 2];
    }
    return (v[n / 2 - 1] + v[n / 2]) / 2.0;
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
// numpy.linalg.lstsq through LAPACK dgelsd (Accelerate), matching numpy's
// solves on small dense systems. A is row-major m x n, rhs length
// m; out receives the first n entries of the solution.
bool lapack_lstsq(const std::vector<double>& A, int m, int n,
                  const std::vector<double>& rhs, double rcond,
                  std::vector<double>& out) {
    std::vector<double> af(static_cast<std::size_t>(m) * n);
    std::vector<double> bf(static_cast<std::size_t>(m));
    const int minmn = std::min(m, n);
    int nlvl = 0;
    if (minmn > 0) {
        nlvl = static_cast<int>(std::floor(std::log2(
                   static_cast<double>(minmn) / 26.0))) + 1;
        if (nlvl < 0) {
            nlvl = 0;
        }
    }
    std::vector<int> iwork(static_cast<std::size_t>(
        std::max(1, 3 * minmn * nlvl + 11 * minmn)));
    std::vector<double> sv(static_cast<std::size_t>(std::max(minmn, 1)));
    int rank = 0;
    int info = 0;
    int nrhs = 1;
    int lwork = -1;
    double wkopt = 0.0;
    for (int i = 0; i < m; ++i) {
        for (int j = 0; j < n; ++j) {
            af[static_cast<std::size_t>(i) + static_cast<std::size_t>(j) * m] =
                A[static_cast<std::size_t>(i) * n + j];
        }
    }
    for (int i = 0; i < m; ++i) {
        bf[static_cast<std::size_t>(i)] = rhs[static_cast<std::size_t>(i)];
    }
    int lda = m;
    int ldb = m;
    dgelsd_(&m, &n, &nrhs, af.data(), &lda, bf.data(), &ldb, sv.data(),
            &rcond, &rank, &wkopt, &lwork, iwork.data(), &info);
    if (info < 0) {
        return false;
    }
    lwork = static_cast<int>(wkopt);
    if (lwork < 1) {
        lwork = 1;
    }
    std::vector<double> work(static_cast<std::size_t>(lwork));
    for (int i = 0; i < m; ++i) {
        for (int j = 0; j < n; ++j) {
            af[static_cast<std::size_t>(i) + static_cast<std::size_t>(j) * m] =
                A[static_cast<std::size_t>(i) * n + j];
        }
    }
    for (int i = 0; i < m; ++i) {
        bf[static_cast<std::size_t>(i)] = rhs[static_cast<std::size_t>(i)];
    }
    dgelsd_(&m, &n, &nrhs, af.data(), &lda, bf.data(), &ldb, sv.data(),
            &rcond, &rank, work.data(), &lwork, iwork.data(), &info);
    if (info != 0) {
        return false;
    }
    out.assign(bf.begin(), bf.begin() + n);
    return true;
}
#pragma clang diagnostic pop
}  // namespace

LongCheckError::LongCheckError(const std::string& message)
    : std::runtime_error(message) {}

// ---------------------------------------------------------------------------
// Input checks (raw_to_exr_personal.py:1320, :1335, :1346).
// ---------------------------------------------------------------------------

int check_long_count(const std::vector<std::string>& files) {
    const std::size_t frames = files.size() / 6;
    const std::size_t leftover = files.size() % 6;
    if (leftover != 0) {
        std::string last;
        const std::size_t start = files.size() > 3 ? files.size() - 3 : 0;
        for (std::size_t i = start; i < files.size(); ++i) {
            if (i > start) {
                last += ", ";
            }
            last += leaf_name(files[i]);
        }
        throw LongCheckError(
            std::to_string(files.size()) +
            " scan frames is not a whole number of long-set frames (" +
            std::to_string(leftover) +
            " left over). Each frame needs a normal and a long R, G, B set, "
            "six captures; a capture is missing or a stray file is present, "
            "and every frame after it would merge the wrong captures; nothing "
            "written. Last file(s) in the sequence: " +
            last);
    }
    return static_cast<int>(frames);
}

void check_long_tiffs(const std::vector<std::string>& files) {
    for (const std::string& p : files) {
        const std::string name = leaf_name(p);
        const std::size_t dot = name.find_last_of('.');
        if (dot == std::string::npos || dot == 0) {
            continue;
        }
        std::string suffix = name.substr(dot);
        for (char& ch : suffix) {
            if (ch >= 'A' && ch <= 'Z') {
                ch = static_cast<char>(ch - 'A' + 'a');
            }
        }
        if (suffix == ".tif" || suffix == ".tiff") {
            throw LongCheckError(
                name +
                ": TIFF input cannot take the long set, which needs raw clip "
                "semantics (1.0 = white level). Use the raw files or "
                "--no-long-set; nothing written.");
        }
    }
}

std::vector<std::string> check_long_exposures(
    const std::vector<std::string>& files,
    const std::map<std::string, LongExif>& exif) {
    std::set<double> by_pos[6];
    for (std::size_t i = 0; i < files.size(); ++i) {
        const auto it = exif.find(files[i]);
        if (it == exif.end()) {
            throw std::out_of_range("missing EXIF entry for " + files[i]);
        }
        if (it->second.exposure_s.has_value()) {
            by_pos[i % 6].insert(*it->second.exposure_s);
        }
    }
    std::vector<std::string> warnings;
    for (int pos = 0; pos < 6; ++pos) {
        if (by_pos[pos].size() > 1) {
            std::string values = "[";
            bool first = true;
            for (double v : by_pos[pos]) {
                if (!first) {
                    values += ", ";
                }
                first = false;
                values += py_float_str(v);
            }
            values += "]";
            warnings.push_back(
                std::string("WARNING: ") + kLongPositions[pos] +
                " frames have inconsistent exposures " + values +
                " \xE2\x80\x94 density scale will drift mid-roll.");
        }
    }
    bool unknown = false;
    for (std::size_t f0 = 0; f0 < files.size(); f0 += 6) {
        for (std::size_t c = 0; c < 3; ++c) {
            if (f0 + 3 + c >= files.size()) {
                throw std::out_of_range("file sequence is not whole frames");
            }
            const std::string& n_path = files[f0 + c];
            const std::string& l_path = files[f0 + 3 + c];
            const auto nit = exif.find(n_path);
            const auto lit = exif.find(l_path);
            if (nit == exif.end() || lit == exif.end()) {
                throw std::out_of_range("missing EXIF entry");
            }
            const std::optional<double>& n_exp = nit->second.exposure_s;
            const std::optional<double>& l_exp = lit->second.exposure_s;
            if (!n_exp.has_value() || !l_exp.has_value()) {
                unknown = true;
            } else if (*l_exp <= 1.5 * (*n_exp)) {
                LongCheckError err(
                    leaf_name(l_path) + " (" + py_float_str(*l_exp) +
                    " s) is not clearly longer than " + leaf_name(n_path) +
                    " (" + py_float_str(*n_exp) +
                    " s): long set is not longer than the normal set: "
                    "sequence shifted or a long set missing; nothing "
                    "written.");
                err.warnings = warnings;
                throw err;
            }
        }
    }
    if (unknown) {
        warnings.push_back(
            "WARNING: an EXIF exposure is missing, so the long/normal order "
            "could not be verified.");
    }
    return warnings;
}

// ---------------------------------------------------------------------------
// Registration helpers (raw_to_exr_personal.py:1394-:1573).
// ---------------------------------------------------------------------------

std::vector<float> long_bin2(const float* img, int height, int width,
                             int& out_h, int& out_w) {
    const int h = height - height % 2;
    const int w = width - width % 2;
    out_h = h / 2;
    out_w = w / 2;
    std::vector<float> out(static_cast<std::size_t>(out_h) * out_w);
    const std::size_t stride = static_cast<std::size_t>(width);
    for (int y = 0; y < out_h; ++y) {
        const float* r0 = img + static_cast<std::size_t>(2 * y) * stride;
        const float* r1 = r0 + stride;
        for (int x = 0; x < out_w; ++x) {
            const float p = (r0[2 * x] + r0[2 * x + 1]) +
                            (r1[2 * x] + r1[2 * x + 1]);
            out[static_cast<std::size_t>(y) * out_w + x] = p * 0.25f;
        }
    }
    return out;
}

std::vector<double> long_window(const float* a, int height, int width) {
    const std::size_t n = static_cast<std::size_t>(height) *
                          static_cast<std::size_t>(width);
    return windowed_with_mean(a, height, width, mean_f32(a, n));
}

LongDftPeak long_dft_peak(const std::vector<cplx>& spectrum, int height,
                          int width, double cy, double cx, double half,
                          double step) {
    const std::size_t n = static_cast<std::size_t>(height);
    const std::size_t m = static_cast<std::size_t>(width);
    const std::vector<double> offs = numpy_arange(-half, half + step / 2.0,
                                                  step);
    const std::size_t ny = offs.size();
    const std::size_t nx = offs.size();
    std::vector<double> ys(ny), xs(nx);
    for (std::size_t i = 0; i < ny; ++i) {
        ys[i] = cy + offs[i];
        xs[i] = cx + offs[i];
    }
    std::vector<double> fy(n), fx(m);
    for (std::size_t i = 0; i < n; ++i) {
        fy[i] = fftfreq_at(i, n);
    }
    for (std::size_t i = 0; i < m; ++i) {
        fx[i] = fftfreq_at(i, m);
    }
    const double twopi = 2.0 * 3.14159265358979323846;
    std::vector<cplx> ey(ny * n);
    for (std::size_t a = 0; a < ny; ++a) {
        for (std::size_t k = 0; k < n; ++k) {
            const double angle = twopi * ys[a] * fy[k];
            ey[a * n + k] = cplx(std::cos(angle), std::sin(angle));
        }
    }
    // tmp = ey @ spectrum, ny x m.
    std::vector<cplx> tmp(ny * m, cplx(0.0, 0.0));
    for (std::size_t a = 0; a < ny; ++a) {
        for (std::size_t k = 0; k < n; ++k) {
            const cplx e = ey[a * n + k];
            const cplx* row = spectrum.data() + k * m;
            cplx* dst = tmp.data() + a * m;
            for (std::size_t col = 0; col < m; ++col) {
                dst[col] += e * row[col];
            }
        }
    }
    // ex = exp(2j pi outer(fftfreq(m), xs)), m x nx.
    std::vector<cplx> ex(m * nx);
    for (std::size_t k = 0; k < m; ++k) {
        for (std::size_t b = 0; b < nx; ++b) {
            const double angle = twopi * fx[k] * xs[b];
            ex[k * nx + b] = cplx(std::cos(angle), std::sin(angle));
        }
    }
    std::vector<double> r(ny * nx, 0.0);
    const double denom = static_cast<double>(n) * static_cast<double>(m);
    for (std::size_t a = 0; a < ny; ++a) {
        for (std::size_t b = 0; b < nx; ++b) {
            cplx acc(0.0, 0.0);
            for (std::size_t k = 0; k < m; ++k) {
                acc += tmp[a * m + k] * ex[k * nx + b];
            }
            r[a * nx + b] = acc.real() / denom;
        }
    }
    std::size_t best = 0;
    double best_value = r[0];
    for (std::size_t i = 1; i < r.size(); ++i) {
        if (r[i] > best_value) {
            best_value = r[i];
            best = i;
        }
    }
    const std::size_t iy = best / nx;
    const std::size_t ix = best % nx;
    LongDftPeak out;
    out.y = ys[iy];
    out.x = xs[ix];
    out.value = best_value;
    return out;
}

LongPhasePeak long_phase_peak(const double* a, const double* b, int height,
                              int width) {
    const std::size_t h = static_cast<std::size_t>(height);
    const std::size_t w = static_cast<std::size_t>(width);
    const std::size_t n = h * w;
    std::vector<cplx> fa(n), fb(n);
    for (std::size_t i = 0; i < n; ++i) {
        fa[i] = cplx(a[i], 0.0);
        fb[i] = cplx(b[i], 0.0);
    }
    fft2(fa, height, width, false);
    fft2(fb, height, width, false);
    std::vector<cplx> r(n);
    for (std::size_t i = 0; i < n; ++i) {
        r[i] = fb[i] * std::conj(fa[i]);
        const double mag = std::hypot(r[i].real(), r[i].imag()) + 1e-12;
        r[i] /= mag;
    }
    std::vector<double> fy(h), fx(w);
    for (std::size_t i = 0; i < h; ++i) {
        fy[i] = fftfreq_at(i, h);
    }
    for (std::size_t i = 0; i < w; ++i) {
        fx[i] = fftfreq_at(i, w);
    }
    for (std::size_t y = 0; y < h; ++y) {
        for (std::size_t x = 0; x < w; ++x) {
            if (std::hypot(fy[y], fx[x]) > kRegFmax) {
                r[y * w + x] = cplx(0.0, 0.0);
            }
        }
    }
    std::vector<cplx> inv = r;
    fft2(inv, height, width, true);
    std::size_t best = 0;
    double best_value = inv[0].real();
    for (std::size_t i = 1; i < n; ++i) {
        const double v = inv[i].real();
        if (v > best_value) {
            best_value = v;
            best = i;
        }
    }
    const std::size_t py = best / w;
    const std::size_t px = best % w;
    LongDftPeak p1 = long_dft_peak(r, height, width, static_cast<double>(py),
                                   static_cast<double>(px), 1.0, 0.05);
    LongDftPeak p2 = long_dft_peak(r, height, width, p1.y, p1.x, 0.05,
                                   0.005);
    double sy = p2.y;
    double sx = p2.x;
    if (sy > static_cast<double>(h) / 2.0) {
        sy -= static_cast<double>(h);
    }
    if (sx > static_cast<double>(w) / 2.0) {
        sx -= static_cast<double>(w);
    }
    return LongPhasePeak{sy, sx, p2.value};
}

LongWarp long_estimate_warp(const float* ref, const float* mov, int height,
                            int width, double k0) {
    int hb = 0;
    int wb = 0;
    const std::vector<float> refb = long_bin2(ref, height, width, hb, wb);
    const std::vector<float> movb = long_bin2(mov, height, width, hb, wb);
    const std::size_t nb = static_cast<std::size_t>(hb) * wb;
    std::vector<float> a0(nb), b0(nb);
    const float k0f = static_cast<float>(k0);
    const float clip_lo = static_cast<float>(2e-3);
    const float clip_hi = static_cast<float>(0.85);
    for (std::size_t i = 0; i < nb; ++i) {
        float va = refb[i] * k0f;
        if (va < clip_lo) {
            va = clip_lo;
        } else if (va > clip_hi) {
            va = clip_hi;
        }
        float vb = movb[i];
        if (vb < clip_lo) {
            vb = clip_lo;
        } else if (vb > clip_hi) {
            vb = clip_hi;
        }
        a0[i] = std::log(va);
        b0[i] = std::log(vb);
    }
    LongWarp res;
    const double yc = (static_cast<double>(height) - 1.0) / 2.0;
    const double xc = (static_cast<double>(width) - 1.0) / 2.0;
    res.centre = {yc, xc};
    if (std::min(hb, wb) < 32 * kRegGrid) {
        return res;
    }
    const std::vector<double> aw = long_window(a0.data(), hb, wb);
    const std::vector<double> bw = long_window(b0.data(), hb, wb);
    const LongPhasePeak global = long_phase_peak(aw.data(), bw.data(), hb, wb);
    res.global_phase = true;
    res.global = global;
    res.t = {-2.0 * global.sy, -2.0 * global.sx};
    res.peak = global.peak;
    res.ok = global.peak >= 0.03;

    struct Row {
        double oy, ox, dy, dx, peak;
    };
    std::vector<Row> rows;
    for (int i = 0; i < kRegGrid; ++i) {
        for (int j = 0; j < kRegGrid; ++j) {
            const int ys0 = i * hb / kRegGrid;
            const int ys1 = (i + 1) * hb / kRegGrid;
            const int xs0 = j * wb / kRegGrid;
            const int xs1 = (j + 1) * wb / kRegGrid;
            const int th = ys1 - ys0;
            const int tw = xs1 - xs0;
            std::vector<float> ta(static_cast<std::size_t>(th) * tw);
            std::vector<float> tb(static_cast<std::size_t>(th) * tw);
            for (int yy = 0; yy < th; ++yy) {
                const float* srca =
                    a0.data() + static_cast<std::size_t>(ys0 + yy) * wb + xs0;
                const float* srcb =
                    b0.data() + static_cast<std::size_t>(ys0 + yy) * wb + xs0;
                std::copy(srca, srca + tw,
                          ta.begin() + static_cast<std::size_t>(yy) * tw);
                std::copy(srcb, srcb + tw,
                          tb.begin() + static_cast<std::size_t>(yy) * tw);
            }
            const std::size_t tn =
                static_cast<std::size_t>(th) * static_cast<std::size_t>(tw);
            const std::vector<double> taw = windowed_with_mean(
                ta.data(), th, tw, mean_f32_buffered(ta.data(), tn));
            const std::vector<double> tbw = windowed_with_mean(
                tb.data(), th, tw, mean_f32_buffered(tb.data(), tn));
            const LongPhasePeak pp =
                long_phase_peak(taw.data(), tbw.data(), th, tw);
            const double cy =
                2.0 * static_cast<double>(ys0 + ys1 - 1) / 2.0 + 0.5;
            const double cx =
                2.0 * static_cast<double>(xs0 + xs1 - 1) / 2.0 + 0.5;
            LongTileWarp tile;
            tile.row = i;
            tile.col = j;
            tile.sy = pp.sy;
            tile.sx = pp.sx;
            tile.peak = pp.peak;
            tile.accepted = pp.peak >= kRegMinPeak;
            tile.cy = cy;
            tile.cx = cx;
            tile.dy = -2.0 * pp.sy;
            tile.dx = -2.0 * pp.sx;
            res.tile_results.push_back(tile);
            if (!tile.accepted) {
                continue;
            }
            rows.push_back(Row{cy - yc, cx - xc, -2.0 * pp.sy, -2.0 * pp.sx,
                               pp.peak});
        }
    }
    if (rows.size() >= 6) {
        const std::size_t nr = rows.size();
        std::vector<char> keep(nr, 1);
        double cy_coef[3] = {0.0, 0.0, 0.0};
        double cx_coef[3] = {0.0, 0.0, 0.0};
        std::vector<double> r(nr, 0.0);
        const double eps = 2.220446049250313e-16;
        for (int iter = 0; iter < 2; ++iter) {
            int m = 0;
            for (std::size_t k = 0; k < nr; ++k) {
                if (keep[k]) {
                    ++m;
                }
            }
            std::vector<double> X(static_cast<std::size_t>(m) * 3);
            std::vector<double> by(static_cast<std::size_t>(m));
            std::vector<double> bx(static_cast<std::size_t>(m));
            int row = 0;
            for (std::size_t k = 0; k < nr; ++k) {
                if (!keep[k]) {
                    continue;
                }
                const double wt = std::sqrt(rows[k].peak);
                X[static_cast<std::size_t>(row) * 3 + 0] = 1.0 * wt;
                X[static_cast<std::size_t>(row) * 3 + 1] = rows[k].oy * wt;
                X[static_cast<std::size_t>(row) * 3 + 2] = rows[k].ox * wt;
                by[static_cast<std::size_t>(row)] = rows[k].dy * wt;
                bx[static_cast<std::size_t>(row)] = rows[k].dx * wt;
                ++row;
            }
            const double rcond = static_cast<double>(std::max(m, 3)) * eps;
            std::vector<double> sol_y, sol_x;
            lapack_lstsq(X, m, 3, by, rcond, sol_y);
            lapack_lstsq(X, m, 3, bx, rcond, sol_x);
            for (int c = 0; c < 3; ++c) {
                cy_coef[c] = sol_y[static_cast<std::size_t>(c)];
                cx_coef[c] = sol_x[static_cast<std::size_t>(c)];
            }
            std::vector<double> r_keep;
            r_keep.reserve(nr);
            for (std::size_t k = 0; k < nr; ++k) {
                const double fit_y =
                    cy_coef[0] + cy_coef[1] * rows[k].oy +
                    cy_coef[2] * rows[k].ox;
                const double fit_x =
                    cx_coef[0] + cx_coef[1] * rows[k].oy +
                    cx_coef[2] * rows[k].ox;
                r[k] = std::hypot(rows[k].dy - fit_y, rows[k].dx - fit_x);
                if (keep[k]) {
                    r_keep.push_back(r[k]);
                }
            }
            const double med = median_double(r_keep);
            const double thr = std::max(0.15, 3.0 * med);
            std::vector<char> next(nr, 0);
            int count = 0;
            bool same = true;
            for (std::size_t k = 0; k < nr; ++k) {
                next[k] = r[k] <= thr ? 1 : 0;
                if (next[k]) {
                    ++count;
                }
                if (next[k] != keep[k]) {
                    same = false;
                }
            }
            if (count < 6 || same) {
                break;
            }
            keep = next;
        }
        int kept = 0;
        double rms_sum = 0.0;
        for (std::size_t k = 0; k < nr; ++k) {
            if (keep[k]) {
                ++kept;
                rms_sum += r[k] * r[k];
            }
        }
        res.t = {cy_coef[0], cx_coef[0]};
        res.A = {{{cy_coef[1], cy_coef[2]}, {cx_coef[1], cx_coef[2]}}};
        res.tiles = kept;
        res.tile_rms = std::sqrt(rms_sum / static_cast<double>(kept));
    }
    const double ty = res.t[0];
    const double tx = res.t[1];
    const double a00 = res.A[0][0];
    const double a01 = res.A[0][1];
    const double a10 = res.A[1][0];
    const double a11 = res.A[1][1];
    double max_disp = 0.0;
    for (double oy : {-yc, yc}) {
        for (double ox : {-xc, xc}) {
            const double d = std::hypot(ty + a00 * oy + a01 * ox,
                                        tx + a10 * oy + a11 * ox);
            if (d > max_disp) {
                max_disp = d;
            }
        }
    }
    res.max_disp = max_disp;
    return res;
}

float long_lanczos3(float x) {
    if (!(std::fabs(x) < 3.0f)) {
        return 0.0f;
    }
    // np.sinc evaluates sin on a float32 array through NumPy's SIMD sin
    // loop: range reduction by pi/2 in three float32 pieces, then the
    // sin/cos minimax polynomials with fused multiply-add. Reproduce that
    // sequence so the Lanczos weights match raw_to_exr_personal.py bit for bit.
    auto bits = [](std::uint32_t b) {
        float f;
        std::memcpy(&f, &b, 4);
        return f;
    };
    auto np_sinf = [&bits](float v) -> float {
        const float magic = 12582912.0f;
        float q = v * bits(0x3f22f983u);
        q = (q + magic) - magic;
        float r = std::fmaf(bits(0xbfc90fd8u), q, v);
        r = std::fmaf(bits(0xb4a8885au), q, r);
        r = std::fmaf(bits(0xa7c234c4u), q, r);
        const float r2 = r * r;
        float p = std::fmaf(r2, bits(0x37cc730bu), bits(0xbab6036eu));
        p = std::fmaf(r2, p, bits(0x3d2aaa9eu));
        p = std::fmaf(r2, p, -0.5f);
        const float cosp = std::fmaf(r2, p, 1.0f);
        p = std::fmaf(r2, bits(0x363e9ddeu), bits(0xb95035ddu));
        p = std::fmaf(r2, p, bits(0x3c0888cdu));
        p = std::fmaf(r2, p, bits(0xbe2aaaabu));
        p = std::fmaf(r2, p, 0.0f);
        const float sinp = std::fmaf(r, p, r);
        const int qi = static_cast<int>(q);
        float out = (qi & 1) ? cosp : sinp;
        if (qi & 2) {
            out = -out;
        }
        return out;
    };
    auto sinc = [&bits, &np_sinf](float t) -> float {
        if (t == 0.0f) {
            return 1.0f;
        }
        const float y = bits(0x40490fdbu) * t;
        return np_sinf(y) / y;
    };
    return sinc(x) * sinc(x / 3.0f);
}

namespace {

template <typename Disp>
void lanczos_rows(const float* arr, int height, int width, Disp disp,
                  std::vector<float>& out, std::vector<std::uint8_t>& valid) {
    const std::size_t h = static_cast<std::size_t>(height);
    const std::size_t w = static_cast<std::size_t>(width);
    out.resize(h * w);
    valid.resize(h * w);
    for (std::size_t r = 0; r < h; ++r) {
        const float* row = arr + r * w;
        float* dst = out.data() + r * w;
        std::uint8_t* vrow = valid.data() + r * w;
        for (std::size_t c = 0; c < w; ++c) {
            const double src =
                static_cast<double>(c) -
                disp(static_cast<double>(r), static_cast<double>(c));
            const long long n = static_cast<long long>(std::floor(src));
            const float u = static_cast<float>(src - static_cast<double>(n));
            float acc = 0.0f;
            float norm = 0.0f;
            for (int j = -2; j < 4; ++j) {
                const float wt =
                    long_lanczos3(u - static_cast<float>(j));
                long long idx = n + j;
                if (idx < 0) {
                    idx = 0;
                } else if (idx > static_cast<long long>(w) - 1) {
                    idx = static_cast<long long>(w) - 1;
                }
                acc += wt * row[static_cast<std::size_t>(idx)];
                norm += wt;
            }
            dst[c] = acc / norm;
            vrow[c] = (n >= 2 && n + 3 <= static_cast<long long>(w) - 1)
                          ? 1
                          : 0;
        }
    }
}

}  // namespace

void long_warp_image(const float* img, int height, int width,
                     const LongWarp& reg, std::vector<float>& out,
                     std::vector<std::uint8_t>& valid) {
    const std::size_t h = static_cast<std::size_t>(height);
    const std::size_t w = static_cast<std::size_t>(width);
    if (reg.max_disp < 0.1) {
        out.assign(img, img + h * w);
        valid.assign(h * w, 1);
        return;
    }
    const double ty = reg.t[0];
    const double tx = reg.t[1];
    const double a00 = reg.A[0][0];
    const double a01 = reg.A[0][1];
    const double a10 = reg.A[1][0];
    const double a11 = reg.A[1][1];
    const double yc = reg.centre[0];
    const double xc = reg.centre[1];
    std::vector<float> tmp, tmp_t;
    std::vector<std::uint8_t> v1, v2;
    lanczos_rows(
        img, height, width,
        [=](double y, double x) {
            return tx + a10 * (y - yc) + a11 * (x - xc);
        },
        tmp, v1);
    tmp_t.resize(h * w);
    for (std::size_t y = 0; y < h; ++y) {
        for (std::size_t x = 0; x < w; ++x) {
            tmp_t[x * h + y] = tmp[y * w + x];
        }
    }
    std::vector<float> out_t;
    lanczos_rows(
        tmp_t.data(), width, height,
        [=](double x, double y) {
            return ty + a00 * (y - yc) + a01 * (x - xc);
        },
        out_t, v2);
    out.resize(h * w);
    valid.resize(h * w);
    for (std::size_t y = 0; y < h; ++y) {
        for (std::size_t x = 0; x < w; ++x) {
            const std::size_t idx = y * w + x;
            out[idx] = out_t[x * h + y];
            valid[idx] = static_cast<std::uint8_t>(
                v1[idx] && v2[x * h + y]);
        }
    }
}

LongRatioFit long_fit_ratio(const float* short_plane,
                            const float* long_plane,
                            const std::uint8_t* valid, int height, int width,
                            double k0) {
    (void)k0;
    LongRatioFit res;
    std::vector<float> ls;
    std::vector<float> ss;
    for (int y = 0; y < height; y += 4) {
        const std::size_t row = static_cast<std::size_t>(y) * width;
        for (int x = 0; x < width; x += 4) {
            const std::size_t i = row + static_cast<std::size_t>(x);
            const float l = long_plane[i];
            if (valid[i] && l < 0.8f) {
                ls.push_back(l);
                ss.push_back(short_plane[i]);
            }
        }
    }
    if (ls.size() < 3000) {
        res.reason = "too few valid pixels below 0.8 for the ratio fit";
        return res;
    }
    std::vector<float> sorted = ls;
    std::sort(sorted.begin(), sorted.end());
    const std::size_t n = sorted.size();
    const double pos = 0.001 * static_cast<double>(n - 1);
    const std::size_t lo_i = static_cast<std::size_t>(std::floor(pos));
    const double frac = pos - static_cast<double>(lo_i);
    float q = sorted[n - 1];
    if (lo_i + 1 < n) {
        q = static_cast<float>(
            static_cast<double>(sorted[lo_i]) +
            (static_cast<double>(sorted[lo_i + 1]) -
             static_cast<double>(sorted[lo_i])) *
                frac);
    }
    const double lo = std::max(static_cast<double>(q), 2e-3);
    if (lo >= 0.8) {
        res.reason = "no usable range below 0.8 for the ratio fit";
        return res;
    }
    const double log_lo = std::log10(lo);
    const double log_hi = std::log10(0.8);
    const double step = (log_hi - log_lo) / 25.0;
    std::vector<double> edges(26);
    for (int i = 0; i < 25; ++i) {
        edges[static_cast<std::size_t>(i)] =
            std::pow(10.0, log_lo + static_cast<double>(i) * step);
    }
    edges[25] = std::pow(10.0, log_hi);
    long long cnt[25] = {0};
    double sum_s[25] = {0.0};
    double sum_l[25] = {0.0};
    for (std::size_t i = 0; i < ls.size(); ++i) {
        const double l = static_cast<double>(ls[i]);
        const std::size_t ub = static_cast<std::size_t>(
            std::upper_bound(edges.begin(), edges.end(), l) -
            edges.begin());
        const long long idx = static_cast<long long>(ub) - 1;
        if (idx < 0 || idx >= 25) {
            continue;
        }
        cnt[idx] += 1;
        sum_s[idx] += static_cast<double>(ss[i]);
        sum_l[idx] += l;
    }
    int good_count = 0;
    bool good[25] = {false};
    for (int b = 0; b < 25; ++b) {
        const double s_mean =
            sum_s[b] / static_cast<double>(std::max<long long>(cnt[b], 1));
        if (cnt[b] >= 3000 && s_mean >= kFitShortMin) {
            good[b] = true;
            ++good_count;
        }
    }
    res.bins = good_count;
    if (good_count < 8) {
        res.reason = "only " + std::to_string(good_count) +
                     " usable bins (need 8) in the ratio fit";
        return res;
    }
    std::vector<double> x, y;
    x.reserve(static_cast<std::size_t>(good_count));
    y.reserve(static_cast<std::size_t>(good_count));
    for (int b = 0; b < 25; ++b) {
        if (!good[b]) {
            continue;
        }
        x.push_back(sum_s[b] / static_cast<double>(cnt[b]));
        y.push_back(sum_l[b] / static_cast<double>(cnt[b]));
    }
    const int nb = good_count;
    double sum_x2 = 0.0;
    for (std::size_t i = 0; i < x.size(); ++i) {
        sum_x2 += x[i] * x[i];
    }
    const double scale0 = std::sqrt(sum_x2);
    const double scale1 = std::sqrt(static_cast<double>(nb));
    std::vector<double> lhs(static_cast<std::size_t>(nb) * 2);
    for (int i = 0; i < nb; ++i) {
        lhs[static_cast<std::size_t>(i) * 2 + 0] = x[static_cast<std::size_t>(i)] / scale0;
        lhs[static_cast<std::size_t>(i) * 2 + 1] = 1.0 / scale1;
    }
    const double eps = 2.220446049250313e-16;
    const double rcond = static_cast<double>(nb) * eps;
    std::vector<double> sol;
    lapack_lstsq(lhs, nb, 2, y, rcond, sol);
    const double k = sol[0] / scale0;
    const double c = sol[1] / scale1;
    double max_resid = 0.0;
    for (std::size_t i = 0; i < x.size(); ++i) {
        const double xi = x[i];
        const double yi = y[i];
        const double resid = (yi - (k * xi + c)) / yi * 100.0;
        const double a = std::fabs(resid);
        if (a > max_resid) {
            max_resid = a;
        }
    }
    res.k = k;
    res.c = c;
    res.max_resid_pct = max_resid;
    if (!(k >= 1.5 && k <= 1000.0)) {
        res.reason = "fitted ratio " + format_g3(k) + " outside 1.5 .. 1000";
        return res;
    }
    res.ok = true;
    return res;
}

std::vector<float> long_blend_weights(const float* long_warped,
                                      const std::uint8_t* valid, int height,
                                      int width) {
    const std::size_t n = static_cast<std::size_t>(height) *
                          static_cast<std::size_t>(width);
    const float hi = static_cast<float>(kLongClipHi);
    const float span = static_cast<float>(kLongClipHi - kLongBlendLo);
    std::vector<float> w(n);
    for (std::size_t i = 0; i < n; ++i) {
        float v = (hi - long_warped[i]) / span;
        if (v < 0.0f) {
            v = 0.0f;
        } else if (v > 1.0f) {
            v = 1.0f;
        }
        if (!valid[i]) {
            v = 0.0f;
        }
        w[i] = v;
    }
    return w;
}

LongMergeResult merge_long_channel(const std::vector<float>& short_plane,
                                   const std::vector<float>& long_plane,
                                   int height, int width) {
    const std::size_t np = static_cast<std::size_t>(height) *
                           static_cast<std::size_t>(width);
    if (short_plane.size() != np || long_plane.size() != np) {
        throw std::invalid_argument("merge_long_channel: plane size mismatch");
    }
    LongMergeResult res;
    auto fallback = [&](const std::string& reason, LongMergeResult& r) {
        r.info.fallback = reason;
        r.merged = short_plane;
        return r;
    };
    std::vector<float> ratios;
    for (int y = 0; y < height; y += 4) {
        const std::size_t row = static_cast<std::size_t>(y) * width;
        for (int x = 0; x < width; x += 4) {
            const std::size_t i = row + static_cast<std::size_t>(x);
            const float l = long_plane[i];
            const float s = short_plane[i];
            if (l > 0.05f && l < 0.8f && s > 0.0f) {
                ratios.push_back(l / s);
            }
        }
    }
    if (ratios.size() < 10000) {
        return fallback("fewer than 10000 pixels with a usable long/normal "
                        "ratio",
                        res);
    }
    std::sort(ratios.begin(), ratios.end());
    float med;
    if (ratios.size() % 2 == 1) {
        med = ratios[ratios.size() / 2];
    } else {
        med = static_cast<float>(
            (static_cast<double>(ratios[ratios.size() / 2 - 1]) +
             static_cast<double>(ratios[ratios.size() / 2])) *
            0.5);
    }
    const double k0 = static_cast<double>(med);
    res.k0 = k0;
    res.info.k0 = round_decimals(k0, 4);

    const LongWarp reg = long_estimate_warp(short_plane.data(),
                                            long_plane.data(), height, width,
                                            k0);
    res.reg = reg;
    res.info.shift_px =
        std::array<double, 2>{round_decimals(reg.t[0], 3),
                              round_decimals(reg.t[1], 3)};
    res.info.affine =
        std::array<std::array<double, 2>, 2>{
            {std::array<double, 2>{round_decimals(reg.A[0][0], 7),
                                   round_decimals(reg.A[0][1], 7)},
             std::array<double, 2>{round_decimals(reg.A[1][0], 7),
                                   round_decimals(reg.A[1][1], 7)}}};
    res.info.max_disp_px = round_decimals(reg.max_disp, 3);
    res.info.peak = round_decimals(reg.peak, 4);
    res.info.tiles = reg.tiles;
    if (reg.tile_rms.has_value()) {
        res.info.tile_rms_px = round_decimals(*reg.tile_rms, 3);
    }
    if (!reg.ok) {
        return fallback(
            "registration peak " + format_fixed(reg.peak, 3) + " below 0.03",
            res);
    }
    std::vector<float> long_s;
    std::vector<std::uint8_t> valid;
    long_warp_image(long_plane.data(), height, width, reg, long_s, valid);
    res.info.shift_applied = reg.max_disp >= 0.1;
    const LongRatioFit fit =
        long_fit_ratio(short_plane.data(), long_s.data(), valid.data(), height,
                       width, k0);
    res.fit = fit;
    res.info.fit_bins = fit.bins;
    if (fit.max_resid_pct.has_value()) {
        res.info.fit_max_resid_pct = round_decimals(*fit.max_resid_pct, 3);
    }
    if (!fit.ok) {
        return fallback(fit.reason.value_or(std::string()), res);
    }
    const double k = *fit.k;
    const double c = *fit.c;
    res.info.k = round_decimals(k, 5);
    res.info.c = round_decimals(c, 6);
    res.info.offset_short = round_decimals(c / k, 6);
    const std::vector<float> w =
        long_blend_weights(long_s.data(), valid.data(), height, width);
    const float kf = static_cast<float>(k);
    res.merged.resize(np);
    std::size_t positive = 0;
    for (std::size_t i = 0; i < np; ++i) {
        const float q = long_s[i] / kf;
        const float a = w[i] * q;
        const float omw = 1.0f - w[i];
        const float b = omw * short_plane[i];
        res.merged[i] = a + b;
        if (w[i] > 0.0f) {
            ++positive;
        }
    }
    res.info.long_fraction = round_decimals(
        static_cast<double>(positive) / static_cast<double>(np), 4);
    return res;
}

namespace {

void append_number(std::string& out, double value) {
    char buf[64];
    const auto r = std::to_chars(buf, buf + sizeof buf, value);
    std::string s(buf, r.ptr);
    if (s.find_first_of(".eEn") == std::string::npos) {
        s += ".0";
    }
    out += s;
}

void append_string(std::string& out, const std::string& value) {
    out += '"';
    for (char ch : value) {
        if (ch == '"' || ch == '\\') {
            out += '\\';
            out += ch;
        } else if (ch == '\n') {
            out += "\\n";
        } else if (ch == '\t') {
            out += "\\t";
        } else if (static_cast<unsigned char>(ch) < 0x20) {
            char buf[8];
            std::snprintf(buf, sizeof buf, "\\u%04x",
                          static_cast<unsigned char>(ch));
            out += buf;
        } else {
            out += ch;
        }
    }
    out += '"';
}

void append_optional_number(std::string& out, const std::optional<double>& v) {
    if (v.has_value()) {
        append_number(out, *v);
    } else {
        out += "null";
    }
}

}  // namespace

std::string long_merge_info_json(const LongMergeInfo& info) {
    std::string out = "{";
    out += "\"k0\": ";
    append_optional_number(out, info.k0);
    out += ", \"k\": ";
    append_optional_number(out, info.k);
    out += ", \"c\": ";
    append_optional_number(out, info.c);
    out += ", \"offset_short\": ";
    append_optional_number(out, info.offset_short);
    out += ", \"shift_px\": ";
    if (info.shift_px.has_value()) {
        out += "[";
        append_number(out, (*info.shift_px)[0]);
        out += ", ";
        append_number(out, (*info.shift_px)[1]);
        out += "]";
    } else {
        out += "null";
    }
    out += ", \"affine\": ";
    if (info.affine.has_value()) {
        out += "[[";
        append_number(out, (*info.affine)[0][0]);
        out += ", ";
        append_number(out, (*info.affine)[0][1]);
        out += "], [";
        append_number(out, (*info.affine)[1][0]);
        out += ", ";
        append_number(out, (*info.affine)[1][1]);
        out += "]]";
    } else {
        out += "null";
    }
    out += ", \"max_disp_px\": ";
    append_optional_number(out, info.max_disp_px);
    out += ", \"shift_applied\": ";
    out += info.shift_applied ? "true" : "false";
    out += ", \"peak\": ";
    append_optional_number(out, info.peak);
    out += ", \"tiles\": ";
    out += info.tiles.has_value() ? std::to_string(*info.tiles) : "null";
    out += ", \"tile_rms_px\": ";
    append_optional_number(out, info.tile_rms_px);
    out += ", \"fit_bins\": ";
    out += info.fit_bins.has_value() ? std::to_string(*info.fit_bins) : "null";
    out += ", \"fit_max_resid_pct\": ";
    append_optional_number(out, info.fit_max_resid_pct);
    out += ", \"long_fraction\": ";
    append_number(out, info.long_fraction);
    out += ", \"fallback\": ";
    if (info.fallback.has_value()) {
        append_string(out, *info.fallback);
    } else {
        out += "null";
    }
    out += "}";
    return out;
}

}  // namespace scancore
