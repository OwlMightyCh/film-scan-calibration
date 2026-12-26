#include "scancore/fit_stages.hpp"

#include <algorithm>
#include <atomic>
#include <charconv>
#include <cmath>
#include <cstdarg>
#include <cstddef>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <limits>
#include <map>
#include <mutex>
#include <stdexcept>
#include <string>
#include <thread>
#include <utility>
#include <vector>

// colorchecker_calibration.py:267-482 (fit sets, staged fits, leave-one-out
// folds, stage table blocks and recommendation) and :659-711
// (alternatives_pass), plus the light-scenario pass of analysis_main
// (:1260-1315) and the C-41 alternative target chain of route_c41.py:270-321.

namespace scancore {

namespace detail {

// route_c41.py:189 Setup.bracket_limit (the route object's bracket_limit).
double bracket_limit(const CalibRoute& setup, const std::string& name) {
    return setup.bracket_limit(name);
}

// Python round(x, 9): round-half-even on the exact double value to 9 decimals.
double py_round9(double x) {
    if (!std::isfinite(x)) return x;
    char buf[128];
    std::snprintf(buf, sizeof buf, "%.9f", x);
    return std::strtod(buf, nullptr);
}

// np.argmax: the first maximum; a NaN outranks every number (first NaN wins).
std::size_t np_argmax(const double* v, std::size_t n) {
    std::size_t j = 0;
    double best = v[0];
    for (std::size_t i = 1; i < n; ++i) {
        const double x = v[i];
        if (std::isnan(best)) continue;
        if (std::isnan(x)) {
            best = x;
            j = i;
            continue;
        }
        if (x > best) {
            best = x;
            j = i;
        }
    }
    return j;
}

}  // namespace detail

namespace {

using detail::bracket_limit;
using detail::np_argmax;
using detail::py_round9;

// colour-science 0.4.7 delta_E CIE 2000 constants, as in Residuals.cpp
// (colorchecker_calibration.py:203 de2000).
constexpr double kDeg2Rad = 0.017453292519943295;   // pi / 180
constexpr double kRad2Deg = 57.29577951308232;      // 180 / pi
constexpr double kPow25To7 = 6103515625.0;          // 25 ** 7

// np.where(logical_and(b == 0, a_p == 0), 0, np.degrees(np.arctan2(b, a_p)) % 360)
double hue_deg(double b, double a_p) {
    if (b == 0.0 && a_p == 0.0) return 0.0;
    const double d = std::atan2(b, a_p) * kRad2Deg;
    double r = std::fmod(d, 360.0);
    if (r == 0.0) r = 0.0;  // np.remainder(-0.0, 360) is +0.0
    if (r < 0.0) r += 360.0;
    return r;
}

// colour.difference.delta_E_CIE2000 (the same arithmetic as Residuals.cpp).
double delta_e_2000(const double lab1[3], const double lab2[3]) {
    const double L_1 = lab1[0], a_1 = lab1[1], b_1 = lab1[2];
    const double L_2 = lab2[0], a_2 = lab2[1], b_2 = lab2[2];

    const double C_1_ab = std::hypot(a_1, b_1);
    const double C_2_ab = std::hypot(a_2, b_2);
    const double C_bar_ab = (C_1_ab + C_2_ab) / 2.0;
    const double C_bar_ab_7 = std::pow(C_bar_ab, 7.0);
    const double G = 0.5 * (1.0 - std::sqrt(C_bar_ab_7 / (C_bar_ab_7 + kPow25To7)));

    const double a_p_1 = (1.0 + G) * a_1;
    const double a_p_2 = (1.0 + G) * a_2;
    const double C_p_1 = std::hypot(a_p_1, b_1);
    const double C_p_2 = std::hypot(a_p_2, b_2);

    const double h_p_1 = hue_deg(b_1, a_p_1);
    const double h_p_2 = hue_deg(b_2, a_p_2);

    const double delta_L_p = L_2 - L_1;
    const double delta_C_p = C_p_2 - C_p_1;

    const double h_p_2_s_1 = h_p_2 - h_p_1;
    const double C_p_1_m_2 = C_p_1 * C_p_2;
    double delta_h_p;
    if (C_p_1_m_2 == 0.0) delta_h_p = 0.0;
    else if (std::fabs(h_p_2_s_1) <= 180.0) delta_h_p = h_p_2_s_1;
    else if (h_p_2_s_1 > 180.0) delta_h_p = h_p_2_s_1 - 360.0;
    else if (h_p_2_s_1 < -180.0) delta_h_p = h_p_2_s_1 + 360.0;
    else delta_h_p = 0.0;  // np.select default (NaN hue difference)

    const double delta_H_p = 2.0 * std::sqrt(C_p_1_m_2) * std::sin(kDeg2Rad * (delta_h_p / 2.0));

    const double L_bar_p = (L_1 + L_2) / 2.0;
    const double C_bar_p = (C_p_1 + C_p_2) / 2.0;

    const double a_h_p_1_s_2 = std::fabs(h_p_1 - h_p_2);
    const double h_p_1_a_2 = h_p_1 + h_p_2;
    double h_bar_p;
    if (C_p_1_m_2 == 0.0) h_bar_p = h_p_1_a_2;
    else if (a_h_p_1_s_2 <= 180.0) h_bar_p = h_p_1_a_2 / 2.0;
    else if (a_h_p_1_s_2 > 180.0 && h_p_1_a_2 < 360.0) h_bar_p = (h_p_1_a_2 + 360.0) / 2.0;
    else if (a_h_p_1_s_2 > 180.0 && h_p_1_a_2 >= 360.0) h_bar_p = (h_p_1_a_2 - 360.0) / 2.0;
    else h_bar_p = 0.0;  // np.select default (NaN hue)

    double T = 1.0;
    T = T - 0.17 * std::cos(kDeg2Rad * (h_bar_p - 30.0));
    T = T + 0.24 * std::cos(kDeg2Rad * (2.0 * h_bar_p));
    T = T + 0.32 * std::cos(kDeg2Rad * (3.0 * h_bar_p + 6.0));
    T = T - 0.20 * std::cos(kDeg2Rad * (4.0 * h_bar_p - 63.0));

    const double q_theta = (h_bar_p - 275.0) / 25.0;
    const double delta_theta = 30.0 * std::exp(-(q_theta * q_theta));

    const double C_bar_p_7 = std::pow(C_bar_p, 7.0);
    const double R_C = 2.0 * std::sqrt(C_bar_p_7 / (C_bar_p_7 + kPow25To7));

    const double L_bar_p_2 = (L_bar_p - 50.0) * (L_bar_p - 50.0);
    const double S_L = 1.0 + ((0.015 * L_bar_p_2) / std::sqrt(20.0 + L_bar_p_2));
    const double S_C = 1.0 + 0.045 * C_bar_p;
    const double S_H = 1.0 + (0.015 * C_bar_p) * T;

    const double R_T = -std::sin(kDeg2Rad * (2.0 * delta_theta)) * R_C;

    const double q_L = delta_L_p / S_L;
    const double q_C = delta_C_p / S_C;
    const double q_H = delta_H_p / S_H;
    double sum = (q_L * q_L + q_C * q_C);
    sum = sum + q_H * q_H;
    sum = sum + (R_T * q_C) * q_H;
    return std::sqrt(sum);
}

// np.nan_to_num default (NaN -> 0, +-inf -> +-finfo(float64).max).
double nan_to_num(double x) {
    if (std::isnan(x)) return 0.0;
    if (std::isinf(x)) {
        return x > 0 ? std::numeric_limits<double>::max()
                     : -std::numeric_limits<double>::max();
    }
    return x;
}

// Python repr(float), used where CC formats a float with %s (AT_LIMIT).
std::string py_float_repr(double x) {
    if (std::isnan(x)) return "nan";
    if (std::isinf(x)) return x < 0 ? "-inf" : "inf";
    if (x == 0.0) return std::signbit(x) ? "-0.0" : "0.0";
    char buf[64];
    const auto result = std::to_chars(buf, buf + sizeof buf, x, std::chars_format::scientific);
    const std::string sci(buf, result.ptr);
    bool negative = false;
    std::size_t pos = 0;
    if (sci[pos] == '-') {
        negative = true;
        ++pos;
    }
    const std::size_t epos = sci.find('e');
    const std::string mantissa = sci.substr(pos, epos - pos);
    const int exponent = std::atoi(sci.c_str() + epos + 1);
    std::string digits;
    for (char c : mantissa) {
        if (c != '.') digits.push_back(c);
    }
    std::string out = negative ? "-" : "";
    if (exponent < -4 || exponent >= 16) {
        out += digits.substr(0, 1);
        if (digits.size() > 1) out += "." + digits.substr(1);
        out += "e";
        out += exponent < 0 ? "-" : "+";
        const int mag = exponent < 0 ? -exponent : exponent;
        if (mag < 10) out += "0";
        out += std::to_string(mag);
    } else if (exponent >= 0) {
        std::string intpart = digits.substr(
            0, std::min<std::size_t>(digits.size(), static_cast<std::size_t>(exponent) + 1));
        while (intpart.size() < static_cast<std::size_t>(exponent) + 1) intpart.push_back('0');
        const std::string frac = digits.size() > static_cast<std::size_t>(exponent) + 1
                                     ? digits.substr(static_cast<std::size_t>(exponent) + 1)
                                     : "0";
        out += intpart + "." + frac;
    } else {
        out += "0.";
        out.append(static_cast<std::size_t>(-exponent - 1), '0');
        out += digits;
    }
    return out;
}

// Python min(list) / max(list): first element first, later NaNs never win.
double py_min(const std::vector<double>& v) {
    double m = v[0];
    for (std::size_t i = 1; i < v.size(); ++i) {
        if (v[i] < m) m = v[i];
    }
    return m;
}

double py_max(const std::vector<double>& v) {
    double m = v[0];
    for (std::size_t i = 1; i < v.size(); ++i) {
        if (v[i] > m) m = v[i];
    }
    return m;
}

RouteBasis basis_of(const RouteStage& stage) {
    return stage.basis == "stock" ? RouteBasis::Stock : RouteBasis::Identity;
}

std::size_t param_slot(const CalibRoute& setup, const std::string& name) {
    const std::vector<std::string>& params = setup.params();
    for (std::size_t i = 0; i < params.size(); ++i) {
        if (params[i] == name) return i;
    }
    throw std::out_of_range("unknown parameter: " + name);
}

// colorchecker_calibration.py:233 fit_one. The public fit_one has no iteration
// callback. For cancellable batches feed the same starts to the public TRF
// solver, polling at its residual/Jacobian evaluations. Only the winning
// values (not the per-start diagnostics) are needed by the stage table.
StageValues fit_stage_values(const CalibRoute& setup, const double* K, const double* tlab,
                             std::size_t rows, const std::vector<std::size_t>& idx,
                             const RouteStage& stage, const std::vector<std::vector<double>>& starts,
                             FitWorkspace& workspace, const std::function<void()>& check_cancel,
                             const double* target_k) {
    if (stage.objective == "density") {
        FitOneResult fit =
            density_fit(setup, K, target_k, rows, idx, stage, workspace, check_cancel);
        return {stage.name, std::move(fit.values), std::move(fit.unrounded)};
    }
    if (!check_cancel || stage.params.empty()) {
        auto fit = fit_one(setup, K, tlab, rows, idx, stage, starts, workspace, target_k);
        return {stage.name, std::move(fit.values), std::move(fit.unrounded)};
    }
    std::vector<double> k, lab, lo, hi, r0(idx.size());
    for (auto p : idx) {
        if (p >= rows) throw std::out_of_range("patch index");
        k.insert(k.end(), K + 3 * p, K + 3 * p + 3);
        lab.insert(lab.end(), tlab + 3 * p, tlab + 3 * p + 3);
    }
    std::vector<std::size_t> slots;
    for (const auto& name : stage.params) {
        slots.push_back(param_slot(setup, name));
        const auto bound = setup.bound(name);
        lo.push_back(bound.min);
        hi.push_back(bound.max);
    }
    RouteWorkspace route;
    const auto basis = basis_of(stage);
    auto fun = [&](const double* x, double* out) {
        check_cancel();
        setup.batch_residuals(k.data(), lab.data(), idx.size(), x, 1, slots, basis, out, route);
    };
    auto jac = [&](const double* x, double* out) {
        check_cancel();
        batch_jac(setup, k.data(), lab.data(), idx.size(), x, slots, basis,
                  lo.data(), hi.data(), out, r0.data(), route);
    };
    LeastSquaresOptions options;
    options.jacobian_f_order = true;
    std::vector<std::vector<double>> seen;
    LeastSquaresResult best;
    for (std::size_t i = 0; i <= starts.size(); ++i) {
        const auto& start = i == 0 ? setup.defaults() : starts[i - 1];
        if (start.empty()) continue;
        if (start.size() != setup.params().size())
            throw std::invalid_argument("start length does not match params()");
        std::vector<double> x;
        for (std::size_t j = 0; j < slots.size(); ++j)
            x.push_back(std::clamp(start[slots[j]], lo[j], hi[j]));
        if (std::find(seen.begin(), seen.end(), x) != seen.end()) continue;
        seen.push_back(x);
        auto fit = bounded_least_squares_trf(idx.size(), slots.size(), x.data(), lo.data(),
                                             hi.data(), fun, jac, options);
        if (seen.size() == 1 || fit.cost < best.cost) best = std::move(fit);
    }
    StageValues out{stage.name, setup.defaults(), setup.defaults()};
    for (std::size_t j = 0; j < slots.size(); ++j) {
        out.values[slots[j]] = setup.round_value(stage.params[j], best.x[j]);
        out.unrounded[slots[j]] = best.x[j];
    }
    return out;
}

void stage_de_all(const CalibRoute& setup, const double* K, const double* tlab,
                  std::size_t rows, const std::vector<double>& values, RouteBasis basis,
                  double* out, RouteWorkspace& workspace) {
    setup.stage_de(K, tlab, rows, nullptr, 0, values.data(), basis, out, workspace);
}

void nan_to_num_matrix(const double* src, std::size_t count, std::vector<double>& out) {
    out.resize(count);
    for (std::size_t i = 0; i < count; ++i) out[i] = nan_to_num(src[i]);
}

// Runs fn(index, slot) for index in [0, count) over up to `threads` threads;
// slot is the worker's own 0..nthreads-1 index. Rethrows the first exception.
void parallel_tasks(std::size_t count, std::size_t threads,
                    const std::function<void(std::size_t, std::size_t)>& fn) {
    if (count == 0) return;
    std::size_t nthreads = threads < 1 ? 1 : threads;
    nthreads = std::min(nthreads, count);
    if (nthreads == 1) {
        for (std::size_t i = 0; i < count; ++i) fn(i, 0);
        return;
    }
    std::atomic<std::size_t> next{0};
    std::exception_ptr error;
    std::mutex mutex;
    std::vector<std::thread> pool;
    pool.reserve(nthreads);
    for (std::size_t slot = 0; slot < nthreads; ++slot) {
        pool.emplace_back([&, slot]() {
            try {
                for (;;) {
                    const std::size_t i = next.fetch_add(1, std::memory_order_relaxed);
                    if (i >= count) break;
                    fn(i, slot);
                }
            } catch (...) {
                next.store(count);
                std::lock_guard<std::mutex> lock(mutex);
                if (!error) error = std::current_exception();
            }
        });
    }
    for (std::thread& t : pool) t.join();
    if (error) std::rethrow_exception(error);
}

std::string format(const char* fmt, ...) __attribute__((format(printf, 1, 2)));
std::string format(const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    char stack[256];
    va_list copy;
    va_copy(copy, ap);
    const int need = std::vsnprintf(stack, sizeof stack, fmt, ap);
    va_end(ap);
    std::string out;
    if (need < static_cast<int>(sizeof stack)) {
        if (need > 0) out.assign(stack, static_cast<std::size_t>(need));
    } else {
        std::vector<char> buf(static_cast<std::size_t>(need) + 1);
        std::vsnprintf(buf.data(), buf.size(), fmt, copy);
        out.assign(buf.data(), static_cast<std::size_t>(need));
    }
    va_end(copy);
    return out;
}

}  // namespace

const std::string& patch_name(std::size_t patch) {
    // colorchecker_calibration.py:100-102 NAMES.
    static const std::vector<std::string> kNames = {
        "dark skin", "light skin", "blue sky", "foliage", "blue flower", "bluish green", "orange",
        "purplish blue", "moderate red", "purple", "yellow green", "orange yellow", "blue", "green", "red",
        "yellow", "magenta", "cyan", "white", "neutral 8", "neutral 6.5", "neutral 5", "neutral 3.5", "black"};
    if (patch >= kNames.size()) throw std::out_of_range("patch name index");
    return kNames[patch];
}

const std::vector<double>* find_stage_values(const StageValuesList& list, const std::string& name) {
    for (const StageValues& item : list) {
        if (item.name == name) return &item.values;
    }
    return nullptr;
}

std::vector<std::size_t> fit_set(const RouteStage& stage, const std::vector<char>& usable) {
    std::vector<std::size_t> idx;
    for (std::size_t p = 0; p < usable.size(); ++p) {
        if (!usable[p]) continue;
        if (stage.fit == "greys") {
            if (!stage.patches.empty()) {
                if (std::find(stage.patches.begin(), stage.patches.end(), p) ==
                    stage.patches.end()) {
                    continue;
                }
            } else if (!(p >= static_cast<std::size_t>(kGreysFirst) &&
                         p < static_cast<std::size_t>(kGreysFirst + 6))) {
                continue;
            }
        }
        idx.push_back(p);
    }
    return idx;
}

std::string greys_usable_text(const RouteStage& stage, const std::vector<char>& usable) {
    const std::vector<std::size_t> fs = fit_set(stage, usable);
    if (fs.empty()) return "none";
    std::string out = "[";
    for (std::size_t i = 0; i < fs.size(); ++i) {
        if (i > 0) out += ", ";
        out += std::to_string(fs[i] + 1);
    }
    out += "]";
    return out;
}

bool needs_fold(const RouteStage& stage, std::size_t patch) {
    if (stage.name == "S0" || stage.fit == "none") return false;
    if (stage.fit == "greys") {
        const bool grey = patch >= static_cast<std::size_t>(kGreysFirst) &&
                          patch < static_cast<std::size_t>(kGreysFirst + 6);
        return grey;
    }
    return true;
}

StageValuesList fit_stages(const CalibRoute& setup, const double* K, const double* tlab,
                           std::size_t rows, const std::vector<char>& usable,
                           const StageValuesList* warm,
                           const std::vector<const RouteStage*>* stages,
                           const std::function<void(const RouteStage&, const std::vector<double>&)>& on_stage,
                           FitWorkspace& workspace,
                           const std::function<void()>& check_cancel,
                           const double* target_k) {
    if (check_cancel) check_cancel();
    StageValuesList out;
    out.push_back(StageValues{"S0", setup.defaults(), setup.defaults()});
    std::vector<std::vector<double>> done;
    const std::vector<RouteStage>& base = setup.stages();
    if (base.empty()) throw std::invalid_argument("route setup has no stages");
    if (on_stage) on_stage(base[0], out[0].values);
    std::vector<const RouteStage*> list;
    if (stages != nullptr) {
        list = *stages;
    } else {
        for (const RouteStage& st : base) list.push_back(&st);
    }
    for (const RouteStage* st : list) {
        if (st->name == "S0") continue;
        if (check_cancel) check_cancel();
        const std::vector<std::size_t> idx = fit_set(*st, usable);
        StageValues entry;
        entry.name = st->name;
        if (idx.empty()) {
            entry.values = setup.defaults();
            entry.unrounded = setup.defaults();
        } else {
            std::vector<std::vector<double>> starts = done;
            if (warm != nullptr && !warm->empty()) {
                const std::vector<double>* w = find_stage_values(*warm, st->name);
                if (w == nullptr) throw std::out_of_range("warm start for stage " + st->name);
                starts.push_back(*w);
            }
            entry = fit_stage_values(setup, K, tlab, rows, idx, *st, starts, workspace,
                                     check_cancel, target_k);
        }
        out.push_back(entry);
        done.push_back(out.back().values);
        if (on_stage) on_stage(*st, out.back().values);
    }
    return out;
}

StageValuesList fold_fit(const CalibRoute& setup, const double* K, const double* tlab,
                         std::size_t rows, const std::vector<char>& usable, std::size_t patch,
                         const std::vector<const RouteStage*>* stages,
                         FitWorkspace& workspace,
                         const std::function<void()>& check_cancel,
                         const double* target_k) {
    if (patch >= usable.size()) throw std::out_of_range("fold patch index");
    std::vector<char> us = usable;
    us[patch] = 0;
    return fit_stages(setup, K, tlab, rows, us, nullptr, stages, nullptr, workspace,
                      check_cancel, target_k);
}

const std::vector<double>* find_loo(const LooResult& result, const std::string& name) {
    for (std::size_t i = 0; i < result.names.size(); ++i) {
        if (result.names[i] == name) return &result.loo[i];
    }
    return nullptr;
}

LooResult loo_all(const CalibRoute& setup, const double* K, const double* tlab,
                  std::size_t rows, const std::vector<char>& usable,
                  const StageValuesList& full,
                  const std::vector<const RouteStage*>* stages,
                  const std::vector<char>* patches, std::size_t threads,
                  const std::function<void(std::size_t patch, std::size_t k, std::size_t n)>& on_fold,
                  const std::function<void()>& check_cancel,
                  const double* target_k) {
    if (patches != nullptr && patches->size() < usable.size()) {
        throw std::invalid_argument("patches mask is shorter than usable");
    }
    const std::vector<RouteStage>& base = setup.stages();
    std::vector<const RouteStage*> list;
    if (stages != nullptr) {
        list = *stages;
    } else {
        for (const RouteStage& st : base) list.push_back(&st);
    }
    std::vector<double> tl;
    nan_to_num_matrix(tlab, rows * 3, tl);

    LooResult out;
    out.names.resize(list.size());
    out.loo.assign(list.size(), std::vector<double>(rows, std::numeric_limits<double>::quiet_NaN()));
    std::vector<std::vector<double>> de_full(list.size(), std::vector<double>(rows, 0.0));
    RouteWorkspace route_ws;
    for (std::size_t j = 0; j < list.size(); ++j) {
        out.names[j] = list[j]->name;
        const std::vector<double>* values = find_stage_values(full, list[j]->name);
        if (values == nullptr) throw std::out_of_range("full fit for stage " + list[j]->name);
        stage_de_all(setup, K, tl.data(), rows, *values, basis_of(*list[j]), de_full[j].data(),
                     route_ws);
    }

    // colorchecker_calibration.py:314 ps: usable patches except N5, then patches.
    std::vector<std::size_t> ps;
    for (std::size_t p = 0; p < usable.size(); ++p) {
        if (!usable[p]) continue;
        if (p == static_cast<std::size_t>(kN5Patch)) continue;
        if (patches != nullptr && !(*patches)[p]) continue;
        ps.push_back(p);
    }
    std::vector<std::size_t> todo;
    for (std::size_t p : ps) {
        bool need = false;
        for (const RouteStage* st : list) {
            if (needs_fold(*st, p)) {
                need = true;
                break;
            }
        }
        if (need) todo.push_back(p);
    }

    std::vector<StageValuesList> folds(todo.size());
    if (!todo.empty()) {
        const std::size_t nthreads =
            std::min(std::max<std::size_t>(1, threads), todo.size());
        std::vector<FitWorkspace> workspaces(nthreads);
        parallel_tasks(todo.size(), nthreads,
                       [&](std::size_t i, std::size_t slot) {
                           folds[i] = fold_fit(setup, K, tlab, rows, usable, todo[i], stages,
                                               workspaces[slot], check_cancel, target_k);
                       });
    }
    if (on_fold) {
        for (std::size_t i = 0; i < todo.size(); ++i) on_fold(todo[i], i + 1, todo.size());
    }

    std::vector<std::ptrdiff_t> fold_of(rows, -1);
    for (std::size_t i = 0; i < todo.size(); ++i) fold_of[todo[i]] = static_cast<std::ptrdiff_t>(i);
    for (std::size_t p : ps) {
        for (std::size_t j = 0; j < list.size(); ++j) {
            if (needs_fold(*list[j], p)) {
                const StageValuesList& fold = folds[static_cast<std::size_t>(fold_of[p])];
                const std::vector<double>* values = find_stage_values(fold, list[j]->name);
                if (values == nullptr) throw std::out_of_range("fold fit for stage " + list[j]->name);
                double one = 0.0;
                setup.stage_de(K, tl.data(), rows, &p, 1, values->data(), basis_of(*list[j]), &one,
                               route_ws);
                out.loo[j][p] = one;
            } else {
                out.loo[j][p] = de_full[j][p];
            }
        }
    }
    return out;
}

LooResult run_folds(const CalibRoute& setup, const double* K, const double* tlab,
                    std::size_t rows, const std::vector<char>& usable,
                    const StageValuesList& full, const std::vector<char>* patches,
                    std::size_t threads,
                    const std::vector<const RouteStage*>* stages,
                    const double* target_k) {
    return loo_all(setup, K, tlab, rows, usable, full, stages, patches, threads, nullptr,
                   nullptr, target_k);
}

BlockStats block(const double* de, std::size_t n, const std::vector<char>& usable) {
    if (usable.size() < n) throw std::invalid_argument("usable is shorter than de");
    std::vector<char> u(n, 0);
    bool any = false;
    for (std::size_t i = 0; i < n; ++i) {
        if (usable[i] && std::isfinite(de[i])) {
            u[i] = 1;
            any = true;
        }
    }
    BlockStats out;
    if (!any) return out;
    // np.argmax(np.where(u, de, -1))
    std::vector<double> masked(n);
    for (std::size_t i = 0; i < n; ++i) masked[i] = u[i] ? de[i] : -1.0;
    const std::size_t j = np_argmax(masked.data(), n);
    double sum = 0.0;
    std::size_t count = 0;
    double sum_c = 0.0, sum_g = 0.0;
    std::size_t count_c = 0, count_g = 0;
    for (std::size_t i = 0; i < n; ++i) {
        if (!u[i]) continue;
        sum += de[i];
        ++count;
        if (i < static_cast<std::size_t>(kGreysFirst)) {
            sum_c += de[i];
            ++count_c;
        } else {
            sum_g += de[i];
            ++count_g;
        }
    }
    out.mean = sum / static_cast<double>(count);
    out.colours = count_c > 0 ? sum_c / static_cast<double>(count_c)
                              : std::numeric_limits<double>::quiet_NaN();
    out.greys = count_g > 0 ? sum_g / static_cast<double>(count_g)
                            : std::numeric_limits<double>::quiet_NaN();
    out.max = de[j];
    out.max_patch = static_cast<int>(j) + 1;
    return out;
}

std::vector<char> common_eval_set(const std::vector<char>& usable,
                                  const std::vector<const double*>& targets) {
    std::vector<char> c = usable;
    for (const double* T : targets) {
        if (T == nullptr) continue;
        for (std::size_t p = 0; p < c.size(); ++p) {
            const double* row = T + 3 * p;
            if (!(std::isfinite(row[0]) && std::isfinite(row[1]) && std::isfinite(row[2]))) {
                c[p] = 0;
            }
        }
    }
    return c;
}

std::pair<std::size_t, std::size_t> stage_dof(const RouteStage& stage,
                                              const std::vector<char>& usable) {
    const std::vector<std::size_t> fs = fit_set(stage, usable);
    bool holds_other = false;
    for (std::size_t p : fs) {
        if (p != static_cast<std::size_t>(kN5Patch)) {
            holds_other = true;
            break;
        }
    }
    const std::size_t per_patch = stage.objective == "density" ? 3 : 1;
    return {per_patch * (fs.size() - (holds_other ? 1 : 0)), stage.params.size()};
}

bool stage_eligible(const RouteStage& stage, const std::vector<char>& usable) {
    const std::pair<std::size_t, std::size_t> d = stage_dof(stage, usable);
    return d.second == 0 || d.first > d.second;
}

std::vector<std::string> at_limit_ids(const CalibRoute& setup, const RouteStage& stage,
                                      const std::vector<double>& values) {
    if (values.size() != setup.params().size()) {
        throw std::invalid_argument("stage values length does not match params()");
    }
    std::vector<std::string> out;
    for (const std::string& name : stage.params) {
        const RouteBound b = setup.bound(name);
        const double v = values[param_slot(setup, name)];
        const double a = v - b.min;
        const double c = b.max - v;
        const double m = (c < a) ? c : a;  // Python min(v - lo, hi - v)
        if (m <= b.step * 1.001) out.push_back(name);
    }
    return out;
}

std::size_t recommend(const std::vector<StageRow>& rows) {
    std::vector<std::size_t> eligible;
    for (std::size_t i = 0; i < rows.size(); ++i) {
        if (rows[i].eligible) eligible.push_back(i);
    }
    if (eligible.empty()) throw std::out_of_range("recommend: no eligible row");
    double best = rows[eligible[0]].loo_block.mean;
    for (std::size_t k = 1; k < eligible.size(); ++k) {
        const double v = rows[eligible[k]].loo_block.mean;
        if (v < best) best = v;
    }
    std::vector<std::size_t> ok;
    for (std::size_t i : eligible) {
        if (rows[i].loo_block.mean <= best + kLooMargin) ok.push_back(i);
    }
    std::size_t chosen = ok[0];
    for (std::size_t k = 1; k < ok.size(); ++k) {
        const StageRow& r = rows[ok[k]];
        const StageRow& b = rows[chosen];
        if (r.n_params < b.n_params ||
            (r.n_params == b.n_params && r.loo_block.mean < b.loo_block.mean)) {
            chosen = ok[k];
        }
    }
    return chosen;
}

AlternativesResult alternatives_pass_core(const CalibRoute& setup, const AlternativesProvider& provider,
                                          const LightCase& light_case, const double* T0,
                                          const double* Kfill, const double* tlab0,
                                          const std::vector<char>& usable, const StageRow& rec,
                                          const RouteStage& rec_stage, FitWorkspace& workspace,
                                          const std::function<void()>& check_cancel) {
    AlternativesResult out;
    const std::size_t rows = kRoutePatches;
    if (usable.size() != rows) throw std::invalid_argument("usable is not the 24-patch mask");
    if (!provider) return out;
    const std::vector<AlternativeLab> alts = provider(light_case, T0);
    const std::vector<std::string>& names = rec_stage.params;
    std::vector<double> tl0;
    nan_to_num_matrix(tlab0, rows * 3, tl0);
    // colorchecker_calibration.py:659 alternatives_pass: tl0 = nan_to_num of
    // the central target, its k columns for a density stage.
    std::vector<double> tk0;
    const double* tk0_ptr = nullptr;
    if (setup.density_route()) {
        RouteWorkspace tmp_ws;
        tk0.assign(rows * 3, std::numeric_limits<double>::quiet_NaN());
        setup.target_k(T0, tk0.data(), tmp_ws);
        for (double& v : tk0) v = nan_to_num(v);
        tk0_ptr = tk0.data();
    }
    std::map<std::vector<std::size_t>, std::vector<double>> base;
    std::vector<std::string> group_order;
    std::map<std::string, std::vector<std::size_t>> by_group;

    for (const AlternativeLab& a : alts) {
        AlternativeRow row;
        row.group = a.group;
        row.name = a.name;
        if (!a.has_target) {
            row.has_error = true;
            row.error = a.error.empty() ? "no target" : a.error;
            out.rows.push_back(std::move(row));
            continue;
        }
        if (a.tlab.size() != rows * 3) throw std::invalid_argument("alternative target shape");
        const double* tk = nullptr;
        if (setup.density_route()) {
            if (a.tk.size() != rows * 3) {
                throw std::invalid_argument("alternative target k shape");
            }
            tk = a.tk.data();
        }
        const std::vector<double>& tl = a.tlab;
        const auto finite_row = [](const double* r) {
            return std::isfinite(r[0]) && std::isfinite(r[1]) && std::isfinite(r[2]);
        };
        const auto finite_both = [&](std::size_t p) {
            if (!finite_row(tl.data() + 3 * p) || !finite_row(tlab0 + 3 * p)) return false;
            if (tk != nullptr) {
                if (tk0_ptr == nullptr || !finite_row(tk + 3 * p) ||
                    !finite_row(tk0_ptr + 3 * p)) {
                    return false;
                }
            }
            return true;
        };
        std::vector<std::size_t> ok_patches;
        std::vector<double> de;
        for (std::size_t p = 0; p < rows; ++p) {
            const double* trow = tl.data() + 3 * p;
            const double* crow = tlab0 + 3 * p;
            if (!finite_both(p)) continue;
            ok_patches.push_back(p);
            de.push_back(delta_e_2000(trow, crow));
        }
        if (ok_patches.empty()) {
            row.has_error = true;
            row.error = "no patch has a target in both";
            out.rows.push_back(std::move(row));
            continue;
        }
        const std::size_t j = np_argmax(de.data(), de.size());
        row.has_target = true;
        row.target_max_de2000 = de[j];
        row.target_patch = static_cast<int>(ok_patches[j]) + 1;
        if (!names.empty()) {
            std::vector<char> mask(rows, 0);
            for (std::size_t p = 0; p < rows; ++p) {
                if (usable[p] && finite_both(p)) mask[p] = 1;
            }
            const std::vector<std::size_t> idx = fit_set(rec_stage, mask);
            if (idx.empty()) {
                row.has_error = true;
                row.error = "no usable patch of the recommended stage has a target in both";
                out.rows.push_back(std::move(row));
                continue;
            }
            auto found = base.find(idx);
            if (found == base.end()) {
                if (check_cancel) check_cancel();
                auto b0 = fit_stage_values(setup, Kfill, tl0.data(), rows, idx, rec_stage,
                                            {rec.values}, workspace, check_cancel, tk0_ptr);
                found = base.emplace(idx, std::move(b0.values)).first;
            }
            const std::vector<double>& baseline = found->second;
            if (check_cancel) check_cancel();
            auto vals = fit_stage_values(setup, Kfill, tl.data(), rows, idx, rec_stage,
                                            {rec.values}, workspace, check_cancel, tk);
            row.has_fit = true;
            row.n_patches = idx.size();
            row.values.resize(names.size());
            row.baseline.resize(names.size());
            row.shift.resize(names.size());
            for (std::size_t k = 0; k < names.size(); ++k) {
                const std::size_t slot = param_slot(setup, names[k]);
                row.values[k] = vals.values[slot];
                row.baseline[k] = baseline[slot];
                row.shift[k] = py_round9(vals.values[slot] - baseline[slot]);
            }
            if (by_group.find(a.group) == by_group.end()) group_order.push_back(a.group);
            by_group[a.group].push_back(out.rows.size());
        }
        out.rows.push_back(std::move(row));
    }

    for (const std::string& group : group_order) {
        for (std::size_t k = 0; k < names.size(); ++k) {
            const std::string& name = names[k];
            const std::vector<std::size_t>& grows = by_group[group];
            std::vector<double> v;
            v.reserve(2 * grows.size());
            for (std::size_t gi : grows) v.push_back(out.rows[gi].baseline[k]);
            for (std::size_t gi : grows) v.push_back(out.rows[gi].values[k]);
            const double spread = py_max(v) - py_min(v);
            const double lim = bracket_limit(setup, name);
            if (spread > lim) {
                const std::string label = setup.control(name).label;
                FlagRow flag;
                flag.flag = "BRACKET_SPREAD";
                flag.where = label + " (" + name + "), " + group;
                flag.detail = format("spread %.3f over the %s alternatives (limit %.4g)", spread,
                                     group.c_str(), lim);
                out.flag_rows.push_back(std::move(flag));
            }
        }
    }
    return out;
}

AlternativesResult alternatives_pass(const CalibRoute& setup, const ChartModel& model,
                                     const LightCase& light_case, const double* T0,
                                     const double* Kfill, const double* tlab0,
                                     const std::vector<char>& usable,
                                     const StageRow& rec, const RouteStage& rec_stage,
                                     FitWorkspace& workspace,
                                     const std::function<void()>& check_cancel) {
    const double n5 = T0[kN5Patch * 3 + 1] * setup.dmax();
    AlternativesProvider provider = [&](const LightCase& lc, const double* t0) {
        (void)t0;
        std::vector<AlternativeLab> out;
        const std::vector<AlternativeResult> alts =
            chart_alternatives(model, model.pack(), lc, n5);
        RouteWorkspace route_ws;
        for (const AlternativeResult& a : alts) {
            AlternativeLab row;
            row.group = a.group;
            row.name = a.name;
            if (!a.has_target) {
                row.has_target = false;
                row.error = a.error;
            } else {
                if (a.T.size() != kRoutePatches * 3) throw std::invalid_argument("alternative target shape");
                row.has_target = true;
                row.tlab.assign(kRoutePatches * 3, std::numeric_limits<double>::quiet_NaN());
                setup.target_lab(a.T.data(), row.tlab.data(), route_ws);
                if (setup.density_route()) {
                    row.tk.assign(kRoutePatches * 3, std::numeric_limits<double>::quiet_NaN());
                    setup.target_k(a.T.data(), row.tk.data(), route_ws);
                }
            }
            out.push_back(std::move(row));
        }
        return out;
    };
    return alternatives_pass_core(setup, provider, light_case, T0, Kfill, tlab0, usable, rec,
                                  rec_stage, workspace, check_cancel);
}

CalibrationStagesResult calibration_pass_core(const CalibRoute& setup, const LightCase& central_case,
                                              std::size_t central_index,
                                              const AlternativesProvider& provider,
                                              const double* K, const double* Kfill,
                                              const std::vector<char>& usable, const double* tlab0,
                                              const std::vector<ScenarioTarget>& scenarios,
                                              std::size_t threads,
                                              const ProgressCallback& on_progress,
                                              const RecommendedFlagsHook& on_recommended,
                                              const SayCallback& on_say,
                                              const std::function<void()>& check_cancel,
                                              const CalibRoute* before) {
    const std::size_t rows = kRoutePatches;
    if (usable.size() != rows) throw std::invalid_argument("usable is not the 24-patch mask");
    const std::size_t central = central_index;
    if (central >= scenarios.size()) throw std::invalid_argument("central scenario missing");
    if (!scenarios[central].has_target || scenarios[central].T.size() != rows * 3) {
        throw std::invalid_argument("central scenario has no target");
    }
    const std::vector<RouteStage>& stage_table = setup.stages();
    if (stage_table.empty()) throw std::invalid_argument("route setup has no stages");

    CalibrationStagesResult result;
    FitWorkspace main_ws;
    RouteWorkspace route_ws;
    // colorchecker_calibration.py:1245 tlab0 = setup.target_lab(T0): the
    // greys method's target k after node 3 travels beside the Lab target.
    std::vector<double> tk0;
    const double* tk_ptr = nullptr;
    if (setup.density_route()) {
        tk0.assign(rows * 3, std::numeric_limits<double>::quiet_NaN());
        setup.target_k(scenarios[central].T.data(), tk0.data(), route_ws);
        tk_ptr = tk0.data();
    }

    if (on_progress) on_progress(4, 7, "Fitting the stages", true);
    std::function<void(const RouteStage&, const std::vector<double>&)> on_stage;
    if (on_say) {
        on_stage = [&](const RouteStage& st, const std::vector<double>& vals) {
            std::vector<double> tl_line;
            nan_to_num_matrix(tlab0, rows * 3, tl_line);
            std::vector<double> d(rows, 0.0);
            RouteWorkspace ws_line;
            const CalibRoute& route = before != nullptr && st.fit == "none" ? *before : setup;
            route.stage_de(Kfill, tl_line.data(), rows, nullptr, 0, vals.data(),
                           basis_of(st), d.data(), ws_line);
            double sum = 0.0;
            std::size_t count = 0;
            for (std::size_t p = 0; p < rows; ++p) {
                if (!usable[p]) continue;
                sum += d[p];
                ++count;
            }
            const double mean = count > 0 ? sum / static_cast<double>(count)
                                          : std::numeric_limits<double>::quiet_NaN();
            on_say(format("  %s %s: mean dE %.2f", st.name.c_str(),
                          setup.stage_desc(st).c_str(), mean));
        };
    }
    result.sols = fit_stages(setup, Kfill, tlab0, rows, usable, nullptr, nullptr, on_stage,
                             main_ws, check_cancel, tk_ptr);

    if (on_progress) on_progress(5, 7, "Leave-one-out refits", true);
    const auto on_fold = [&](std::size_t patch, std::size_t k, std::size_t n) {
        if (!on_progress) return;
        on_progress(static_cast<int>(k), static_cast<int>(n),
                    format("patch %d %s", static_cast<int>(patch) + 1,
                           patch_name(patch).c_str()),
                    false);
    };
    result.loos = loo_all(setup, Kfill, tlab0, rows, usable, result.sols, nullptr, nullptr,
                          threads, on_fold, check_cancel, tk_ptr);

    // S0 has no fold: its held-out dE is its own dE, through its own route.
    if (before != nullptr) {
        std::vector<double> tl_before;
        nan_to_num_matrix(tlab0, rows * 3, tl_before);
        for (const RouteStage& st : stage_table) {
            if (st.fit != "none") continue;
            std::vector<double> de(rows, 0.0);
            stage_de_all(*before, Kfill, tl_before.data(), rows, setup.defaults(), basis_of(st),
                         de.data(), route_ws);
            for (std::size_t i = 0; i < result.loos.names.size(); ++i) {
                if (result.loos.names[i] != st.name) continue;
                for (std::size_t p = 0; p < rows; ++p) {
                    double& v = result.loos.loo[i][p];
                    if (std::isfinite(v)) v = de[p];
                }
            }
        }
    }

    // analysis_main:1238-1250 stage rows.
    std::vector<double> tl0;
    nan_to_num_matrix(tlab0, rows * 3, tl0);
    for (const RouteStage& st : stage_table) {
        const std::vector<double>* v = find_stage_values(result.sols, st.name);
        if (v == nullptr) throw std::out_of_range("solutions for stage " + st.name);
        const std::vector<double>* loo = find_loo(result.loos, st.name);
        if (loo == nullptr) throw std::out_of_range("loo for stage " + st.name);
        StageRow row;
        row.name = st.name;
        row.n_params = st.params.size();
        row.basis = st.basis;
        row.eligible = stage_eligible(st, usable);
        row.at_limit = at_limit_ids(setup, st, *v);
        row.values = *v;
        std::vector<double> de(rows, 0.0);
        stage_de_all(before != nullptr && st.fit == "none" ? *before : setup, Kfill, tl0.data(), rows, *v,
                     basis_of(st), de.data(), route_ws);
        row.de.resize(rows);
        for (std::size_t p = 0; p < rows; ++p) {
            const double* arow = tlab0 + 3 * p;
            const double* krow = K + 3 * p;
            const bool ok = std::isfinite(arow[0]) && std::isfinite(arow[1]) &&
                            std::isfinite(arow[2]) && std::isfinite(krow[0]) &&
                            std::isfinite(krow[1]) && std::isfinite(krow[2]);
            row.de[p] = ok ? de[p] : std::numeric_limits<double>::quiet_NaN();
        }
        row.loo = *loo;
        row.in_block = block(row.de.data(), rows, usable);
        row.loo_block = block(row.loo.data(), rows, usable);
        result.stages.push_back(std::move(row));
    }

    // analysis_main:1252-1256 UNDERDETERMINED flags.
    for (std::size_t i = 0; i < stage_table.size(); ++i) {
        if (result.stages[i].eligible) continue;
        const std::pair<std::size_t, std::size_t> d = stage_dof(stage_table[i], usable);
        FlagRow flag;
        flag.flag = "UNDERDETERMINED";
        flag.where = stage_table[i].name;
        flag.detail = format("%d residuals per fold <= %d parameters; shown, not eligible for the recommendation",
                             static_cast<int>(d.first), static_cast<int>(d.second));
        result.flags.push_back(std::move(flag));
    }

    // analysis_main:1278: the greys method always recommends its last stage G1.
    result.recommended =
        setup.density_route() ? result.stages.size() - 1 : recommend(result.stages);
    const StageRow& rec = result.stages[result.recommended];
    const RouteStage& rec_stage = stage_table[result.recommended];
    AlternativesResult alts = alternatives_pass_core(setup, provider, central_case,
                                                     scenarios[central].T.data(), Kfill, tlab0,
                                                     usable, rec, rec_stage, main_ws,
                                                     check_cancel);
    result.alternatives = std::move(alts.rows);
    const std::vector<FlagRow> alt_flags = std::move(alts.flag_rows);

    // analysis_main:1262-1297 light scenarios.
    std::vector<const double*> target_ptrs;
    target_ptrs.reserve(scenarios.size());
    for (const ScenarioTarget& sc : scenarios) {
        if (sc.has_target && sc.T.size() != rows * 3) {
            throw std::invalid_argument("scenario target shape");
        }
        target_ptrs.push_back(sc.has_target ? sc.T.data() : nullptr);
    }
    const std::vector<char> common = common_eval_set(usable, target_ptrs);
    std::size_t common_count = 0;
    std::size_t common_greys = 0;
    for (std::size_t p = 0; p < rows; ++p) {
        if (!common[p]) continue;
        ++common_count;
        if (p >= static_cast<std::size_t>(kGreysFirst) &&
            p < static_cast<std::size_t>(kGreysFirst + 6)) {
            ++common_greys;
        }
    }
    const bool common_ok = common_count >= static_cast<std::size_t>(kMinUsable) && common_greys >= 3;
    std::size_t central_usable = 0;
    for (std::size_t p = 0; p < rows; ++p) {
        if (usable[p]) ++central_usable;
    }

    struct Pre {
        std::vector<char> us;
        std::vector<double> tlab;
        std::vector<double> tk;
    };
    std::vector<Pre> pre(scenarios.size());
    std::vector<std::size_t> todo;
    for (std::size_t c = 0; c < scenarios.size(); ++c) {
        if (!scenarios[c].has_target || c == central) continue;
        todo.push_back(c);
        const ScenarioTarget& sc = scenarios[c];
        pre[c].us.resize(rows);
        for (std::size_t p = 0; p < rows; ++p) {
            const double* trow = sc.T.data() + 3 * p;
            const bool finite_row = std::isfinite(trow[0]) && std::isfinite(trow[1]) &&
                                    std::isfinite(trow[2]);
            pre[c].us[p] = (usable[p] && finite_row) ? 1 : 0;
        }
        pre[c].tlab.assign(rows * 3, std::numeric_limits<double>::quiet_NaN());
        setup.target_lab(sc.T.data(), pre[c].tlab.data(), route_ws);
        if (setup.density_route()) {
            pre[c].tk.assign(rows * 3, std::numeric_limits<double>::quiet_NaN());
            setup.target_k(sc.T.data(), pre[c].tk.data(), route_ws);
        }
    }
    if (on_progress) {
        on_progress(6, 7,
                    format("Light scenarios (%d refits besides the central case)",
                           static_cast<int>(todo.size())),
                    true);
    }
    std::vector<StageValuesList> fits(scenarios.size());
    if (!todo.empty()) {
        const std::size_t nthreads = std::min(std::max<std::size_t>(1, threads), todo.size());
        std::vector<FitWorkspace> workspaces(nthreads);
        parallel_tasks(todo.size(), nthreads, [&](std::size_t i, std::size_t slot) {
            const std::size_t c = todo[i];
            fits[c] = fit_stages(setup, Kfill, pre[c].tlab.data(), rows, pre[c].us,
                                 &result.sols, nullptr, nullptr, workspaces[slot], check_cancel,
                                 setup.density_route() ? pre[c].tk.data() : nullptr);
        });
    }
    if (on_progress) {
        for (std::size_t i = 0; i < todo.size(); ++i) {
            on_progress(static_cast<int>(i + 1), static_cast<int>(todo.size()),
                        case_label(scenarios[todo[i]].light_case), false);
        }
    }

    std::vector<const StageValuesList*> bracket_vals(scenarios.size(), nullptr);
    std::vector<std::vector<double>> in_means(stage_table.size() > 1 ? stage_table.size() - 1
                                                                     : 0);
    for (std::size_t c = 0; c < scenarios.size(); ++c) {
        const ScenarioTarget& sc = scenarios[c];
        const std::string label = case_label(sc.light_case);
        if (!sc.has_target) {
            CaseNote note;
            note.label = label;
            note.has_error = true;
            note.error = sc.error;
            result.cases.push_back(note);
            result.incomplete.push_back(label + ": " + sc.error);
            continue;
        }
        const StageValuesList* vals_c;
        const std::vector<char>* us;
        const double* tl;
        if (c == central) {
            vals_c = &result.sols;
            us = &usable;
            tl = tlab0;
        } else {
            vals_c = &fits[c];
            us = &pre[c].us;
            tl = pre[c].tlab.data();
        }
        bracket_vals[c] = vals_c;
        std::vector<double> tl_nan;
        nan_to_num_matrix(tl, rows * 3, tl_nan);
        for (std::size_t si = 1; si < stage_table.size(); ++si) {
            const RouteStage& st = stage_table[si];
            const std::vector<double>* values = find_stage_values(*vals_c, st.name);
            if (values == nullptr) throw std::out_of_range("scenario fit for stage " + st.name);
            std::vector<double> d(rows, 0.0);
            stage_de_all(setup, Kfill, tl_nan.data(), rows, *values, basis_of(st), d.data(),
                         route_ws);
            double mean = std::numeric_limits<double>::quiet_NaN();
            if (common_ok) {
                double sum = 0.0;
                std::size_t count = 0;
                for (std::size_t p = 0; p < rows; ++p) {
                    if (!common[p]) continue;
                    sum += d[p];
                    ++count;
                }
                mean = sum / static_cast<double>(count);
            }
            in_means[si - 1].push_back(mean);
        }
        int us_count = 0;
        for (std::size_t p = 0; p < rows; ++p) {
            if ((*us)[p]) ++us_count;
        }
        CaseNote note;
        note.label = label;
        note.exposure = sc.s;
        note.usable = us_count;
        result.cases.push_back(note);
        if (static_cast<std::size_t>(us_count) != central_usable) {
            result.incomplete.push_back(format("%s: %d usable patches against %d in the central case",
                                               label.c_str(), us_count,
                                               static_cast<int>(central_usable)));
        }
    }
    if (!common_ok) {
        result.incomplete.push_back(format("common patch set too small: %d patches, %d greys",
                                           static_cast<int>(common_count),
                                           static_cast<int>(common_greys)));
    }
    if (!result.incomplete.empty()) {
        std::string joined;
        for (std::size_t i = 0; i < result.incomplete.size(); ++i) {
            if (i > 0) joined += "; ";
            joined += result.incomplete[i];
        }
        FlagRow flag;
        flag.flag = "SCENARIO_INCOMPLETE";
        flag.where = "light set";
        flag.detail = joined;
        result.flags.push_back(std::move(flag));
    }

    // analysis_main:1294-1297 bracket over the recommended stage.
    result.bracket.sliders.resize(setup.params().size());
    std::vector<std::size_t> bracket_cases;
    for (std::size_t c = 0; c < scenarios.size(); ++c) {
        if (bracket_vals[c] != nullptr) bracket_cases.push_back(c);
    }
    for (std::size_t pi = 0; pi < setup.params().size(); ++pi) {
        std::vector<double> arr;
        arr.reserve(bracket_cases.size());
        for (std::size_t c : bracket_cases) {
            const std::vector<double>* rv = find_stage_values(*bracket_vals[c], rec.name);
            if (rv == nullptr) throw std::out_of_range("bracket for stage " + rec.name);
            arr.push_back((*rv)[pi]);
        }
        if (arr.empty()) throw std::invalid_argument("no solved light case");
        const double lo = py_min(arr);
        const double hi = py_max(arr);
        result.bracket.sliders[pi] =
            BracketValue{rec.values[pi], lo, hi, hi - lo};
    }
    result.bracket.common_ok = common_ok;
    for (std::size_t p = 0; p < rows; ++p) {
        if (common[p]) result.bracket.common_set.push_back(static_cast<int>(p) + 1);
    }
    for (std::size_t si = 1; si < stage_table.size(); ++si) {
        StageScenarioMeans means;
        means.stage = stage_table[si].name;
        means.in_means = in_means[si - 1];
        if (common_ok && !means.in_means.empty()) {
            means.has_range = true;
            means.min = py_min(means.in_means);
            means.max = py_max(means.in_means);
        }
        result.bracket.in_means.push_back(std::move(means));
    }

    // analysis_main:1299-1308 flags on the recommended stage.
    for (const std::string& name : rec_stage.params) {
        const RouteBound b = setup.bound(name);
        const std::size_t pi = param_slot(setup, name);
        const double v = rec.values[pi];
        const double label = v - b.min;
        const double span = b.max - v;
        const double near = (span < label) ? span : label;
        const std::string control_label = setup.control(name).label;
        if (near <= b.step * 1.001) {
            FlagRow flag;
            flag.flag = "AT_LIMIT";
            flag.where = control_label + " (" + name + ")";
            flag.detail = "value " + py_float_repr(v) + " within one step (" +
                          py_float_repr(b.step) + ") of a bound [" + py_float_repr(b.min) + ", " +
                          py_float_repr(b.max) + "]";
            result.flags.push_back(std::move(flag));
        }
        const double lim = bracket_limit(setup, name);
        const double spread = result.bracket.sliders[pi].spread;
        if (spread > lim) {
            FlagRow flag;
            flag.flag = "BRACKET_SPREAD";
            flag.where = control_label + " (" + name + ")";
            flag.detail = format("spread %.3f over %d light cases (limit %.4g)", spread,
                                 static_cast<int>(bracket_cases.size()), lim);
            result.flags.push_back(std::move(flag));
        }
    }
    for (const FlagRow& flag : alt_flags) result.flags.push_back(flag);
    if (on_recommended) on_recommended(rec, rec_stage, result.flags);
    if (rec.name == "S0") {
        // analysis_main:1311-1312.
        result.flags.push_back(FlagRow{"NO_SUPPORTED_IMPROVEMENT", "S0",
                                       "no supported improvement over the defaults on this chart"});
    }
    if (rec.loo_block.mean > kLooGapRatio * rec.in_block.mean) {
        // analysis_main:1313-1315.
        FlagRow flag;
        flag.flag = "LOO_GAP";
        flag.where = rec.name;
        flag.detail = format("held-out mean %.2f > %.1f x in-sample mean %.2f",
                             rec.loo_block.mean, kLooGapRatio, rec.in_block.mean);
        result.flags.push_back(std::move(flag));
    }

    result.scenario_solutions.resize(scenarios.size());
    result.scenario_solved.assign(scenarios.size(), 0);
    for (std::size_t c = 0; c < scenarios.size(); ++c) {
        if (bracket_vals[c] == nullptr) continue;
        result.scenario_solved[c] = 1;
        result.scenario_solutions[c] = *bracket_vals[c];
    }
    return result;
}


CalibrationStagesResult calibration_pass(const CalibRoute& setup, const ChartModel& model,
                                         const double* K, const double* Kfill,
                                         const std::vector<char>& usable, const double* tlab0,
                                         const std::vector<ScenarioTarget>& scenarios,
                                         std::size_t threads,
                                         const ProgressCallback& on_progress,
                                         const RecommendedFlagsHook& on_recommended,
                                         const std::function<void()>& check_cancel,
                                         const CalibRoute* before) {
    const ModelPack& pack = model.pack();
    if (pack.central_index < 0) throw std::invalid_argument("model pack has no central case");
    const std::size_t central = static_cast<std::size_t>(pack.central_index);
    if (central >= pack.cases.size()) throw std::invalid_argument("pack has no central case");
    if (central >= scenarios.size()) throw std::invalid_argument("central scenario missing");
    if (!scenarios[central].has_target || scenarios[central].T.size() != kRoutePatches * 3) {
        throw std::invalid_argument("central scenario has no target");
    }
    const double n5 = scenarios[central].T[kN5Patch * 3 + 1] * setup.dmax();
    AlternativesProvider provider = [&](const LightCase& lc, const double* t0) {
        (void)t0;
        std::vector<AlternativeLab> out;
        const std::vector<AlternativeResult> alts =
            chart_alternatives(model, pack, lc, n5);
        RouteWorkspace route_ws;
        for (const AlternativeResult& a : alts) {
            AlternativeLab row;
            row.group = a.group;
            row.name = a.name;
            if (!a.has_target) {
                row.has_target = false;
                row.error = a.error;
            } else {
                if (a.T.size() != kRoutePatches * 3) throw std::invalid_argument("alternative target shape");
                row.has_target = true;
                row.tlab.assign(kRoutePatches * 3, std::numeric_limits<double>::quiet_NaN());
                setup.target_lab(a.T.data(), row.tlab.data(), route_ws);
                if (setup.density_route()) {
                    row.tk.assign(kRoutePatches * 3, std::numeric_limits<double>::quiet_NaN());
                    setup.target_k(a.T.data(), row.tk.data(), route_ws);
                }
            }
            out.push_back(std::move(row));
        }
        return out;
    };
    return calibration_pass_core(setup, pack.cases[central], central, provider, K, Kfill, usable,
                                 tlab0, scenarios, threads, on_progress, on_recommended,
                                 SayCallback(), check_cancel, before);
}

std::optional<double> shared_contrast(const RouteSetup& setup, const double* K,
                                      const double* T, const std::vector<char>& usable) {
    // route_c41.py:280 Setup.shared_contrast.
    const std::vector<RouteStage>& stage_table = setup.stages();
    if (stage_table.empty()) throw std::invalid_argument("route setup has no stages");
    const RouteStage& st = stage_table.back();
    const std::size_t rows = kRoutePatches;
    std::vector<char> ok(rows, 0);
    for (std::size_t p = 0; p < rows; ++p) {
        const double* r = T + 3 * p;
        ok[p] = (usable[p] && std::isfinite(r[0]) && std::isfinite(r[1]) && std::isfinite(r[2]))
                    ? 1
                    : 0;
    }
    const std::vector<std::size_t> idx = fit_set(st, ok);
    std::vector<double> target(3 * rows, std::numeric_limits<double>::quiet_NaN());
    {
        RouteWorkspace ws;
        setup.target_k(T, target.data(), ws);
    }
    // at = self.density_fit(K, self.target_lab(T), idx, st)
    FitWorkspace at_ws;
    const FitOneResult at = density_fit(setup, K, target.data(), rows, idx, st, at_ws);
    const RouteBound slope_bound = setup.bound("cRR");
    const double lo = slope_bound.min, hi = slope_bound.max, step = slope_bound.step;
    const std::vector<std::string>& params = setup.params();
    auto slot_of = [&](const std::string& name) -> std::size_t {
        for (std::size_t i = 0; i < params.size(); ++i) {
            if (params[i] == name) return i;
        }
        throw std::out_of_range("unknown parameter: " + name);
    };
    double at_min = std::numeric_limits<double>::infinity();
    for (const char* n : {"cRR", "cGG", "cBB"}) {
        const double v = at.values[slot_of(n)];
        if (v < at_min) at_min = v;
    }
    if (at_min > lo + step * 1.001) return std::nullopt;

    const RouteBound gamma_bound = setup.bound("gamma");
    // Gamma takes no more than one slope may: a factor of the slope's lower limit.
    const double g_step = gamma_bound.step;
    const double g_lo = std::max(gamma_bound.min, lo * setup.target_gamma());
    const std::size_t q = st.params.size();
    std::vector<std::size_t> slots;
    slots.reserve(q);
    for (const std::string& name : st.params) slots.push_back(slot_of(name));
    const std::vector<double>& defaults = setup.defaults();
    const std::size_t nidx = idx.size();
    const std::size_t m = 3 * nidx;
    std::vector<double> kk(m), tk(m);
    for (std::size_t r = 0; r < nidx; ++r) {
        for (int c = 0; c < 3; ++c) {
            kk[3 * r + static_cast<std::size_t>(c)] =
                K[3 * idx[r] + static_cast<std::size_t>(c)];
            tk[3 * r + static_cast<std::size_t>(c)] =
                target[3 * idx[r] + static_cast<std::size_t>(c)];
        }
    }
    const RouteBasis basis = basis_of(st);
    std::vector<double> x0(q);
    for (std::size_t j = 0; j < q; ++j) x0[j] = defaults[slots[j]];
    std::vector<double> inf_bounds(q, std::numeric_limits<double>::infinity());
    std::vector<double> neg_inf_bounds(q, -std::numeric_limits<double>::infinity());
    auto round6 = [](double x) {
        if (!std::isfinite(x)) return x;
        char buf[64];
        std::snprintf(buf, sizeof buf, "%.6f", x);
        return std::strtod(buf, nullptr);
    };
    double gamma = round6(setup.target_gamma() - g_step);
    while (gamma >= g_lo - 1e-9) {
        RouteWorkspace rws;
        std::vector<double> values(defaults.size());
        ResidualFunction fun = [&](const double* x, double* out) {
            values = defaults;
            for (std::size_t j = 0; j < q; ++j) values[slots[j]] = x[j];
            setup.chain_k_unclipped_at(kk.data(), nidx, values.data(), basis, gamma, out, rws);
            for (std::size_t i = 0; i < m; ++i) out[i] = (out[i] - tk[i]) * setup.dmax();
        };
        JacobianFunction jac = two_point_jacobian(m, q, fun, neg_inf_bounds.data(),
                                                  inf_bounds.data());
        LeastSquaresOptions options;
        options.xtol = 1e-12;
        options.ftol = 1e-12;
        options.gtol = 1e-12;
        options.jacobian_f_order = true;
        const LeastSquaresResult r =
            bounded_least_squares_trf(m, q, x0.data(), neg_inf_bounds.data(),
                                      inf_bounds.data(), fun, jac, options);
        double smin = r.x[0], smax = r.x[0];
        for (std::size_t j = 1; j < 3 && j < r.x.size(); ++j) {
            if (r.x[j] < smin) smin = r.x[j];
            if (r.x[j] > smax) smax = r.x[j];
        }
        if (smax > hi - 2 * step) return std::nullopt;
        // A cast beyond Gain R/G/B pulls the slopes: that is no contrast.
        for (std::size_t j = 3; j < q; ++j) {
            const RouteBound b = setup.bound(st.params[j]);
            if (!(b.min <= r.x[j] && r.x[j] <= b.max)) return std::nullopt;
        }
        if (smin >= lo + 2 * step) return gamma;
        gamma = round6(gamma - g_step);
    }
    return std::nullopt;
}

}  // namespace scancore
