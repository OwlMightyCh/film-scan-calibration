#include "Imaging.hpp"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <stdexcept>
#include <vector>

#include "scancore/colour.hpp"

namespace scancore {
namespace imaging {
namespace {

constexpr double kDisplayGamma = 1.0 / 2.2;
constexpr double kNegDensityMin = 0.05;
constexpr double kNegDensityMax = 2.6;
constexpr double kNegSpanMin = 0.8;

std::size_t index3(int y, int width, int x) {
    return (static_cast<std::size_t>(y) * static_cast<std::size_t>(width) +
            static_cast<std::size_t>(x)) * 3;
}

bool nan_less(double a, double b) {
    const bool an = std::isnan(a);
    const bool bn = std::isnan(b);
    if (an || bn) return bn && !an;
    return a < b;
}

// np.percentile(values, q, method="linear").
double percentile_linear(std::vector<double>& values, double q_percent) {
    const std::size_t n = values.size();
    if (n == 0) return std::nan("");
    // numpy.percentile: q = np.true_divide(q, 100).
    const double q = q_percent / 100.0;
    const double virtual_index = static_cast<double>(n - 1) * q;
    double previous = std::floor(virtual_index);
    double next = previous + 1.0;
    if (!(virtual_index < static_cast<double>(n - 1))) {
        previous = -1.0;
        next = -1.0;
    }
    if (virtual_index < 0.0) {
        previous = 0.0;
        next = 0.0;
    }
    // NumPy sorts in place (NaNs last) and interpolates the two neighbours.
    auto position = [&](double value) -> std::size_t {
        const auto p = static_cast<std::ptrdiff_t>(value);
        if (p < 0) return n - static_cast<std::size_t>(-p);
        return static_cast<std::size_t>(p);
    };
    const std::size_t i0 = position(previous);
    const std::size_t i1 = position(next);
    std::size_t needed[2] = {i0, i1};
    if (needed[1] < needed[0]) std::swap(needed[0], needed[1]);
    if (needed[0] == needed[1]) {
        std::nth_element(values.begin(), values.begin() +
                         static_cast<std::ptrdiff_t>(needed[0]), values.end(), nan_less);
    } else {
        std::nth_element(values.begin(), values.begin() +
                         static_cast<std::ptrdiff_t>(needed[0]), values.end(), nan_less);
        std::nth_element(values.begin() + static_cast<std::ptrdiff_t>(needed[0] + 1),
                         values.begin() + static_cast<std::ptrdiff_t>(needed[1]),
                         values.end(), nan_less);
    }
    const double a = values[i0];
    const double b = values[i1];
    // numpy _lerp: a + diff * gamma, or b - diff * (1 - gamma) at gamma >= 0.5.
    const double gamma = virtual_index - previous;
    const double diff = b - a;
    if (gamma >= 0.5) return b - diff * (1.0 - gamma);
    return a + diff * gamma;
}

double clip01(double value) {
    if (std::isnan(value)) return value;
    if (value <= 0.0) return 0.0;
    return value > 1.0 ? 1.0 : value;
}

std::uint8_t round_uint8(double value) {
    if (std::isnan(value)) return 0;
    const double rounded = std::nearbyint(value);
    if (!(rounded > 0.0)) return 0;
    if (rounded >= 255.0) return 255;
    return static_cast<std::uint8_t>(rounded);
}

}  // namespace

void density_limits(const double* dens, int height, int width, int channels,
                    double lo[3], double hi[3]) {
    if (channels < 3) {
        throw std::invalid_argument("density array must have three channels");
    }
    if (height <= 0 || width <= 0) {
        for (int c = 0; c < 3; ++c) {
            lo[c] = 0.0;
            hi[c] = 1.0;
        }
        return;
    }
    const std::size_t ch = static_cast<std::size_t>(channels);
    const int row0 = std::min(height / 6, std::max(0, height - 1));
    const int row1 = std::min(height, std::max(row0 + 1, (5 * height) / 6));
    const int col0 = std::min(width / 5, std::max(0, width - 1));
    const int col1 = std::min(width, std::max(col0 + 1, (4 * width) / 5));
    const std::size_t total = static_cast<std::size_t>(row1 - row0) *
                              static_cast<std::size_t>(col1 - col0);
    auto at = [&](int y, int x, int c) -> double {
        return dens[(static_cast<std::size_t>(y) * static_cast<std::size_t>(width) +
                     static_cast<std::size_t>(x)) * ch + static_cast<std::size_t>(c)];
    };
    std::vector<std::size_t> chosen;
    if (total == 0) {
        chosen.reserve(static_cast<std::size_t>(height) * static_cast<std::size_t>(width));
        for (int y = 0; y < height; ++y) {
            for (int x = 0; x < width; ++x) {
                chosen.push_back(static_cast<std::size_t>(y) * static_cast<std::size_t>(width) +
                                 static_cast<std::size_t>(x));
            }
        }
    } else {
        std::size_t usable = 0;
        std::vector<std::size_t> usable_pixels;
        usable_pixels.reserve(total);
        auto pixel_index = [&](int y, int x) -> std::size_t {
            return static_cast<std::size_t>(y) * static_cast<std::size_t>(width) +
                   static_cast<std::size_t>(x);
        };
        for (int y = row0; y < row1; ++y) {
            for (int x = col0; x < col1; ++x) {
                bool ok = true;
                for (int c = 0; c < 3; ++c) {
                    const double v = at(y, x, c);
                    if (!(v >= kNegDensityMin && v <= kNegDensityMax)) {
                        ok = false;
                        break;
                    }
                }
                if (ok) {
                    usable_pixels.push_back(pixel_index(y, x));
                    ++usable;
                }
            }
        }
        if (static_cast<double>(usable) < 0.01 * static_cast<double>(total)) {
            chosen.reserve(total);
            for (int y = row0; y < row1; ++y) {
                for (int x = col0; x < col1; ++x) chosen.push_back(pixel_index(y, x));
            }
        } else {
            chosen = std::move(usable_pixels);
        }
        if (chosen.empty()) {
            for (int y = row0; y < row1; ++y) {
                for (int x = col0; x < col1; ++x) chosen.push_back(pixel_index(y, x));
            }
        }
    }
    std::vector<double> values(chosen.size());
    for (int c = 0; c < 3; ++c) {
        for (std::size_t i = 0; i < chosen.size(); ++i) {
            const std::size_t p = chosen[i];
            values[i] = dens[p * ch + static_cast<std::size_t>(c)];
        }
        double vlo = percentile_linear(values, 1.0);
        values.resize(chosen.size());
        for (std::size_t i = 0; i < chosen.size(); ++i) {
            const std::size_t p = chosen[i];
            values[i] = dens[p * ch + static_cast<std::size_t>(c)];
        }
        double vhi = percentile_linear(values, 99.5);
        if (vhi - vlo < kNegSpanMin) {
            const double mid = 0.5 * (vlo + vhi);
            vlo = mid - kNegSpanMin / 2.0;
            vhi = mid + kNegSpanMin / 2.0;
        }
        lo[c] = vlo;
        hi[c] = vhi;
    }
}

std::vector<std::uint8_t> density_preview(const double* dens, int height, int width,
                                          int channels, const double lo[3],
                                          const double hi[3]) {
    if (channels < 3) {
        throw std::invalid_argument("density array must have three channels");
    }
    const std::size_t count = static_cast<std::size_t>(height) *
                              static_cast<std::size_t>(width);
    std::vector<std::uint8_t> out(count * 3);
    if (height <= 0 || width <= 0) return out;
    const std::size_t ch = static_cast<std::size_t>(channels);
    for (int c = 0; c < 3; ++c) {
        const double lo_c = lo[c];
        double span = hi[c] - lo_c;
        if (span <= 0.0) span = 1.0;
        for (std::size_t i = 0; i < count; ++i) {
            const double d = dens[i * ch + static_cast<std::size_t>(c)];
            const double t = clip01((d - lo_c) / span);
            out[i * 3 + static_cast<std::size_t>(c)] = round_uint8(t * 255.0);
        }
    }
    return out;
}

std::vector<std::uint8_t> reversal_preview(const float* rgb, int height, int width,
                                           int step, int& out_height, int& out_width) {
    out_height = height > 0 ? (height + step - 1) / step : 0;
    out_width = width > 0 ? (width + step - 1) / step : 0;
    const std::size_t count = static_cast<std::size_t>(out_height) *
                              static_cast<std::size_t>(out_width);
    std::vector<std::uint8_t> out(count * 3);
    for (int sy = 0; sy < out_height; ++sy) {
        const int y = sy * step;
        for (int sx = 0; sx < out_width; ++sx) {
            const int x = sx * step;
            const std::size_t src = index3(y, width, x);
            const std::size_t dst = (static_cast<std::size_t>(sy) *
                                     static_cast<std::size_t>(out_width) +
                                     static_cast<std::size_t>(sx)) * 3;
            for (int c = 0; c < 3; ++c) {
                const double value = clip01(static_cast<double>(rgb[src + static_cast<std::size_t>(c)]));
                const double scaled = std::pow(value, kDisplayGamma);
                out[dst + static_cast<std::size_t>(c)] = round_uint8(scaled * 255.0);
            }
        }
    }
    return out;
}

std::vector<std::uint8_t> negative_preview(const float* rgb, int height, int width,
                                           int step, double lo[3], double hi[3],
                                           int& out_height, int& out_width) {
    out_height = height > 0 ? (height + step - 1) / step : 0;
    out_width = width > 0 ? (width + step - 1) / step : 0;
    const std::size_t count = static_cast<std::size_t>(out_height) *
                              static_cast<std::size_t>(out_width);
    std::vector<double> dens(count * 3);
    for (int sy = 0; sy < out_height; ++sy) {
        const int y = sy * step;
        for (int sx = 0; sx < out_width; ++sx) {
            const int x = sx * step;
            const std::size_t src = index3(y, width, x);
            const std::size_t dst = (static_cast<std::size_t>(sy) *
                                     static_cast<std::size_t>(out_width) +
                                     static_cast<std::size_t>(sx)) * 3;
            for (int c = 0; c < 3; ++c) {
                const double v = static_cast<double>(rgb[src + static_cast<std::size_t>(c)]);
                double clamped;
                if (std::isnan(v) || v >= 1e-6) {
                    clamped = v;
                } else {
                    clamped = 1e-6;
                }
                dens[dst + static_cast<std::size_t>(c)] = -std::log10(clamped);
            }
        }
    }
    density_limits(dens.data(), out_height, out_width, 3, lo, hi);
    return density_preview(dens.data(), out_height, out_width, 3, lo, hi);
}

std::vector<std::uint8_t> crop_preview(const float* rgb, int height, int width,
                                       bool reversal, bool has_limits,
                                       const double* lo, const double* hi,
                                       double out_lo[3], double out_hi[3]) {
    const std::size_t count = static_cast<std::size_t>(height) *
                              static_cast<std::size_t>(width);
    if (reversal) {
        int out_h = 0, out_w = 0;
        return reversal_preview(rgb, height, width, 1, out_h, out_w);
    }
    std::vector<double> dens(count * 3);
    for (std::size_t i = 0; i < count; ++i) {
        for (int c = 0; c < 3; ++c) {
            const double v = static_cast<double>(rgb[i * 3 + static_cast<std::size_t>(c)]);
            double clamped;
            if (std::isnan(v) || v >= 1e-6) {
                clamped = v;
            } else {
                clamped = 1e-6;
            }
            dens[i * 3 + static_cast<std::size_t>(c)] = -std::log10(clamped);
        }
    }
    double limits_lo[3];
    double limits_hi[3];
    if (!has_limits || lo == nullptr || hi == nullptr) {
        density_limits(dens.data(), height, width, 3, limits_lo, limits_hi);
    } else {
        for (int c = 0; c < 3; ++c) {
            limits_lo[c] = lo[c];
            limits_hi[c] = hi[c];
        }
    }
    for (int c = 0; c < 3; ++c) {
        if (out_lo != nullptr) out_lo[c] = limits_lo[c];
        if (out_hi != nullptr) out_hi[c] = limits_hi[c];
    }
    return density_preview(dens.data(), height, width, 3, limits_lo, limits_hi);
}

}  // namespace imaging
}  // namespace scancore
