#include "scancore/short.hpp"

#include "scancore/exr_write.hpp"

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#include <Accelerate/Accelerate.h>
#pragma clang diagnostic pop

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>
#include <stdexcept>
#include <utility>
#include <vector>

namespace scancore {
namespace {

int normalize_turns(int turns) {
    int t = turns % 4;
    if (t < 0) t += 4;
    return t;
}

int design_columns(int degree) { return (degree + 1) * (degree + 2) / 2; }

void append_stage(int& oh, int& ow, int& sy0, int& syy, int& syx, int& sx0, int& sxy,
                  int& sxx, int new_h, int new_w, int a0, int a1, int a2, int b0, int b1,
                  int b2) {
    // old_y = a0 + a1*oy + a2*ox, old_x = b0 + b1*oy + b2*ox; substitute the
    // previous affine map from (oy, ox) to source coordinates.
    const int nsy0 = sy0 + syy * a0 + syx * b0;
    const int nsyy = syy * a1 + syx * b1;
    const int nsyx = syy * a2 + syx * b2;
    const int nsx0 = sx0 + sxy * a0 + sxx * b0;
    const int nsxy = sxy * a1 + sxx * b1;
    const int nsxx = sxy * a2 + sxx * b2;
    sy0 = nsy0;
    syy = nsyy;
    syx = nsyx;
    sx0 = nsx0;
    sxy = nsxy;
    sxx = nsxx;
    oh = new_h;
    ow = new_w;
}

struct Transform {
    int oh = 0;
    int ow = 0;
    int sy0 = 0, syy = 0, syx = 0;
    int sx0 = 0, sxy = 0, sxx = 0;
};

void stage_flip_h(Transform& t) {
    const int iw = t.ow;
    append_stage(t.oh, t.ow, t.sy0, t.syy, t.syx, t.sx0, t.sxy, t.sxx, t.oh, t.ow, 0, 1, 0,
                 iw - 1, 0, -1);
}

void stage_rotate_180(Transform& t) {
    const int ih = t.oh;
    const int iw = t.ow;
    append_stage(t.oh, t.ow, t.sy0, t.syy, t.syx, t.sx0, t.sxy, t.sxx, ih, iw, ih - 1, -1, 0,
                 iw - 1, 0, -1);
}

void stage_rotate_cw90(Transform& t) {
    // new[oy][ox] = old[IH-1-ox][oy]; output is IW x IH.
    const int ih = t.oh;
    const int iw = t.ow;
    append_stage(t.oh, t.ow, t.sy0, t.syy, t.syx, t.sx0, t.sxy, t.sxx, iw, ih, ih - 1, 0, -1,
                 0, 1, 0);
}

void stage_rotate_cw270(Transform& t) {
    // new[oy][ox] = old[ox][IW-1-oy]; output is IW x IH.
    const int ih = t.oh;
    const int iw = t.ow;
    append_stage(t.oh, t.ow, t.sy0, t.syy, t.syx, t.sx0, t.sxy, t.sxx, iw, ih, 0, 0, 1,
                 iw - 1, -1, 0);
}

// Stages: the triplet merge's horizontal flip (always on), optional
// 180-degree rotation, then the orientation applied when a turn is needed
// (relative mirror flip then clockwise turns * 90).
Transform build_transform(int height, int width, const MergeOptions& options) {
    Transform t;
    t.oh = height;
    t.ow = width;
    t.sy0 = 0;
    t.syy = 1;
    t.syx = 0;
    t.sx0 = 0;
    t.sxy = 0;
    t.sxx = 1;
    stage_flip_h(t);
    if (options.rotate_180) stage_rotate_180(t);
    MergeOrientation o = options.orientation;
    o.turns = normalize_turns(o.turns);
    if (needs_turn(o, options.rotate_180)) {
        if (!o.mirror) stage_flip_h(t);
        switch (o.turns) {
            case 1: stage_rotate_cw90(t); break;
            case 2: stage_rotate_180(t); break;
            case 3: stage_rotate_cw270(t); break;
            default: break;
        }
    }
    return t;
}

// Byte-addressed sample load: a row stride can be odd, so the row start is
// not guaranteed to be 2-byte aligned.
std::uint16_t load_sample(const std::uint16_t* base, std::ptrdiff_t byte_offset) {
    std::uint16_t value;
    std::memcpy(&value, reinterpret_cast<const char*>(base) + byte_offset, sizeof value);
    return value;
}

int merge_pixels(const MergeSpec& spec, const Transform& t, const float* flat,
                 const float* anchor_gain, float* fout, std::uint16_t* hout) {
    if (spec.step != 4 && spec.step != 2) return 2;
    if (spec.height <= 0 || spec.width <= 0) return 0;
    const int step = spec.step;
    const int width = spec.width;
    const float r_bl = spec.bl[0];
    const float g_bl1 = spec.bl[1];
    const float g_bl2 = spec.bl[2];
    const float b_bl = spec.bl[3];
    const float r_den = spec.den[0];
    const float g_den = spec.den[1];
    const float b_den = spec.den[2];
    int bad = 0;
    for (int oy = 0; oy < t.oh; ++oy) {
        for (int ox = 0; ox < t.ow; ++ox) {
            const int y = t.sy0 + t.syy * oy + t.syx * ox;
            const int x = t.sx0 + t.sxy * oy + t.sxx * ox;
            const std::ptrdiff_t col =
                static_cast<std::ptrdiff_t>(step) * x * static_cast<std::ptrdiff_t>(2);
            const std::ptrdiff_t aoff = static_cast<std::ptrdiff_t>(y) * spec.r_stride + col;
            const std::ptrdiff_t goff = static_cast<std::ptrdiff_t>(y) * spec.g_stride + col;
            const std::ptrdiff_t boff = static_cast<std::ptrdiff_t>(y) * spec.b_stride + col;
            float rv = (static_cast<float>(load_sample(spec.r, aoff)) - r_bl) / r_den;
            float gv = (((static_cast<float>(load_sample(spec.g1, goff)) - g_bl1) / 2.0f +
                         (static_cast<float>(load_sample(spec.g2, goff)) - g_bl2) / 2.0f)) /
                       g_den;
            float bv = (static_cast<float>(load_sample(spec.b, boff)) - b_bl) / b_den;
            if (rv < 0.0f) rv = 0.0f;
            if (gv < 0.0f) gv = 0.0f;
            if (bv < 0.0f) bv = 0.0f;
            if (flat != nullptr) {
                const std::size_t fi =
                    (static_cast<std::size_t>(y) * width + x) * 3;
                rv *= flat[fi];
                gv *= flat[fi + 1];
                bv *= flat[fi + 2];
            }
            if (anchor_gain != nullptr) {
                rv *= anchor_gain[0];
                gv *= anchor_gain[1];
                bv *= anchor_gain[2];
            }
            const std::size_t oi =
                (static_cast<std::size_t>(oy) * t.ow + ox) * 3;
            if (fout != nullptr) {
                fout[oi] = rv;
                fout[oi + 1] = gv;
                fout[oi + 2] = bv;
            } else {
                const std::uint16_t hr = half_from_float(rv);
                const std::uint16_t hg = half_from_float(gv);
                const std::uint16_t hb = half_from_float(bv);
                hout[oi] = hr;
                hout[oi + 1] = hg;
                hout[oi + 2] = hb;
                if ((hr & 0x7c00u) == 0x7c00u || (hg & 0x7c00u) == 0x7c00u ||
                    (hb & 0x7c00u) == 0x7c00u) {
                    bad = 1;
                }
            }
        }
    }
    return bad;
}

void kahan_add(double& sum, double& comp, double value) {
    const double y = value - comp;
    const double t = sum + y;
    comp = (t - sum) - y;
    sum = t;
}

// Minimum-norm least-squares solution of a full-column-rank or rank-deficient
// system given normal equations in double (SVD-equivalent cutoff). The
// polynomial design is well conditioned for image grids (condition ~20), so
// accumulating the normal equations with compensated summation keeps the
// solution within ~1e-13 of numpy.linalg.lstsq.
void solve_normal_equations(const std::vector<double>& ata, const std::vector<double>& atb,
                            int n, long active_rows, std::vector<double>& x) {
    x.assign(static_cast<std::size_t>(n), 0.0);
    std::vector<double> a = ata;
    std::vector<double> v(static_cast<std::size_t>(n * n), 0.0);
    for (int i = 0; i < n; ++i) v[static_cast<std::size_t>(i * n + i)] = 1.0;
    for (int sweep = 0; sweep < 80; ++sweep) {
        double off_max = 0.0;
        for (int p = 0; p < n; ++p) {
            for (int q = p + 1; q < n; ++q) {
                off_max = std::max(off_max, std::fabs(a[static_cast<std::size_t>(p * n + q)]));
            }
        }
        if (off_max == 0.0) break;
        for (int p = 0; p < n; ++p) {
            for (int q = p + 1; q < n; ++q) {
                const std::size_t pq = static_cast<std::size_t>(p * n + q);
                const double apq = a[pq];
                if (apq == 0.0) continue;
                const double app = a[static_cast<std::size_t>(p * n + p)];
                const double aqq = a[static_cast<std::size_t>(q * n + q)];
                const double theta = (aqq - app) / (2.0 * apq);
                const double t = (theta >= 0.0 ? 1.0 : -1.0) /
                                 (std::fabs(theta) + std::sqrt(theta * theta + 1.0));
                const double c = 1.0 / std::sqrt(t * t + 1.0);
                const double s = t * c;
                const double tau = s / (1.0 + c);
                const double h = t * apq;
                a[static_cast<std::size_t>(p * n + p)] = app - h;
                a[static_cast<std::size_t>(q * n + q)] = aqq + h;
                a[pq] = 0.0;
                a[static_cast<std::size_t>(q * n + p)] = 0.0;
                for (int r = 0; r < n; ++r) {
                    if (r == p || r == q) continue;
                    const std::size_t rp = static_cast<std::size_t>(r * n + p);
                    const std::size_t rq = static_cast<std::size_t>(r * n + q);
                    const double g = a[rp];
                    const double hh = a[rq];
                    const double np = g - s * (hh + g * tau);
                    const double nq = hh + s * (g - hh * tau);
                    a[rp] = np;
                    a[static_cast<std::size_t>(p * n + r)] = np;
                    a[rq] = nq;
                    a[static_cast<std::size_t>(q * n + r)] = nq;
                }
                for (int r = 0; r < n; ++r) {
                    const std::size_t vp = static_cast<std::size_t>(r * n + p);
                    const std::size_t vq = static_cast<std::size_t>(r * n + q);
                    const double vg = v[vp];
                    const double vh = v[vq];
                    v[vp] = vg - s * (vh + vg * tau);
                    v[vq] = vh + s * (vg - vh * tau);
                }
            }
        }
    }
    std::vector<double> lambda(static_cast<std::size_t>(n), 0.0);
    double smax = 0.0;
    for (int k = 0; k < n; ++k) {
        const double lam = std::max(0.0, a[static_cast<std::size_t>(k * n + k)]);
        lambda[k] = std::sqrt(lam);
        smax = std::max(smax, lambda[k]);
    }
    const double eps = std::numeric_limits<double>::epsilon();
    const double rcond = eps * static_cast<double>(std::max<long>(active_rows, n));
    const double cutoff = rcond * smax;
    for (int k = 0; k < n; ++k) {
        const double s = lambda[k];
        if (!(s > cutoff) || s == 0.0) continue;
        double dot = 0.0;
        for (int r = 0; r < n; ++r) {
            dot += v[static_cast<std::size_t>(r * n + k)] * atb[r];
        }
        const double factor = dot / (s * s);
        for (int r = 0; r < n; ++r) {
            x[r] += v[static_cast<std::size_t>(r * n + k)] * factor;
        }
    }
}

float pow_float(float x, int i) {
    if (i == 0) return 1.0f;
    if (i == 1) return x;
    if (i == 2) return x * x;  // numpy float32 x**2 is x*x (probed)
    return std::pow(x, static_cast<float>(i));
}

}  // namespace

Levels merge_levels(const int black[4], int white_level, int ri, int g1i, int g2i, int bi) {
    Levels out;
    const std::int64_t white = white_level;
    const double g_black =
        (static_cast<double>(black[g1i]) + static_cast<double>(black[g2i])) / 2.0;
    out.bl[0] = static_cast<float>(black[ri]);
    out.bl[1] = static_cast<float>(black[g1i]);
    out.bl[2] = static_cast<float>(black[g2i]);
    out.bl[3] = static_cast<float>(black[bi]);
    out.den[0] = static_cast<float>(
        static_cast<std::int64_t>(std::max<std::int64_t>(1, white - black[ri])));
    out.den[1] = static_cast<float>(
        std::max(1.0, static_cast<double>(white) - g_black));
    out.den[2] = static_cast<float>(
        static_cast<std::int64_t>(std::max<std::int64_t>(1, white - black[bi])));
    return out;
}

MosaicView crop_view(const RawCapture& raw) {
    MosaicView view;
    int y0 = raw.geometry.top_margin;
    int x0 = raw.geometry.left_margin;
    int r0 = 0;
    int c0 = 0;
    int vh = raw.height;
    int vw = raw.width;
    const int cl = raw.geometry.crop_left_margin;
    const int ct = raw.geometry.crop_top_margin;
    const int cw = raw.geometry.crop_width;
    const int ch = raw.geometry.crop_height;
    if (cw > 0 && ch > 0) {
        r0 = std::clamp(ct, 0, std::max(0, raw.height));
        c0 = std::clamp(cl, 0, std::max(0, raw.width));
        const int r1 = std::clamp(ct + ch, 0, std::max(0, raw.height));
        const int c1 = std::clamp(cl + cw, 0, std::max(0, raw.width));
        vh = std::max(0, r1 - r0);
        vw = std::max(0, c1 - c0);
        y0 += ct;
        x0 += cl;
    }
    view.height = vh - (vh % 2);
    view.width = vw - (vw % 2);
    std::ptrdiff_t stride = raw.row_stride_bytes;
    if (stride == 0) stride = static_cast<std::ptrdiff_t>(raw.width) * 2;
    if (stride <= 0 || stride < static_cast<std::ptrdiff_t>(view.width) * 2) {
        view.error = "unsupported raw layout";
        return view;
    }
    view.row_stride_bytes = stride;
    view.base = raw.image != nullptr
                    ? reinterpret_cast<const std::uint16_t*>(
                          reinterpret_cast<const char*>(raw.image) +
                          static_cast<std::ptrdiff_t>(r0) * stride +
                          static_cast<std::ptrdiff_t>(c0) * 2)
                    : nullptr;
    view.y0 = y0;
    view.x0 = x0;
    return view;
}

MergeSpec quad_inputs(const RawCapture raws[3]) {
    MergeSpec spec;
    int h = 0;
    int w = 0;
    std::ptrdiff_t strides[3] = {0, 0, 0};
    for (int i = 0; i < 3; ++i) {
        const RawCapture& raw = raws[i];
        if (raw.planes == 0) {
            spec.error = "not a stacked raw";
            return spec;
        }
        if (raw.planes == 3) {
            spec.error = "three-plane stack";
            return spec;
        }
        if (!(raw.planes == 4 && raw.colours == 4)) {
            spec.error = "not a quad stack";
            return spec;
        }
        std::ptrdiff_t stride = raw.row_stride_bytes;
        const std::ptrdiff_t min_stride =
            static_cast<std::ptrdiff_t>(raw.width) * 8;  // 4 samples x 2 bytes
        if (stride == 0) stride = min_stride;
        if (stride < 0 || stride < min_stride) {
            spec.error = "unsupported raw layout";
            return spec;
        }
        strides[i] = stride;
        if (i == 0) {
            h = raw.height;
            w = raw.width;
        } else if (raw.height != h || raw.width != w) {
            spec.error = "captures differ in size";
            return spec;
        }
    }
    if (h <= 0 || w <= 0) {
        spec.error = "empty frame";
        return spec;
    }
    for (int i = 0; i < 3; ++i) {
        if (raws[i].image == nullptr) {
            spec.error = "unsupported raw layout";
            return spec;
        }
    }
    const Levels r_lv = merge_levels(raws[0].black_level_per_channel, raws[0].white_level, 0,
                                     1, 3, 2);
    const Levels g_lv = merge_levels(raws[1].black_level_per_channel, raws[1].white_level, 0,
                                     1, 3, 2);
    const Levels b_lv = merge_levels(raws[2].black_level_per_channel, raws[2].white_level, 0,
                                     1, 3, 2);
    spec.height = h;
    spec.width = w;
    spec.step = 4;
    spec.r = raws[0].image;
    spec.g1 = raws[1].image + 1;
    spec.g2 = raws[1].image + 3;
    spec.b = raws[2].image + 2;
    spec.r_stride = strides[0];
    spec.g_stride = strides[1];
    spec.b_stride = strides[2];
    spec.bl[0] = r_lv.bl[0];
    spec.bl[1] = g_lv.bl[1];
    spec.bl[2] = g_lv.bl[2];
    spec.bl[3] = b_lv.bl[3];
    spec.den[0] = r_lv.den[0];
    spec.den[1] = g_lv.den[1];
    spec.den[2] = b_lv.den[2];
    return spec;
}

MergeSpec bayer_inputs(const RawCapture raws[3]) {
    MergeSpec spec;
    struct Site {
        int index = 0;
        int y = 0;
        int x = 0;
    };
    int size_h = 0;
    int size_w = 0;
    struct FileInfo {
        std::ptrdiff_t offsets[4] = {0, 0, 0, 0};  // R, G1, G2, B byte offsets
        std::ptrdiff_t row_stride_bytes = 0;
        Levels lv;
    };
    FileInfo info[3];
    for (int i = 0; i < 3; ++i) {
        const RawCapture& raw = raws[i];
        if (raw.planes != 0) {
            spec.error = "not a single-shot mosaic";
            return spec;
        }
        if (!raw.has_pattern) {
            spec.error = "not a 2x2 Bayer pattern";
            return spec;
        }
        // channel_coords (raw_to_exr_personal.py:160).
        bool have_r = false;
        bool have_b = false;
        int ry = 0, rx = 0, by = 0, bx = 0;
        std::vector<Site> ones;
        std::vector<Site> threes;
        for (int y = 0; y < 2; ++y) {
            for (int x = 0; x < 2; ++x) {
                const int colour = raw.pattern[y][x];
                if (colour == 0 && !have_r) {
                    have_r = true;
                    ry = y;
                    rx = x;
                } else if (colour == 2 && !have_b) {
                    have_b = true;
                    by = y;
                    bx = x;
                } else if (colour == 1) {
                    ones.push_back({1, y, x});
                } else if (colour == 3) {
                    threes.push_back({3, y, x});
                }
            }
        }
        if (!have_r || !have_b || ones.size() + threes.size() != 2) {
            spec.error = "unexpected CFA pattern";
            return spec;
        }
        std::vector<Site> greens = ones;
        greens.insert(greens.end(), threes.begin(), threes.end());
        const MosaicView view = crop_view(raw);
        if (!view.error.empty()) {
            spec.error = view.error;
            return spec;
        }
        if (view.height < 2 || view.width < 2) {
            spec.error = "empty frame";
            return spec;
        }
        if (i == 0) {
            size_h = view.height / 2;
            size_w = view.width / 2;
        } else if (view.height / 2 != size_h || view.width / 2 != size_w) {
            spec.error = "captures differ in size";
            return spec;
        }
        if (view.base == nullptr) {
            spec.error = "unsupported raw layout";
            return spec;
        }
        const int yoff = view.y0 & 1;
        const int xoff = view.x0 & 1;
        auto site_offset = [&](int cy, int cx) -> std::ptrdiff_t {
            return static_cast<std::ptrdiff_t>((cy - yoff) & 1) * view.row_stride_bytes +
                   static_cast<std::ptrdiff_t>((cx - xoff) & 1) * 2;
        };
        auto at = [&](std::ptrdiff_t offset) -> const std::uint16_t* {
            return reinterpret_cast<const std::uint16_t*>(
                reinterpret_cast<const char*>(view.base) + offset);
        };
        info[i].offsets[0] = site_offset(ry, rx);
        info[i].offsets[1] = site_offset(greens[0].y, greens[0].x);
        info[i].offsets[2] = site_offset(greens[1].y, greens[1].x);
        info[i].offsets[3] = site_offset(by, bx);
        info[i].row_stride_bytes = view.row_stride_bytes;
        info[i].lv = merge_levels(raw.black_level_per_channel, raw.white_level, 0,
                                  greens[0].index, greens[1].index, 2);
        if (i == 0) {
            spec.r = at(info[0].offsets[0]);
            spec.r_stride = static_cast<std::ptrdiff_t>(2) * info[0].row_stride_bytes;
        } else if (i == 1) {
            spec.g1 = at(info[1].offsets[1]);
            spec.g2 = at(info[1].offsets[2]);
            spec.g_stride = static_cast<std::ptrdiff_t>(2) * info[1].row_stride_bytes;
        } else {
            spec.b = at(info[2].offsets[3]);
            spec.b_stride = static_cast<std::ptrdiff_t>(2) * info[2].row_stride_bytes;
        }
    }
    spec.height = size_h;
    spec.width = size_w;
    spec.step = 2;
    spec.bl[0] = info[0].lv.bl[0];
    spec.bl[1] = info[1].lv.bl[1];
    spec.bl[2] = info[1].lv.bl[2];
    spec.bl[3] = info[2].lv.bl[3];
    spec.den[0] = info[0].lv.den[0];
    spec.den[1] = info[1].lv.den[1];
    spec.den[2] = info[2].lv.den[2];
    return spec;
}

bool needs_turn(const MergeOrientation& orientation, bool rotate_180) {
    const int turns = normalize_turns(orientation.turns);
    if (orientation.mirror && turns == 0) return false;
    if (rotate_180 && orientation.mirror && turns == 2) return false;
    return true;
}

int merge_rgb_f32(const MergeSpec& spec, const float* flat, const float* anchor_gain,
                  float* rgb) {
    Transform identity;
    identity.oh = spec.height;
    identity.ow = spec.width;
    identity.sy0 = 0;
    identity.syy = 1;
    identity.syx = 0;
    identity.sx0 = 0;
    identity.sxy = 0;
    identity.sxx = 1;
    return merge_pixels(spec, identity, flat, anchor_gain, rgb, nullptr);
}

void short_output_size(const MergeSpec& spec, const MergeOptions& options, int& height,
                       int& width) {
    const Transform t = build_transform(spec.height, spec.width, options);
    height = t.oh;
    width = t.ow;
}

int merge_short_f32(const MergeSpec& spec, const MergeOptions& options, float* out) {
    if (spec.step != 4 && spec.step != 2) return 2;
    const Transform t = build_transform(spec.height, spec.width, options);
    return merge_pixels(spec, t, options.flat, options.anchor_gain, out, nullptr);
}

int merge_short_half(const MergeSpec& spec, const MergeOptions& options,
                     std::uint16_t* out_half) {
    if (spec.step != 4 && spec.step != 2) return 2;
    const Transform t = build_transform(spec.height, spec.width, options);
    return merge_pixels(spec, t, options.flat, options.anchor_gain, nullptr, out_half);
}

std::uint16_t half_from_float(float value) {
    std::uint32_t u;
    std::memcpy(&u, &value, sizeof u);
    const std::uint32_t sign = (u >> 16) & 0x8000u;
    const std::uint32_t abs = u & 0x7fffffffu;
    if (abs > 0x7f800000u) {  // NaN: quiet bit plus the top payload bits
        const std::uint32_t mant = abs & 0x7fffffu;
        return static_cast<std::uint16_t>(sign | 0x7c00u | 0x0200u |
                                          ((mant >> 13) & 0x3ffu));
    }
    if (abs == 0x7f800000u) return static_cast<std::uint16_t>(sign | 0x7c00u);
    const std::uint32_t exp = abs >> 23;
    const std::uint32_t mant = abs & 0x7fffffu;
    if (abs < 0x38800000u) {  // below the smallest half normal 2^-14
        if (exp == 0) return static_cast<std::uint16_t>(sign);
        const std::uint32_t sig = mant | 0x800000u;
        const int shift = 126 - static_cast<int>(exp);
        if (shift >= 32) return static_cast<std::uint16_t>(sign);
        std::uint32_t q = sig >> shift;
        const std::uint32_t rem = sig & ((1u << shift) - 1u);
        const std::uint32_t half_bit = 1u << (shift - 1);
        if (rem > half_bit || (rem == half_bit && (q & 1u))) ++q;
        return static_cast<std::uint16_t>(sign | q);
    }
    int he = static_cast<int>(exp) - 112;
    std::uint32_t hm = (mant + 0x0fffu + ((mant >> 13) & 1u)) >> 13;
    if (hm >= 0x400u) {
        hm = 0;
        ++he;
    }
    if (he >= 31) return static_cast<std::uint16_t>(sign | 0x7c00u);
    return static_cast<std::uint16_t>(sign | (static_cast<std::uint32_t>(he) << 10) |
                                      (hm & 0x3ffu));
}

int to_half(const float* values, std::size_t count, std::uint16_t* out) {
    int bad = 0;
    for (std::size_t i = 0; i < count; ++i) {
        const std::uint16_t bits = half_from_float(values[i]);
        out[i] = bits;
        if ((bits & 0x7c00u) == 0x7c00u) bad = 1;
    }
    return bad;
}

FlatModel fit_flat_model(const double* flat2d, int height, int width, int degree,
                         int subsample, int robust_iters, double clip_sigma) {
    if (height <= 0 || width <= 0) {
        throw std::runtime_error("fit_flat_model: empty flat");
    }
    if (subsample <= 0) throw std::runtime_error("fit_flat_model: bad subsample");
    const int n = design_columns(degree);
    const int ny = (height + subsample - 1) / subsample;
    const int nx = (width + subsample - 1) / subsample;
    const std::size_t m = static_cast<std::size_t>(ny) * nx;
    std::vector<double> A(m * n, 0.0);
    std::vector<double> z(m, 0.0);
    std::vector<double> px(static_cast<std::size_t>(degree + 1), 1.0);
    std::vector<double> py(static_cast<std::size_t>(degree + 1), 1.0);
    std::size_t row = 0;
    for (int yi = 0; yi < ny; ++yi) {
        const int y = yi * subsample;
        const double yn =
            (static_cast<double>(y) / static_cast<double>(std::max(height - 1, 1))) * 2.0 - 1.0;
        py[0] = 1.0;
        for (int j = 1; j <= degree; ++j) py[j] = py[j - 1] * yn;
        for (int xi = 0; xi < nx; ++xi) {
            const int x = xi * subsample;
            const double xn =
                (static_cast<double>(x) / static_cast<double>(std::max(width - 1, 1))) * 2.0 -
                1.0;
            px[0] = 1.0;
            for (int i = 1; i <= degree; ++i) px[i] = px[i - 1] * xn;
            double* dst = A.data() + row * n;
            int col = 0;
            for (int i = 0; i <= degree; ++i) {
                for (int j = 0; j <= degree - i; ++j) {
                    dst[col++] = px[i] * py[j];
                }
            }
            z[row] = flat2d[static_cast<std::size_t>(y) * width + x];
            ++row;
        }
    }
    std::vector<unsigned char> mask(m, 0);
    std::vector<double> coeffs(static_cast<std::size_t>(n), 0.0);
    for (std::size_t i = 0; i < m; ++i) {
        mask[i] = (std::isfinite(z[i]) && z[i] > 0.0) ? 1 : 0;
    }
    std::vector<double> resid(m, 0.0);
    for (int iter = 0; iter <= robust_iters; ++iter) {
        std::vector<double> ata(static_cast<std::size_t>(n) * n, 0.0);
        std::vector<double> ata_c(static_cast<std::size_t>(n) * n, 0.0);
        std::vector<double> atb(static_cast<std::size_t>(n), 0.0);
        std::vector<double> atb_c(static_cast<std::size_t>(n), 0.0);
        long active_rows = 0;
        for (std::size_t r = 0; r < m; ++r) {
            if (!mask[r]) continue;
            ++active_rows;
            const double* arow = A.data() + r * n;
            for (int a = 0; a < n; ++a) {
                const double pa = arow[a];
                kahan_add(atb[static_cast<std::size_t>(a)],
                          atb_c[static_cast<std::size_t>(a)], pa * z[r]);
                for (int b = 0; b < n; ++b) {
                    kahan_add(ata[static_cast<std::size_t>(a * n + b)],
                              ata_c[static_cast<std::size_t>(a * n + b)], pa * arow[b]);
                }
            }
        }
        if (active_rows == 0) {
            coeffs.assign(static_cast<std::size_t>(n), 0.0);
            break;
        }
        solve_normal_equations(ata, atb, n, active_rows, coeffs);
        for (std::size_t r = 0; r < m; ++r) {
            const double* arow = A.data() + r * n;
            double dot = 0.0;
            for (int a = 0; a < n; ++a) dot += arow[a] * coeffs[static_cast<std::size_t>(a)];
            resid[r] = z[r] - dot;
        }
        double sum = 0.0;
        for (std::size_t r = 0; r < m; ++r) {
            if (mask[r]) sum += resid[r];
        }
        const double mean = sum / static_cast<double>(active_rows);
        double var = 0.0;
        for (std::size_t r = 0; r < m; ++r) {
            if (mask[r]) {
                const double d = resid[r] - mean;
                var += d * d;
            }
        }
        const double s = std::sqrt(var / static_cast<double>(active_rows));
        if (s <= 0.0) break;
        std::vector<unsigned char> newmask(m, 0);
        long newcount = 0;
        const double limit = clip_sigma * s;
        for (std::size_t r = 0; r < m; ++r) {
            if (mask[r] && std::fabs(resid[r]) < limit) {
                newmask[r] = 1;
                ++newcount;
            }
        }
        if (newcount == active_rows || newcount < static_cast<long>(n) * 4) break;
        mask.swap(newmask);
    }
    FlatModel model;
    model.coeffs = std::move(coeffs);
    model.degree = degree;
    return model;
}

void eval_flat_gain(const double* coeffs, int degree, int height, int width, float* out,
                    double max_gain, int chunk_rows) {
    if (degree < 0) throw std::runtime_error("eval_flat_gain: negative degree");
    if (chunk_rows <= 0) throw std::runtime_error("eval_flat_gain: bad chunk_rows");
    if (height <= 0 || width <= 0) throw std::runtime_error("eval_flat_gain: empty frame");
    const int n = design_columns(degree);
    std::vector<float> coeffs32(static_cast<std::size_t>(n));
    for (int k = 0; k < n; ++k) coeffs32[static_cast<std::size_t>(k)] = static_cast<float>(coeffs[k]);
    // xn_row (raw_to_exr_personal.py:378) and its powers, float32.
    std::vector<float> px(static_cast<std::size_t>(degree + 1) * width);
    const float wden = static_cast<float>(std::max(width - 1, 1));
    for (int x = 0; x < width; ++x) {
        const float xn = (static_cast<float>(x) / wden) * 2.0f - 1.0f;
        for (int i = 0; i <= degree; ++i) {
            px[static_cast<std::size_t>(i) * width + x] = pow_float(xn, i);
        }
    }
    std::vector<float> model(static_cast<std::size_t>(height) * width);
    const float hden = static_cast<float>(std::max(height - 1, 1));
    std::vector<float> py(static_cast<std::size_t>(degree + 1));
    for (int y0 = 0; y0 < height; y0 += chunk_rows) {
        const int y1 = std::min(height, y0 + chunk_rows);
        const int rows = y1 - y0;
        const int m = rows * width;
        std::vector<float> design(static_cast<std::size_t>(m) * n);
        for (int r = 0; r < rows; ++r) {
            const int y = y0 + r;
            const float yn = (static_cast<float>(y) / hden) * 2.0f - 1.0f;
            for (int j = 0; j <= degree; ++j) py[static_cast<std::size_t>(j)] = pow_float(yn, j);
            for (int x = 0; x < width; ++x) {
                float* dst = design.data() + (static_cast<std::size_t>(r) * width + x) * n;
                int col = 0;
                for (int i = 0; i <= degree; ++i) {
                    const float xp = px[static_cast<std::size_t>(i) * width + x];
                    for (int j = 0; j <= degree - i; ++j) {
                        dst[col++] = xp * py[static_cast<std::size_t>(j)];
                    }
                }
            }
        }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        cblas_sgemv(CblasRowMajor, CblasNoTrans, m, n, 1.0f, design.data(), n,
                    coeffs32.data(), 1, 0.0f,
                    model.data() + static_cast<std::size_t>(y0) * width, 1);
#pragma clang diagnostic pop
    }
    float peak = 0.0f;
    bool any = false;
    for (float v : model) {
        if (std::isnan(v)) continue;
        if (!any || v > peak) peak = v;
        any = true;
    }
    if (!any) throw std::runtime_error("Flat model has no finite maximum");
    const double peak_d = static_cast<double>(peak);
    if (!(peak_d > 0.0)) throw std::runtime_error("Flat model peak <= 0; bad flat frame?");
    const float peak32 = static_cast<float>(peak_d);
    const float lo = static_cast<float>(1.0 / max_gain);
    const std::size_t total = static_cast<std::size_t>(height) * width;
    for (std::size_t i = 0; i < total; ++i) {
        float norm = model[i] / peak32;
        if (norm < lo) norm = lo;
        else if (norm > 1.0f) norm = 1.0f;
        out[i] = 1.0f / norm;
    }
}

void eval_flat_gain(const FlatModel& model, int height, int width, float* out,
                    double max_gain, int chunk_rows) {
    eval_flat_gain(model.coeffs.data(), model.degree, height, width, out, max_gain,
                   chunk_rows);
}

std::vector<FlatModel> build_flat_models(const float* const flats[3], int height, int width,
                                         int degree, int subsample, int robust_iters,
                                         double clip_sigma) {
    std::vector<FlatModel> models;
    models.reserve(3);
    const std::size_t count = static_cast<std::size_t>(height) * width;
    std::vector<double> plane(count);
    for (int idx = 0; idx < 3; ++idx) {
        if (flats[idx] == nullptr) throw std::runtime_error("build_flat_models: null plane");
        for (std::size_t i = 0; i < count; ++i) plane[i] = static_cast<double>(flats[idx][i]);
        models.push_back(fit_flat_model(plane.data(), height, width, degree, subsample,
                                        robust_iters, clip_sigma));
    }
    return models;
}

void eval_flat_gain_rgb(const FlatModel models[3], int height, int width, float* rgb,
                        double max_gain, int chunk_rows) {
    const std::size_t count = static_cast<std::size_t>(height) * width;
    std::vector<float> plane(count);
    for (int c = 0; c < 3; ++c) {
        eval_flat_gain(models[c], height, width, plane.data(), max_gain, chunk_rows);
        for (std::size_t i = 0; i < count; ++i) rgb[i * 3 + static_cast<std::size_t>(c)] = plane[i];
    }
}

ShortMergeResult merge_short_triplet(const ShortMergeRequest& request) {
    ShortMergeResult result;
    const MergeSpec spec = request.mode == ShortMode::PixelShift ? quad_inputs(request.raw)
                                                                 : bayer_inputs(request.raw);
    if (!spec.error.empty()) {
        result.status = 2;
        result.error = spec.error;
        return result;
    }
    MergeOptions options;
    options.flat = request.flat_rgb;
    options.anchor_gain = request.anchor_gain;
    options.rotate_180 = request.rotate_180;
    options.orientation = request.orientation;
    short_output_size(spec, options, result.height, result.width);
    const std::size_t count =
        static_cast<std::size_t>(result.height) * result.width * 3;
    std::vector<std::uint16_t> half(count);
    const int status = merge_short_half(spec, options, half.data());
    if (status == 1) {
        result.status = 1;
        result.error = "half-float overflow";
        return result;
    }
    if (status == 2) {
        result.status = 2;
        result.error = "unsupported sample step";
        return result;
    }
    if (!request.out_path.empty()) {
        write_exr_half_rgb(request.out_path, half.data(), result.height, result.width,
                           request.capture_metadata, request.exr_threads);
    }
    result.status = 0;
    return result;
}

}  // namespace scancore
