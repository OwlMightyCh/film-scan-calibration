#include "Internal.hpp"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <limits>
#include <stdexcept>
#include <string>
#include <vector>

#include "scancore/measure.hpp"

namespace scancore {

namespace {
int trunc_to_int(double v) {
    if (!std::isfinite(v)) {
        throw MeasureError(MeasureError::Kind::InvalidArgument,
                           "cannot convert float value to integer");
    }
    return static_cast<int>(std::trunc(v));
}
}  // namespace

RoiSpec RoiSpec::fraction_of(double f) {
    RoiSpec spec;
    spec.kind = Kind::Fraction;
    spec.fraction = f;
    return spec;
}

RoiSpec RoiSpec::from_box(double x0, double y0, double x1, double y1) {
    RoiSpec spec;
    spec.kind = Kind::Box;
    spec.box = {x0, y0, x1, y1};
    return spec;
}

RoiSpec RoiSpec::from_box(const std::array<double, 4>& b) {
    return from_box(b[0], b[1], b[2], b[3]);
}

Box resolve_roi(int h, int w, const RoiSpec& roi) {
    if (roi.kind == RoiSpec::Kind::None || roi.kind == RoiSpec::Kind::Fraction) {
        const double f = roi.kind == RoiSpec::Kind::None ? 0.5 : roi.fraction;
        if (!(0.0 < f && f <= 1.0)) {
            throw MeasureError(MeasureError::Kind::InvalidArgument,
                               "ROI fraction must be in (0, 1], got " +
                                   measure_detail::py_float_repr(f));
        }
        const int mx = trunc_to_int(static_cast<double>(w) * (1.0 - f) / 2.0);
        const int my = trunc_to_int(static_cast<double>(h) * (1.0 - f) / 2.0);
        return Box{mx, my, w - mx, h - my};
    }
    int x0 = trunc_to_int(roi.box[0]);
    int y0 = trunc_to_int(roi.box[1]);
    int x1 = trunc_to_int(roi.box[2]);
    int y1 = trunc_to_int(roi.box[3]);
    if (x0 > x1) std::swap(x0, x1);
    if (y0 > y1) std::swap(y0, y1);
    x0 = std::min(std::max(0, x0), w);
    x1 = std::min(std::max(0, x1), w);
    y0 = std::min(std::max(0, y0), h);
    y1 = std::min(std::max(0, y1), h);
    if (x1 - x0 < 16 || y1 - y0 < 16) {
        throw MeasureError(MeasureError::Kind::InvalidArgument,
                           "ROI box too small after clamping to " + std::to_string(w) + "x" +
                               std::to_string(h) + ": (" + std::to_string(x0) + ", " +
                               std::to_string(y0) + ", " + std::to_string(x1) + ", " +
                               std::to_string(y1) + ")");
    }
    return Box{x0, y0, x1, y1};
}

MergedFramePlanes load_merged_frame(const MergedArrays& arrays, const RoiSpec& roi) {
    const RgbImage& image = arrays.image;
    MergedFramePlanes out;
    out.box = resolve_roi(image.height, image.width, roi);
    out.meta = arrays.meta;
    for (int c = 0; c < 3; ++c) {
        auto& plane = out.planes[static_cast<std::size_t>(c)];
        plane.reserve(static_cast<std::size_t>(out.box.y1 - out.box.y0) *
                      static_cast<std::size_t>(out.box.x1 - out.box.x0));
        for (int y = out.box.y0; y < out.box.y1; ++y) {
            for (int x = out.box.x0; x < out.box.x1; ++x) {
                const std::size_t idx =
                    (static_cast<std::size_t>(y) * image.width + x) * 3 + c;
                plane.push_back(static_cast<double>(image.rgb[idx]));
            }
        }
    }
    return out;
}

namespace measure_detail {

const std::vector<double>& gauss_kernel() {
    static const std::vector<double> kernel = [] {
        const double sigma = kHistSmoothSigma;
        const int radius = static_cast<int>(std::ceil(4.0 * sigma));
        std::vector<double> k(static_cast<std::size_t>(2 * radius + 1));
        for (int i = -radius; i <= radius; ++i) {
            const double x = static_cast<double>(i);
            const double ratio = x / sigma;
            k[static_cast<std::size_t>(i + radius)] = std::exp(-0.5 * (ratio * ratio));
        }
        const double sum = pairwise_sum(k.data(), k.size());
        for (double& v : k) v = v / sum;
        return k;
    }();
    return kernel;
}

std::vector<double> spread_histogram(const std::vector<double>& values,
                                     const std::vector<double>& edges) {
    std::vector<double> sorted = values;
    std::sort(sorted.begin(), sorted.end());
    std::vector<double> unique_values;
    std::vector<std::int64_t> counts;
    for (double v : sorted) {
        if (unique_values.empty() || v != unique_values.back()) {
            unique_values.push_back(v);
            counts.push_back(1);
        } else {
            counts.back() += 1;
        }
    }
    const std::size_t nbins = edges.size() - 1;
    if (unique_values.size() < 2) {
        std::vector<double> hist(nbins, 0.0);
        for (double v : values) {
            if (v < edges.front() || v > edges.back()) continue;
            std::size_t idx;
            if (v == edges.back()) {
                idx = nbins - 1;
            } else {
                idx = static_cast<std::size_t>(
                          std::upper_bound(edges.begin(), edges.end(), v) - edges.begin()) - 1;
            }
            hist[idx] += 1.0;
        }
        return hist;
    }
    const std::size_t m = unique_values.size();
    std::vector<double> b(m + 1);
    b[0] = unique_values[0] - (unique_values[1] - unique_values[0]) / 2.0;
    for (std::size_t i = 1; i < m; ++i) {
        b[i] = (unique_values[i - 1] + unique_values[i]) / 2.0;
    }
    b[m] = unique_values[m - 1] + (unique_values[m - 1] - unique_values[m - 2]) / 2.0;
    std::vector<double> cum(m + 1);
    cum[0] = 0.0;
    for (std::size_t i = 0; i < m; ++i) {
        cum[i + 1] = cum[i] + static_cast<double>(counts[i]);
    }
    std::vector<double> interp(edges.size());
    for (std::size_t i = 0; i < edges.size(); ++i) {
        interp[i] = np_interp(edges[i], b, cum);
    }
    std::vector<double> h(nbins);
    for (std::size_t i = 0; i < nbins; ++i) h[i] = interp[i + 1] - interp[i];
    const std::vector<double>& kernel = gauss_kernel();
    const std::size_t klen = kernel.size();
    const std::size_t offset = (klen - 1) / 2;
    std::vector<double> out(nbins, 0.0);
    for (std::size_t i = 0; i < nbins; ++i) {
        const std::size_t k = i + offset;
        std::size_t jmin = k >= klen - 1 ? k - (klen - 1) : 0;
        std::size_t jmax = std::min(nbins - 1, k);
        double sum = 0.0;
        for (std::size_t j = jmin; j <= jmax; ++j) {
            sum += h[j] * kernel[k - j];
        }
        out[i] = sum;
    }
    return out;
}

}  // namespace measure_detail

bool bimodality(const std::vector<double>& values, std::size_t max_sample) {
    using namespace measure_detail;
    std::vector<double> v;
    v.reserve(values.size());
    for (double x : values) {
        if (std::isfinite(x)) v.push_back(x);
    }
    if (v.size() < 100) return false;
    if (v.size() > max_sample) {
        const std::size_t step = v.size() / max_sample;
        std::vector<double> sub;
        for (std::size_t i = 0; i < v.size(); i += step) sub.push_back(v[i]);
        v = std::move(sub);
    }
    const double lo = np_percentile(v, 1.0);
    const double hi = np_percentile(v, 99.0);
    {
        std::vector<double> kept;
        kept.reserve(v.size());
        for (double x : v) {
            if (x >= lo && x <= hi) kept.push_back(x);
        }
        v = std::move(kept);
    }
    if (v.size() < 100 || np_std(v, 0) == 0.0) return false;
    double c1 = np_percentile(v, 25.0);
    double c2 = np_percentile(v, 75.0);
    std::vector<double> a, b;
    for (int iter = 0; iter < 30; ++iter) {
        const double mid = (c1 + c2) / 2.0;
        a.clear();
        b.clear();
        for (double x : v) {
            if (x <= mid) a.push_back(x); else b.push_back(x);
        }
        if (a.empty() || b.empty()) return false;
        const double n1 = np_mean(a);
        const double n2 = np_mean(b);
        if (n1 == c1 && n2 == c2) break;
        c1 = n1;
        c2 = n2;
    }
    const double mid = (c1 + c2) / 2.0;
    a.clear();
    b.clear();
    for (double x : v) {
        if (x <= mid) a.push_back(x); else b.push_back(x);
    }
    const double frac = static_cast<double>(std::min(a.size(), b.size())) /
                        static_cast<double>(v.size());
    auto variance = [](const std::vector<double>& values) {
        const double mean = np_mean(values);
        std::vector<double> sq(values.size());
        for (std::size_t i = 0; i < values.size(); ++i) {
            const double d = values[i] - mean;
            sq[i] = d * d;
        }
        return pairwise_sum(sq.data(), sq.size()) / static_cast<double>(values.size());
    };
    const double var_a = variance(a);
    const double var_b = variance(b);
    const double within = std::sqrt((var_a * static_cast<double>(a.size()) +
                                     var_b * static_cast<double>(b.size())) /
                                    static_cast<double>(v.size()));
    return frac > 0.05 && std::fabs(c2 - c1) > 3.5 * within;
}

RobustStats robust_stats(const std::vector<double>& values, const std::string& label) {
    using namespace measure_detail;
    std::vector<double> finite;
    finite.reserve(values.size());
    for (double v : values) {
        if (std::isfinite(v)) finite.push_back(v);
    }
    const int dropped = static_cast<int>(values.size() - finite.size());
    if (finite.size() < static_cast<std::size_t>(kMinPatchPixels)) {
        throw MeasureError(MeasureError::Kind::Fatal,
                           label + ": only " + std::to_string(finite.size()) +
                               " usable pixel(s) in the ROI (need at least " +
                               std::to_string(kMinPatchPixels) + "); enlarge the ROI");
    }
    double lo = 0.0, hi = 0.0;
    {
        std::vector<double> work = finite;
        lo = np_percentile_in_place(work, 1.0);
        hi = np_percentile_in_place(work, 99.0);
    }
    std::vector<double> core;
    core.reserve(finite.size());
    for (double v : finite) {
        if (v >= lo && v <= hi) core.push_back(v);
    }
    if (core.size() < 2) {
        throw MeasureError(MeasureError::Kind::Fatal,
                           label + ": ROI collapses to " + std::to_string(core.size()) +
                               " pixel(s) after trimming; enlarge the ROI");
    }
    RobustStats stats;
    stats.mean = np_mean(core);
    stats.std = np_std(core, 1);
    stats.n = static_cast<int>(core.size());
    stats.dropped = dropped;
    return stats;
}

HistVerdict hist_verdict(const std::array<std::vector<double>, 3>& planes) {
    using namespace measure_detail;
    HistVerdict out;
    std::array<std::vector<double>, 3> finite;
    std::array<int, 3> sizes{0, 0, 0};
    for (int c = 0; c < 3; ++c) {
        sizes[c] = static_cast<int>(planes[static_cast<std::size_t>(c)].size());
        for (double v : planes[static_cast<std::size_t>(c)]) {
            if (std::isfinite(v)) finite[static_cast<std::size_t>(c)].push_back(v);
        }
    }
    std::vector<std::string> short_parts;
    for (int c = 0; c < 3; ++c) {
        if (finite[static_cast<std::size_t>(c)].size() <
            static_cast<std::size_t>(kMinPatchPixels)) {
            short_parts.push_back(std::string(1, kChannels[c]) + " " +
                                  std::to_string(finite[static_cast<std::size_t>(c)].size()));
        }
    }
    if (!short_parts.empty()) {
        out.valid = false;
        out.colour = "crimson";
        std::string joined;
        for (std::size_t i = 0; i < short_parts.size(); ++i) {
            if (i) joined += ", ";
            joined += short_parts[i];
        }
        out.verdict = "INVALID ROI \xe2\x80\x94 too few usable (finite) pixels: " + joined +
                      "; need " + std::to_string(kMinPatchPixels) + " per channel";
        return out;
    }
    int dropped = 0;
    std::vector<std::string> flagged;
    for (int c = 0; c < 3; ++c) {
        dropped += sizes[c] - static_cast<int>(finite[static_cast<std::size_t>(c)].size());
        if (bimodality(finite[static_cast<std::size_t>(c)])) {
            flagged.emplace_back(1, kChannels[c]);
        }
    }
    std::string verdict;
    if (!flagged.empty()) {
        std::string joined;
        for (std::size_t i = 0; i < flagged.size(); ++i) {
            if (i) joined += ", ";
            joined += flagged[i];
        }
        verdict = "BIMODAL (" + joined +
                  ") \xe2\x80\x94 second population in ROI, reselect";
    } else {
        verdict = "unimodal \xe2\x80\x94 clean patch";
    }
    if (dropped) {
        verdict += " (" + std::to_string(dropped) + " non-finite pixel(s) ignored)";
    }
    out.valid = true;
    out.finite = std::move(finite);
    out.verdict = verdict;
    out.colour = flagged.empty() ? "green" : "crimson";
    return out;
}

LinearPlanes load_linear_planes(const MosaicArrays& arrays, const RoiSpec& roi) {
    using namespace measure_detail;
    const int h = arrays.height;
    const int w = arrays.width;
    Box box = resolve_roi(h, w, roi);
    LinearPlanes out;
    out.box = box;
    struct Part {
        double span;
        std::int64_t size;
    };
    std::map<char, std::vector<Part>> parts;
    for (std::size_t ci = 0; ci < arrays.desc.size(); ++ci) {
        const char letter = arrays.desc[ci];
        if (letter != 'R' && letter != 'G' && letter != 'B') continue;
        const double black = ci < arrays.black.size() ? arrays.black[ci] : 0.0;
        std::vector<double> values;
        for (int y = box.y0; y < box.y1; ++y) {
            for (int x = box.x0; x < box.x1; ++x) {
                const std::size_t idx = static_cast<std::size_t>(y) * w + x;
                if (arrays.colors[idx] == ci) {
                    values.push_back(static_cast<double>(arrays.image[idx]) - black);
                }
            }
        }
        auto& plane = out.planes[letter];
        plane.insert(plane.end(), values.begin(), values.end());
        parts[letter].push_back(
            {std::max(1.0, arrays.white - black), static_cast<std::int64_t>(values.size())});
    }
    for (const auto& entry : parts) {
        std::int64_t n = 0;
        double weighted = 0.0;
        double largest = 0.0;
        bool first = true;
        for (const Part& p : entry.second) {
            n += p.size;
            weighted += p.span * static_cast<double>(p.size);
            if (first || p.span > largest) largest = p.span;
            first = false;
        }
        out.spans[entry.first] = n > 0 ? weighted / static_cast<double>(n) : largest;
    }
    return out;
}

HistPlanes frame_hist_planes(const std::string& merged_arg, const RoiSpec& box,
                             MergedArrays* cache) {
    const FrameArg arg = parse_frame_arg(merged_arg);
    MergedArrays local;
    const MergedArrays* arrays = cache;
    if (!arrays) {
        local = read_merged_arrays(arg.path);
        arrays = &local;
    }
    const RgbImage& image = arrays->image;
    const Box b = resolve_roi(image.height, image.width, box);
    HistPlanes out;
    for (int c = 0; c < 3; ++c) {
        auto& plane = out[static_cast<std::size_t>(c)];
        plane.reserve(static_cast<std::size_t>(b.y1 - b.y0) *
                      static_cast<std::size_t>(b.x1 - b.x0));
        for (int y = b.y0; y < b.y1; ++y) {
            for (int x = b.x0; x < b.x1; ++x) {
                const std::size_t idx =
                    (static_cast<std::size_t>(y) * image.width + x) * 3 + c;
                plane.push_back(static_cast<double>(image.rgb[idx]));
            }
        }
    }
    return out;
}

HistPlanes frame_hist_planes_raw(const std::vector<std::string>& frame_args,
                                 const std::vector<const MosaicArrays*>& arrays,
                                 const RoiSpec& box) {
    if (frame_args.size() != 3 || arrays.size() != 3) {
        throw MeasureError(MeasureError::Kind::InvalidArgument,
                           "raw frame_hist_planes needs three frame arguments");
    }
    HistPlanes out;
    for (int c = 0; c < 3; ++c) {
        const FrameArg arg = parse_frame_arg(frame_args[static_cast<std::size_t>(c)]);
        (void)arg;
        const LinearPlanes planes =
            load_linear_planes(*arrays[static_cast<std::size_t>(c)], box);
        const auto it = planes.planes.find(kChannels[c]);
        if (it == planes.planes.end()) {
            throw MeasureError(MeasureError::Kind::Fatal,
                               std::string("missing channel ") + kChannels[c]);
        }
        out[static_cast<std::size_t>(c)] = it->second;
    }
    return out;
}

PreviewU8 roi_preview_grey(const RgbImage& image) {
    using namespace measure_detail;
    const int h = image.height;
    const int w = image.width;
    std::vector<double> grey(static_cast<std::size_t>(h) * w);
    for (std::size_t i = 0; i < grey.size(); ++i) {
        const double r = image.rgb[i * 3];
        const double g = image.rgb[i * 3 + 1];
        const double b = image.rgb[i * 3 + 2];
        grey[i] = ((r + g) + b) / 3.0;
    }
    const int step = kPreviewDownSample;
    const int sh = (h + step - 1) / step;
    const int sw = (w + step - 1) / step;
    std::vector<double> small;
    small.reserve(static_cast<std::size_t>(sh) * sw);
    for (int y = 0; y < h; y += step) {
        for (int x = 0; x < w; x += step) {
            small.push_back(grey[static_cast<std::size_t>(y) * w + x]);
        }
    }
    std::vector<double> positive;
    for (double v : small) {
        if (v > 0) positive.push_back(v);
    }
    double floor_value = 1e-9;
    if (!positive.empty()) {
        floor_value = std::max(1e-9, np_percentile(positive, 0.1));
    }
    std::vector<double> display(small.size());
    double lo = std::numeric_limits<double>::infinity();
    double hi = -std::numeric_limits<double>::infinity();
    bool has_nan = false;
    for (std::size_t i = 0; i < small.size(); ++i) {
        display[i] = std::log10(std::max(small[i], floor_value));
        if (std::isnan(display[i])) {
            has_nan = true;
        } else {
            if (display[i] < lo) lo = display[i];
            if (display[i] > hi) hi = display[i];
        }
    }
    if (has_nan) {
        lo = std::numeric_limits<double>::quiet_NaN();
        hi = lo;
    }
    PreviewU8 out;
    out.height = sh;
    out.width = sw;
    out.step = step;
    out.values.assign(display.size(), 0);
    for (std::size_t i = 0; i < display.size(); ++i) {
        double grey_value;
        if (hi > lo) {
            grey_value = std::nearbyint(((display[i] - lo) / (hi - lo)) * 255.0);
        } else {
            grey_value = 0.0;
        }
        if (std::isnan(grey_value) || grey_value <= 0.0) {
            out.values[i] = 0;
        } else if (grey_value >= 255.0) {
            out.values[i] = 255;
        } else {
            out.values[i] = static_cast<std::uint8_t>(grey_value);
        }
    }
    return out;
}

PreviewU8 roi_preview_rgb(const RgbImage& image) {
    using namespace measure_detail;
    const int h = image.height;
    const int w = image.width;
    const int step = kPreviewDownSample;
    const int sh = (h + step - 1) / step;
    const int sw = (w + step - 1) / step;
    std::vector<double> small;
    small.reserve(static_cast<std::size_t>(sh) * sw * 3);
    for (int y = 0; y < h; y += step) {
        for (int x = 0; x < w; x += step) {
            const std::size_t idx = (static_cast<std::size_t>(y) * w + x) * 3;
            for (int c = 0; c < 3; ++c) small.push_back(static_cast<double>(image.rgb[idx + c]));
        }
    }
    std::vector<double> positive;
    for (double v : small) {
        if (v > 0) positive.push_back(v);
    }
    double floor_value = 1e-9;
    if (!positive.empty()) {
        floor_value = std::max(1e-9, np_percentile(positive, 0.1));
    }
    std::vector<double> display(small.size());
    double lo = std::numeric_limits<double>::infinity();
    double hi = -std::numeric_limits<double>::infinity();
    bool has_nan = false;
    for (std::size_t i = 0; i < small.size(); ++i) {
        display[i] = std::log10(std::max(small[i], floor_value));
        if (std::isnan(display[i])) {
            has_nan = true;
        } else {
            if (display[i] < lo) lo = display[i];
            if (display[i] > hi) hi = display[i];
        }
    }
    if (has_nan) {
        lo = std::numeric_limits<double>::quiet_NaN();
        hi = lo;
    }
    PreviewU8 out;
    out.height = sh;
    out.width = sw;
    out.step = step;
    out.values.assign(display.size(), 0);
    for (std::size_t i = 0; i < display.size(); ++i) {
        double scaled;
        if (hi > lo) {
            scaled = std::nearbyint(((display[i] - lo) / (hi - lo)) * 255.0);
        } else {
            scaled = 0.0;
        }
        if (std::isnan(scaled) || scaled <= 0.0) {
            out.values[i] = 0;
        } else if (scaled >= 255.0) {
            out.values[i] = 255;
        } else {
            out.values[i] = static_cast<std::uint8_t>(scaled);
        }
    }
    return out;
}

JsonValue roi_measure(const RgbImage& image, const std::vector<double>& box) {
    using namespace measure_detail;
    auto invalid_result = [](const std::string& error, const std::vector<double>& raw_box) {
        JsonValue result;
        result.kind = JsonValue::Kind::Object;
        result.object["histograms"] = JsonValue();
        result.object["histograms"].kind = JsonValue::Kind::Object;
        JsonValue bins;
        bins.kind = JsonValue::Kind::Array;
        result.object["bins"] = std::move(bins);
        result.object["verdict"] = j_str(error);
        result.object["state"] = j_str("invalid");
        JsonValue box_json;
        box_json.kind = JsonValue::Kind::Array;
        for (double v : raw_box) box_json.array.push_back(j_int(static_cast<std::int64_t>(v)));
        result.object["box"] = std::move(box_json);
        return result;
    };
    Box b;
    try {
        if (box.size() != 4) {
            if (box.size() < 4) {
                throw MeasureError(MeasureError::Kind::InvalidArgument,
                                   "not enough values to unpack (expected 4, got " +
                                       std::to_string(box.size()) + ")");
            }
            throw MeasureError(MeasureError::Kind::InvalidArgument,
                               "too many values to unpack (expected 4)");
        }
        RoiSpec spec = RoiSpec::from_box(box[0], box[1], box[2], box[3]);
        b = resolve_roi(image.height, image.width, spec);
    } catch (const std::exception& e) {
        std::vector<double> raw;
        bool ok = true;
        for (double v : box) {
            try {
                raw.push_back(static_cast<double>(py_round_int(v)));
            } catch (...) {
                ok = false;
                break;
            }
        }
        if (!ok) raw.clear();
        return invalid_result(e.what(), raw);
    }
    HistPlanes planes;
    for (int c = 0; c < 3; ++c) {
        auto& plane = planes[static_cast<std::size_t>(c)];
        plane.reserve(static_cast<std::size_t>(b.y1 - b.y0) *
                      static_cast<std::size_t>(b.x1 - b.x0));
        for (int y = b.y0; y < b.y1; ++y) {
            for (int x = b.x0; x < b.x1; ++x) {
                const std::size_t idx =
                    (static_cast<std::size_t>(y) * image.width + x) * 3 + c;
                plane.push_back(static_cast<double>(image.rgb[idx]));
            }
        }
    }
    const HistVerdict verdict = hist_verdict(planes);
    std::string state;
    if (!verdict.valid) state = "invalid";
    else if (verdict.colour == "crimson") state = "bimodal";
    else state = "clean";
    JsonValue result;
    result.kind = JsonValue::Kind::Object;
    result.object["histograms"] = JsonValue();
    result.object["histograms"].kind = JsonValue::Kind::Object;
    result.object["bins"] = JsonValue();
    result.object["bins"].kind = JsonValue::Kind::Array;
    result.object["verdict"] = j_str(verdict.verdict);
    result.object["state"] = j_str(state);
    JsonValue box_json;
    box_json.kind = JsonValue::Kind::Array;
    for (int v : b.to_array()) box_json.array.push_back(j_int(v));
    result.object["box"] = std::move(box_json);
    if (!verdict.valid) return result;

    std::vector<double> stacked;
    stacked.reserve(verdict.finite[0].size() + verdict.finite[1].size() +
                    verdict.finite[2].size());
    for (int c = 0; c < 3; ++c) {
        stacked.insert(stacked.end(), verdict.finite[static_cast<std::size_t>(c)].begin(),
                       verdict.finite[static_cast<std::size_t>(c)].end());
    }
    const double lo = np_percentile(stacked, 0.5);
    const double hi = np_percentile(stacked, 99.5);
    std::vector<double> edges;
    if (hi > lo) {
        edges = np_linspace(lo, hi, 96);
    } else {
        edges = np_linspace(lo - 0.5, hi + 0.5, 96);
    }
    JsonValue bins_json;
    bins_json.kind = JsonValue::Kind::Array;
    for (double e : edges) bins_json.array.push_back(j_double(e));
    result.object["bins"] = std::move(bins_json);
    JsonValue histograms;
    histograms.kind = JsonValue::Kind::Object;
    for (int c = 0; c < 3; ++c) {
        const std::vector<double> hist =
            spread_histogram(verdict.finite[static_cast<std::size_t>(c)], edges);
        JsonValue arr;
        arr.kind = JsonValue::Kind::Array;
        for (double v : hist) {
            arr.array.push_back(j_double(py_round(v, 3)));
        }
        histograms.object[std::string(1, kChannels[c])] = std::move(arr);
    }
    result.object["histograms"] = std::move(histograms);
    return result;
}

PickInitial pick_roi_initial(const std::string& name,
                             const std::vector<std::string>& frame_args,
                             const std::optional<std::array<double, 4>>& prev_box) {
    if (frame_args.empty()) {
        throw MeasureError(MeasureError::Kind::InvalidArgument,
                           "pick_roi_initial needs at least one frame argument");
    }
    const FrameArg first = parse_frame_arg(frame_args[0]);
    PickInitial out;
    out.preview = load_preview(first.path);
    out.downsample = kPreviewDownSample;
    const int h = out.preview.raw_height;
    const int w = out.preview.raw_width;
    std::optional<Box> valid_prev;
    if (prev_box) {
        try {
            RoiSpec spec = RoiSpec::from_box(*prev_box);
            valid_prev = resolve_roi(h, w, spec);
        } catch (const std::exception& e) {
            out.message = "  " + name + ": previous ROI does not fit this frame (" + e.what() +
                          "); starting from the central 50%";
            valid_prev.reset();
        }
    }
    out.prev_box = valid_prev;
    out.initial_box = valid_prev ? *valid_prev : resolve_roi(h, w, RoiSpec::none());
    return out;
}

}  // namespace scancore
