#include "scancore/spectra.hpp"

#include <algorithm>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <stdexcept>

namespace scancore {
namespace {

std::string fmt(const char* format, ...) {
    char buf[1024];
    va_list ap;
    va_start(ap, format);
    std::vsnprintf(buf, sizeof buf, format, ap);
    va_end(ap);
    return std::string(buf);
}

// numpy pairwise summation (loops.c pairwise_sum_DOUBLE): blocks of 8 up to 128.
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

double interp_zero(double x, const double* xp, const double* fp, std::size_t n) {
    if (std::isnan(x)) return x;
    if (x < xp[0] || x > xp[n - 1]) return 0.0;
    if (x == xp[n - 1]) return fp[n - 1];
    std::size_t lo = 0, hi = n - 1;
    while (hi - lo > 1) {
        const std::size_t mid = (lo + hi) / 2;
        if (xp[mid] <= x) lo = mid;
        else hi = mid;
    }
    const double slope = (fp[hi] - fp[lo]) / (xp[hi] - xp[lo]);
    // numpy's compiled_interp evaluates slope*(x-xp) + fp with an FMA.
    return std::fma(slope, x - xp[lo], fp[lo]);
}

int layer_index(const std::string& layer) {
    if (layer == "cyan") return 0;
    if (layer == "magenta") return 1;
    if (layer == "yellow") return 2;
    throw std::runtime_error("unknown layer " + layer);
}

}  // namespace

std::string case_label(const LightCase& light_case) {
    return fmt("%s / %s / %g nm", light_case.reference.c_str(), light_case.light.c_str(), light_case.cut);
}

SensitivityBands sensitivity_bands(const ModelPack& pack, const std::string& light_name) {
    const auto spd_it = pack.spds.find(light_name);
    if (spd_it == pack.spds.end()) throw std::runtime_error("sensitivity_bands: unknown light " + light_name);
    const auto low_it = pack.light_low.find(light_name);
    const auto high_it = pack.light_high.find(light_name);
    if (low_it == pack.light_low.end() || high_it == pack.light_high.end()) {
        throw std::runtime_error("sensitivity_bands: pack has no extended light for " + light_name);
    }
    const std::vector<double>& spd = spd_it->second;
    const std::vector<double>& e_lo = low_it->second;   // 300..380
    const std::vector<double>& e_hi = high_it->second;  // 700..830
    const std::size_t wn = pack.wl.size();
    std::vector<double> lo(e_lo.size() - 1), hi(e_hi.size() - 1);
    const double lo_scale = e_lo.back() > 0.0 ? spd.front() / e_lo.back() : 1.0;
    const double hi_scale = e_hi.front() > 0.0 ? spd.back() / e_hi.front() : 1.0;
    for (std::size_t j = 0; j + 1 < e_lo.size(); ++j) lo[j] = e_lo[j] * lo_scale;
    for (std::size_t j = 1; j < e_hi.size(); ++j) hi[j - 1] = e_hi[j] * hi_scale;

    const auto prior_mode = pack.sens_modes.find("prior");
    const auto hold_mode = pack.sens_modes.find("hold");
    if (prior_mode == pack.sens_modes.end() || hold_mode == pack.sens_modes.end()) {
        throw std::runtime_error("sensitivity_bands: pack lacks prior or hold sensitivity");
    }
    const auto prior_info = pack.band_info.find("prior");

    SensitivityBands out;
    const char* kLayers[3] = {"cyan", "magenta", "yellow"};
    for (int i = 0; i < 3; ++i) {
        const std::string layer = kLayers[i];
        const auto tr = pack.traced.find(layer);
        if (tr == pack.traced.end()) throw std::runtime_error("sensitivity_bands: missing traced curve " + layer);
        const std::vector<double>& wm = tr->second.first;
        const std::vector<double>& vm = tr->second.second;
        const std::size_t tm = wm.size();
        // route_c41.py:561-565,575: each (interp * weight).sum() is numpy's
        // pairwise sum over the products.
        std::vector<double> prod(wn);
        for (std::size_t j = 0; j < wn; ++j) {
            prod[j] = interp_zero(pack.wl[j], wm.data(), vm.data(), tm) * spd[j];
        }
        const double b = pairwise_sum(prod.data(), wn);
        prod.assign(lo.size(), 0.0);
        for (std::size_t j = 0; j < lo.size(); ++j) {
            const double g = 300.0 + static_cast<double>(j);
            prod[j] = interp_zero(g, wm.data(), vm.data(), tm) * lo[j];
        }
        const double a = pairwise_sum(prod.data(), lo.size());
        prod.assign(hi.size(), 0.0);
        for (std::size_t j = 0; j < hi.size(); ++j) {
            const double g = 701.0 + static_cast<double>(j);
            prod[j] = interp_zero(g, wm.data(), vm.data(), tm) * hi[j];
        }
        const double c = pairwise_sum(prod.data(), hi.size());
        const double tot = a + b + c;
        out.below[layer] = tot > 0.0 ? a / tot : 0.0;
        out.above[layer] = tot > 0.0 ? c / tot : 0.0;
        if (prior_info == pack.band_info.end()) continue;
        const auto bi_it = prior_info->second.find(layer);
        if (bi_it == prior_info->second.end()) continue;
        const BandInfo& bi = bi_it->second;
        const double first = bi.first_traced_nm;
        // Boolean-masked products are a compact 1-D array in numpy, then summed.
        std::vector<double> h_hold_v, h_prior_v;
        for (std::size_t j = 0; j < wn; ++j) {
            if (pack.wl[j] < first) {
                h_hold_v.push_back(hold_mode->second[static_cast<std::size_t>(i) * wn + j] * spd[j]);
                h_prior_v.push_back(prior_mode->second[static_cast<std::size_t>(i) * wn + j] * spd[j]);
            }
        }
        const double h_hold = pairwise_sum(h_hold_v.data(), h_hold_v.size());
        const double h_prior = pairwise_sum(h_prior_v.data(), h_prior_v.size());
        UntracedBand band;
        band.first_traced_nm = first;
        band.held_share = tot + h_hold > 0.0 ? h_hold / (tot + h_hold) : 0.0;
        band.prior_share = tot + h_prior > 0.0 ? h_prior / (tot + h_prior) : 0.0;
        band.references = bi.references;
        band.ratio_median = bi.ratio_median;
        band.ratio_min = bi.ratio_min;
        band.ratio_max = bi.ratio_max;
        out.unmeasured[layer] = std::move(band);
    }
    return out;
}

// route_c41.py:529.
std::string band_text(const UntracedBand& band) {
    std::string t = fmt("380-%g nm untraced; filled with the median fall-off of %d C-41 stocks traced there "
                        "(at 380 nm %.3f of the first traced value; references %.3f-%.3f); the band carries "
                        "%.2f%% of the layer's exposure (flat hold %.2f%%)",
                        band.first_traced_nm, static_cast<int>(band.references.size()), band.ratio_median,
                        band.ratio_min, band.ratio_max, 100.0 * band.prior_share, 100.0 * band.held_share);
    if (std::find(band.references.begin(), band.references.end(), "Fujicolor100") != band.references.end()) {
        t += "; Fujicolor 100 is traced from 381 nm (its 380 nm value is its 381 nm value held 1 nm)";
    }
    t += "; the alternatives table gives the effect of the other fills on the target and the fitted controls";
    return t;
}

// route_c41.py:260 (detail texts at route_c41.py:265-267).
TargetFlags target_flags(const ChartModel& model, const ModelPack& pack, const LightCase& light_case,
                         double s0) {
    TargetFlags tf;
    tf.bands = sensitivity_bands(pack, light_case.light);
    const std::vector<std::string> reasons =
        model.reasons(pack_reference(pack, light_case.reference), pack_spd(pack, light_case.light),
                      light_case.cut, s0);
    for (std::size_t p = 0; p < reasons.size(); ++p) {
        if (reasons[p].empty()) continue;
        TargetFlag flag;
        flag.patch = static_cast<int>(p);
        flag.flag = reasons[p];
        if (reasons[p] == "OUTSIDE_SUPPORT") {
            flag.detail = "a layer's log exposure lies outside the sheet's support in the central case";
        } else if (reasons[p] == "OUTSIDE_CUBE") {
            flag.detail = fmt("the model's scanner density leaves the Status M cube domain [0, %.2f] D in the central case",
                              pack.dmax);
        } else if (reasons[p] == "NEGATIVE_AMOUNT") {
            flag.detail = "the model needs a negative dye amount in a layer at this exposure (signed toe amounts); no target";
        }
        tf.flags.push_back(std::move(flag));
    }
    return tf;
}

// route_c41.py:270 (group and name texts at route_c41.py:285-303).
std::vector<AlternativeSpec> alternative_specs(const ChartModel& model, const ModelPack& pack,
                                               const LightCase& light_case) {
    const std::size_t wn = pack.wl.size();
    std::vector<AlternativeSpec> specs;
    const auto prior_info = pack.band_info.find("prior");
    if (prior_info != pack.band_info.end() && !prior_info->second.empty()) {
        const char* modes[4] = {"zero", "fleet_min", "fleet_max", "hold"};
        const char* names[4] = {"zero", "references' lowest", "references' highest", "flat hold"};
        for (int i = 0; i < 4; ++i) {
            AlternativeSpec spec;
            spec.group = "untraced band";
            spec.name = names[i];
            const auto it = pack.sens_modes.find(modes[i]);
            if (it == pack.sens_modes.end()) {
                throw std::runtime_error(std::string("alternatives: pack lacks band mode ") + modes[i]);
            }
            spec.sens = it->second;
            specs.push_back(std::move(spec));
        }
    }
    for (const TailFill& t : pack.short_tails) {
        AlternativeSpec spec;
        spec.group = "short-wave tail";
        spec.name = fmt("%s below %g nm", t.layer.c_str(), t.edge);
        spec.sens = model.sens();
        const std::size_t row = static_cast<std::size_t>(layer_index(t.layer)) * wn;
        for (std::size_t j = 0; j < wn; ++j) {
            if (pack.wl[j] < t.edge) spec.sens[row + j] = t.fill[j];
        }
        specs.push_back(std::move(spec));
    }
    if (!pack.long_tails.empty()) {
        AlternativeSpec spec;
        spec.group = "long-wave tail";
        spec.name = "all layers above their last traced sample";
        spec.sens = model.sens();
        for (const TailFill& t : pack.long_tails) {
            const std::size_t row = static_cast<std::size_t>(layer_index(t.layer)) * wn;
            for (std::size_t j = 0; j < wn; ++j) {
                if (pack.wl[j] > t.edge) spec.sens[row + j] = t.fill[j];
            }
        }
        specs.push_back(std::move(spec));
    }
    if (light_case.cut <= pack.wl.front() && pack.has_light_below_contrib) {
        AlternativeSpec spec;
        spec.group = "below 380 nm";
        spec.name = "patch reflectance held at 380 nm";
        spec.sens = model.sens();
        const std::vector<double>& R = pack_reference(pack, light_case.reference);
        spec.has_extra = true;
        spec.extra.assign(24 * 3, 0.0);
        for (std::size_t p = 0; p < 24; ++p) {
            for (int l = 0; l < 3; ++l) {
                spec.extra[p * 3 + l] = R[p * wn + 0] * pack.light_below_contrib[l];
            }
        }
        specs.push_back(std::move(spec));
    }
    return specs;
}

std::vector<AlternativeResult> chart_alternatives(const ChartModel& model, const ModelPack& pack,
                                                  const LightCase& light_case, double n5_g_density) {
    const std::vector<AlternativeSpec> specs = alternative_specs(model, pack, light_case);
    const std::vector<double>& R = pack_reference(pack, light_case.reference);
    const std::vector<double>& S = pack_spd(pack, light_case.light);
    std::vector<AlternativeResult> out;
    out.reserve(specs.size());
    for (const AlternativeSpec& spec : specs) {
        const ChartModel::TargetResult r =
            model.target_with_sens(spec.sens, R, S, light_case.cut, n5_g_density,
                                   spec.has_extra ? &spec.extra : nullptr);
        AlternativeResult a;
        a.group = spec.group;
        a.name = spec.name;
        a.has_target = r.ok;
        a.T = r.T;
        a.s = r.s;
        a.error = r.error;
        out.push_back(std::move(a));
    }
    return out;
}

}  // namespace scancore
