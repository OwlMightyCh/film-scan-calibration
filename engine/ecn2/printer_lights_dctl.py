#!/usr/bin/env python3
"""Write and verify dctl/output/Printer Lights ADX.dctl, with its Locus Stock controls (ECN-2, Vision3).

The cubes 'Vision3 to ADX16' and 'Vision3 to ADX10' emit the negative's untrimmed image-dye
Academy Printing Density (APD) as ST 2065-3 code values; the Encoding menu names the one in use
and changes the code arithmetic alone. Vision3's APD green is steeper than its red and
blue, so one density on all three channels, as a printer light gives, returns an
overexposed frame green-cyan and an underexposed one magenta. Locus Stock moves
each channel along the stock's own neutral series instead.

GREY PLACEMENT. The Academy decode anchors a reference negative's grey at
0.70 D; a Vision3 grey sits elsewhere, so the decoded grey of a correctly
exposed frame misses AP0 0.18 by a per-stock offset and spread. Each stock
carries its grey trims b_c: the per-channel APD trims that place the cube
output of the stock's mid-grey (L = 1) at AP0 0.18 on each channel through
the Academy decode (adx_validate.solve_apd_trims), held at float32. Setting
Locus Stock applies them; the user trims are offsets from them. Locus Stock
Off applies none.

TARGET = APPROXIMATE, MODEL-BASED EXPOSURE COMPENSATION: an optional grading
control with fixed tables, never fitted to scene statistics. The bracket check
uses the scene engine's forward model, which shares the characteristic curves
with the tables and has no interimage (DIR_MATRIX identity), so it tests the
neutral-series approximation against that model and nothing more. No measured
Vision3 exposure bracket exists. Exposure up on an underexposed frame keeps
larger colour errors: no neutral control inverts each layer's exposure response.

TABLE. Per stock and channel, monochrome: the scene engine's neutral series (logH
over the engine's neutral axis, N_DENSE points) scanned through the monochrome
'Vision3 to ADX16.cube' (tetrahedral), in untrimmed APD, against h, stops from
mid-grey (L = 1). S_c(h) is straight between knots chosen to keep the series
within SERIES_TOL D, and goes on straight beyond its end knots.

RULE (Locus Stock set):   CV_c += (t_c + b_c) * k_c * 8000/65535   (ADX10: 500/1023)
with t_c the move along the series, below. Locus Stock Off adds constant densities:
the trims and EXPOSURE_OFF D per stop of Exposure, with the identity fast path at
neutral settings. No clamp anywhere.

TRIMS (Locus Stock set). A roll's offset is taken as an exposure error of each layer. A
trim is the shift in stops worth that density at mid-grey, on the stock's neutral series
S_c(h), h in stops from mid-grey, m_c its density per stop about mid-grey:
    v = APD_c;   h = S_c^-1(v);   h' = h + trim_c / m_c;   t_c = S_c(h') - v
A light imbalance leaves the unexposed film alone, so the trim shrinks towards it; a constant
density would tint the black more. The series goes on straight under its last knot, so 30 to
61 % of a trim is left at the film base, and a balanced grey can leave a slight cast there.
A true density error, such as fog or a wrong roll anchor, is no exposure error and is not
corrected in full. With Locus Stock Off a trim is a constant density.

EXPOSURE (Locus Stock set). In stops, on the same series and in the same step as the trims:
    h' = h + Exposure + trim_c / m_c
It corrects the camera exposure of a frame: the unexposed film moves little (the series
goes on straight under its last knot).
With Locus Stock Off, Exposure adds EXPOSURE_OFF D per stop to each channel.

GREY LIFT (Locus Stock set), a menu. The ACES SDR output transforms show AP0 0.18 near 10 % of
display white. The menu adds to Exposure the stops that show a correctly exposed 18 % grey at
18 %: DISPLAY_GAIN[i] is the scene gain the transform needs, and each stock's lift is the
Exposure that gives its mid-grey this gain in decoded Y (grey_lift). Off adds nothing, and that
grey decodes at AP0 0.18. "Neutral settings" below: Exposure, trims and Shadows at 0, lift Off.

SHADOWS (Locus Stock set, slider above 0). The output transform of ACES squeezes the deep
shadows. The control eases them up first, after the trim, for h' < SHADOW_START:
    x = SHADOW_START - h';   h'' = SHADOW_START - (1 - exp(-a x)) / a;   t_c = S_c(h'') - v
with a = SHADOW_RATE * slider. A display choice, judged by eye.
A channel that neither moves returns bit for bit. node() is the double reference of the whole file, and the
ColorChecker calibration uses it.

ACCEPTANCE (the run FAILS on any of these), on the emitted DCTL compiled as C:
  5a  emitted vs double reference (node) over random coloured inputs, exposure
      brackets and every control: max APD error <= NUM_TOL D; outputs finite; emitted vs
      the same rule on the dense series: max added dE2000 <= ADDED_DE_MAX on the brackets,
      the tone and its destination between the end knots (beyond them: reported);
  5a  Encoding ADX10 against ADX16 on the same densities: <= NUM_TOL D;
  5b  menu build bit-identical to the --slider build; Off without Exposure bit-identical
      to REFERENCE_DCTL; Off at neutral settings bit-identical to the input; each stock
      at neutral settings bit-identical to REFERENCE_DCTL with trims = b_c, and its
      mid-grey decoded within GREY_TOL of AP0 0.18 on each channel; no jump at a knot;
      +Exposure then -Exposure returns the input within NUM_TOL D between the end knots,
      the grey trims taken off;
  5e  cross-sensor: for every camera build builds/<model>/ (a folder whose tables
      stamp a named sensor), the move t_c on the shared series against the move on the
      series of that camera's own cube, every channel, over SENSOR_MOVES, with the tone and
      its destination between the end knots of both: <= SENSOR_TOL D;
  5f  Shadows bit-identical to Shadows 0 on a channel from 1 stop under mid-grey up; no
      channel falls as its input rises; the knots in the comment lines equal the tables.
REPORTED (not enforced): grey placement per stock (b_c, the decoded grey at
Off and neutral settings); per apparatus, its own grey trims against the universal b_c and
its mid-grey decoded under b_c; the cross-sensor tails beyond the end knots and the
rendered difference on the brackets; 5c coverage and 5d the goal (mean <= 1, max <= 2
dE2000) on exposure brackets n = +-1, +-2, +-3, monochrome: equal printer lights, ACES
gain, Exposure; the table source comparisons (own-dye APD of the sheet series, Annex C).

Usage:
    python3 engine/ecn2/printer_lights_dctl.py [--slider]
Report: builds/_forensics/printer_lights_adx16/report.json. Needs a C compiler (cc).
"""
import argparse, json, re, subprocess, sys, tempfile
from pathlib import Path
import numpy as np
import colour
from scipy.optimize import brentq

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from engine.common.lut import read_cube, tetralerp_unit   # noqa: E402
from engine.common.spectral import dctl_dye_header, interp_lin  # noqa: E402
from engine.ecn2 import v3_scene_engine as v3              # noqa: E402
from engine.ecn2 import adx_validate as av                 # noqa: E402
from engine.ecn2 import annexc_check as ax                 # noqa: E402
from engine.c41.locus_follow_dctl import run_c, as_arr   # noqa: E402

DATA = ROOT / "data"
OUT = ROOT / "dctl" / "output" / "Printer Lights ADX.dctl"
REPORT = ROOT / "builds" / "_forensics" / "printer_lights_adx" / "report.json"
CUBE_NAME = Path("ecn2") / "Vision3 to ADX16.cube"
SZ = 65

K = np.array(av.K_ST2065_3, float)          # ST 2065-3: (1.00, 0.92, 0.95)
CV0 = 1520.0 / 65535.0
SCALE = K * 8000.0 / 65535.0                # CV = APD * SCALE + CV0
ENCODINGS = [("EN_ADX16", "ADX16"), ("EN_ADX10", "ADX10")]      # the menu; the default first
TRIM_RANGE = 0.5
ADDED_DE_MAX = 0.3                          # dE2000 through the Academy decode, between the end knots
NUM_TOL = 1e-5                              # D
SENSOR_TOL = 0.0025                         # D, cross-sensor gate on the move
GREY_TOL = 1e-4                             # AP0, stock defaults place mid-grey at 0.18
GOAL = (1.0, 2.0)
SHADOW_START = -1.0                         # stops from mid-grey
SERIES_LOW, SERIES_HIGH = -4.5, 6.0         # stops, ends of the series
SHADOW_RATE = 0.35                          # per stop at Shadows 1, a choice
EXPOSURE_RANGE = 3.0                        # slider +/-, stops
# Grey lift menu: (identifier, label, scene gain in stops that shows 18 % grey at 18 % of display white
# through ACES 2.0 SDR 100 nits P3-D65 and ACES 1.0 SDR Video, solved on a neutral); the default first
GREY_LIFTS = [("GL_ACES2", "ACES 2", 0.7768), ("GL_ACES1", "ACES 1", 0.5564), ("GL_OFF", "Off", 0.0)]
EXPOSURE_OFF = 0.17                         # D per stop, Locus Stock Off; about the stocks' slope at mid-grey
SERIES_TOL = 5e-4                           # D
LOG2 = np.log10(2.0)
N_DENSE = 4001
N_RANDOM = 15000
# (Exposure, trim, Shadows) of the cross-sensor gate
SENSOR_MOVES = [(x / 2, 0.0, 0.0) for x in range(-6, 9) if x] + [(0.0, 0.1, 0.0), (0.0, -0.1, 0.0), (0.0, 0.0, 1.0), (0.0, 0.0, 2.0), (1.0, 0.1, 1.0)]
NS = (-3, -2, -1, 1, 2, 3)
ANNEX_KEYS = {"250D": "Eastman Kodak 5207", "500T": "Eastman Kodak 5219"}


def enc(apd):
    return np.asarray(apd, float) * SCALE + CV0


def to_adx10(cv):
    """Normalised ADX16 code values as normalised ADX10 ones (ST 2065-3, no rounding)."""
    return ((np.asarray(cv, float) * 65535.0 - 1520.0) / 16.0 + 95.0) / 1023.0


def unenc(cv):
    return (np.asarray(cv, float) - CV0) / SCALE


def lab(cv):
    return colour.XYZ_to_Lab(av.aces_to_xyz_d65(av.adx16_to_aces(np.atleast_2d(cv))), av.D65)


def de(la, lb):
    return colour.delta_E(la, lb, method="CIE 2000")


def cube_lookup(lut, scan):
    return tetralerp_unit(lut, np.clip(np.atleast_2d(scan), 0.0, 1.0))


def grey_Y(cv):
    return float(av.aces_to_xyz_d65(av.adx16_to_aces(np.atleast_2d(cv)))[0, 1])


# ---------------- table (b) ----------------
def dense_table(e, lut):
    """Neutral series of engine e through cube lut, in untrimmed APD. Returns the strictly
    increasing green branch (g, R, B, h), the mid knot index, and the unfiltered valid rows
    (hv, apdv) for logH-parametrised lookups."""
    hh = np.linspace(e.neutral_logH[0], e.neutral_logH[-1], N_DENSE)
    scan = e.L_to_scan_norm(np.repeat((10.0 ** (hh - e.logH_mid))[:, None], 3, axis=1))
    valid = np.all((scan >= 0.0) & (scan <= 1.0), 1)
    hv = hh[valid]; apdv = unenc(tetralerp_unit(lut, scan[valid]))
    G = apdv[:, 1]
    keep = np.r_[True, G[1:] > np.maximum.accumulate(G)[:-1]]
    g, R, B, h = G[keep], apdv[keep, 0], apdv[keep, 2], hv[keep]
    if not (np.all(np.isfinite(g)) and np.all(np.isfinite(R)) and np.all(np.isfinite(B))):
        raise SystemExit("%s: non-finite dense table" % e.p["display_name"])
    cv_mid = tetralerp_unit(lut, e.L_to_scan_norm(np.ones((1, 3))))[0]
    apd_mid = unenc(cv_mid)
    if not g[0] < apd_mid[1] < g[-1]:
        raise SystemExit("%s: mid-grey green %.4f D outside support %.4f-%.4f" % (e.p["display_name"], apd_mid[1], g[0], g[-1]))
    if not np.any(g == apd_mid[1]):
        i = int(np.searchsorted(g, apd_mid[1]))
        g = np.insert(g, i, apd_mid[1]); R = np.insert(R, i, apd_mid[0]); B = np.insert(B, i, apd_mid[2])
        h = np.insert(h, i, e.logH_mid)
    if not np.all(np.diff(g) > 0):
        raise SystemExit("%s: kept branch is not strictly increasing" % e.p["display_name"])
    if not np.any(hv == e.logH_mid):
        j = int(np.searchsorted(hv, e.logH_mid))
        hv = np.insert(hv, j, e.logH_mid); apdv = np.insert(apdv, j, apd_mid, axis=0)
    return dict(g=g, R=R, B=B, h=h, mid=int(np.where(g == apd_mid[1])[0][0]), dropped=int((~keep).sum()),
                cv_mid=cv_mid, apd_mid=apd_mid, hv=hv, apdv=apdv)


def at_logH(tab, hq):
    return np.stack([np.interp(hq, tab["hv"], tab["apdv"][:, c]) for c in range(3)], -1)


# ---------------- the moves along the neutral series ----------------
def stop_series(e, tab, tol=SERIES_TOL):
    """Per channel the knots (stops, APD) of the neutral series, straight between knots to tol D, with knots at -1/2 and +1/2 stop (the trims' slope) and at SHADOW_START."""
    top = min(SERIES_HIGH, (tab["hv"][-1] - e.logH_mid) / LOG2)
    if e.logH_mid + SERIES_LOW * LOG2 < tab["hv"][0] or top < 4:
        raise SystemExit("%s: neutral series is too short" % e.p["display_name"])
    fixed = [SERIES_LOW, SHADOW_START, -0.5, 0.5]
    h = np.union1d(np.linspace(SERIES_LOW, top, 4001), fixed)
    d = at_logH(tab, e.logH_mid + h * LOG2); out = []
    for c in range(3):
        y = d[:, c]
        if not np.all(np.diff(y) > 0):
            raise SystemExit("%s: stop series is not increasing" % e.p["display_name"])
        ends = [int(np.argmin(np.abs(h - f))) for f in fixed] + [len(h) - 1]; keep = set(ends); stack = list(zip(ends[:-1], ends[1:]))
        while stack:
            a, b = stack.pop()
            if b - a < 2:
                continue
            err = np.abs(y[a] + (h[a:b + 1] - h[a]) / (h[b] - h[a]) * (y[b] - y[a]) - y[a:b + 1]); k = int(np.argmax(err))
            if err[k] > tol:
                keep.add(a + k); stack += [(a, a + k), (a + k, b)]
        i = np.array(sorted(keep)); out.append(np.round(np.stack([h[i], y[i]], 1), 7))
    return out


def chords(x, kx, ky):
    """Piecewise linear, the end pieces carried on straight."""
    i = np.clip(np.searchsorted(kx, x, side="left") - 1, 0, len(kx) - 2)
    return ky[i] + (x - kx[i]) * (ky[i + 1] - ky[i]) / (kx[i + 1] - kx[i])


def grey_slope(k):
    """Density per stop of one channel's series about mid-grey."""
    return float(np.diff(chords(np.array([-0.5, 0.5]), k[:, 0], k[:, 1]))[0])


def move(v, k, exposure=0.0, trim=0.0, shadows=0.0):
    """The move t (D) of one channel at untrimmed APD v on the series k; exactly 0 where the stops stay."""
    h = chords(v, k[:, 1], k[:, 0]); u = h + exposure + trim / grey_slope(k); a = SHADOW_RATE * shadows
    if a > 0:
        x = np.maximum(SHADOW_START - u, 0); u = np.where(x > 0, SHADOW_START - (1 - np.exp(-a * x)) / a, u)
    return np.where(u != h, chords(u, k[:, 0], k[:, 1]) - v, 0.0)


def node(cv, stock, trims, shadows=0.0, exposure=0.0):
    """The emitted node in double. stock: None (Locus Stock Off) or a dict with `grey` and
    `series`; trims are the user's, (3,) or (n, 3); exposure is one number or (n,)."""
    cv = np.atleast_2d(np.asarray(cv, float)); tr = np.broadcast_to(np.asarray(trims, float), cv.shape)
    ex = np.broadcast_to(np.asarray(exposure, float), (len(cv),))
    if stock is None:
        d = tr + ex[:, None] * EXPOSURE_OFF
        return np.where(np.any(d != 0, 1)[:, None], cv + d * SCALE, cv)
    v = unenc(cv)
    t = np.stack([move(v[:, c], stock["series"][c], ex, tr[:, c], shadows) for c in range(3)], -1)
    return cv + (np.asarray(stock["grey"], float) + t) * SCALE


def grey_lift(stock, cv_mid, gain):
    """Exposure that gives the stock's mid-grey `gain` stops more decoded Y than AP0 0.18; float32."""
    if gain == 0:
        return 0.0
    goal = np.log2(grey_Y(node(cv_mid, stock, np.zeros(3)))) + gain
    return float(f32(brentq(lambda x: np.log2(grey_Y(node(cv_mid, stock, np.zeros(3), 0.0, x))) - goal, 0, 3)))


def emit_chords(var, x, kx, ky, ind):
    lines = []
    for n in range(len(kx) - 1):
        cond = "if (%s <= %.7ff) " % (x, kx[n + 1]) if n < len(kx) - 2 else ""
        off = ("(%s - %.7ff)" % (x, kx[n])) if kx[n] >= 0 else ("(%s + %.7ff)" % (x, -kx[n]))
        lines.append("%s%s%s%s = %.7ff + %s * %.9ef;" % (ind, "else " if n else "", cond, var, ky[n], off,
                                                         (ky[n + 1] - ky[n]) / (kx[n + 1] - kx[n])))
    return "\n".join(lines)


def emit_series(key, series, first):
    o = ["        %sif (stock == %s)" % ("" if first else "else ", key), "        {"]; ind = " " * 12
    for c, k in zip("rgb", series):
        v = "v" + c
        o += [emit_chords("st", v, k[:, 1], k[:, 0], ind), ind + "su = st + sx + trim%s / %.9gf;" % (c.upper(), np.float32(grey_slope(k))),
              ind + "if (sa > 0.0f && su < %.7ff) su = %.7ff - (1.0f - _powf(2.718281828f, -sa * (%.7ff - su))) / sa;" % ((SHADOW_START,) * 3),
              ind + "if (su != st)", ind + "{", emit_chords(v, "su", k[:, 0], k[:, 1], ind + "    "), ind + "}"]
    return "\n".join(o + ["        }"])


SERIES_LINE = re.compile(r"^// series (LS_VISION3_\w+) ([RGB]) (.+)$", re.M)
def series_comments(rows):
    """The knots again as comment lines, for the tools that emulate the node."""
    return "\n".join("// series %s %s %s" % (menu_id(r["label"]), c, " ".join("%.7f:%.7f" % tuple(q) for q in k))
                     for r in rows for c, k in zip("RGB", r["series"]))


def read_series(text):
    """{menu identifier: [R, G, B knots]} from the emitted file's comment lines."""
    out = {}
    for ident, c, body in SERIES_LINE.findall(text):
        out.setdefault(ident, [None] * 3)["RGB".index(c)] = np.array([q.split(":") for q in body.split()], float)
    return out


# ---------------- validation set ----------------
def bracket_sets(e):
    return [("CC24", e.cc_L)] + [(k, v[0]) for k, v in e.broad_sets.items()]


def random_rows(r, rng, n):
    """Coloured inputs about the neutral series with random controls: (cv, exposure, trims), float32 values."""
    h = rng.uniform(SERIES_LOW - 2, r["series"][1][-1, 0] + 1, n)
    apd = np.stack([chords(h, k[:, 0], k[:, 1]) for k in r["series"]], -1) + rng.uniform(-0.15, 0.15, (n, 3))
    ex = rng.uniform(-EXPOSURE_RANGE, EXPOSURE_RANGE, n) * (rng.random(n) < 0.7)
    tr = rng.uniform(-TRIM_RANGE, TRIM_RANGE, (n, 3)) * (rng.random((n, 1)) < 0.7)
    return f32(enc(apd)), f32(ex), f32(tr)


def inside(cv, exposure, series):
    """Rows whose three channels, and their destinations, lie between the end knots."""
    h = np.stack([chords(v, k[:, 1], k[:, 0]) for v, k in zip(unenc(cv).T, series)], -1); u = h + np.asarray(exposure)[:, None]
    top = min(k[-1, 0] for k in series)
    return np.all((h >= SERIES_LOW) & (h <= top) & (u >= SERIES_LOW) & (u <= top), 1)


def bracket_rows(e, lut):
    """Every reflectance set at -3 .. +3 stops with the Exposure that returns it: (cv, exposure)."""
    cv, ex = [], []
    for _, L in bracket_sets(e):
        for n in range(-3, 4):
            cv.append(cube_lookup(lut, e.L_to_scan_norm(L * 2.0 ** n))); ex.append(np.full(len(L), -float(n)))
    return f32(np.concatenate(cv)), np.concatenate(ex)


# ---------------- DCTL emission ----------------
HEAD = r"""// Printer Lights ADX.dctl -- per-channel density trims on ADX16 or ADX10 code values
//
// GENERATED by engine/ecn2/printer_lights_dctl.py (stock tables and this
// text); do not edit by hand: regenerate, and read the generator's report.
//
// Place AFTER the camera's ADX cube and BEFORE the transform that decodes ADX
// to ACES. ENCODING must match both; a mix gives a strong colour cast:
//   ADX16   Vision3 to ADX16.cube   input colour space ADX (16-bit)
//   ADX10   Vision3 to ADX10.cube   input colour space ADX (10-bit)
// Every control means the same density in both, and the picture is the same.
//
// This is the AESTHETIC slot of the ADX chain (metric/aesthetic
// separation): the cube emits the negative's honest Academy Printing Density,
// and the Academy decode reads it against the decode's own reference-film
// assumption, so the decoded image carries a balance offset and a grey-axis
// channel spread -- removed here, not in the anchor, preshaper, or cube.
// A per-channel trim on grey is expected use of this chain, not a defect.
//
// With Locus Stock set a trim acts as a change of exposure along the stock's
// neutral series. It is worth its density at mid-grey and shrinks towards the
// unexposed film, where 30 to 61%% of it is left. The black takes less tint
// than from a constant density; a slight cast can remain. A true density error
// (fog, a wrong roll anchor) is corrected in part only. With the stock Off a
// trim is a constant density.
//
// Trims are entered in DENSITY (OD) of image-dye printing density
// (APD - APD_Dmin): +0.30 D on a channel is about 1 stop more of that colour
// in the decoded positive; negative reduces it. Brightness
// belongs to Exposure. The ST 2065-3 per-channel factors k = (1.00, 0.92, 0.95) belong
// to the code-value encoding and are applied below, so sliders read in true
// APD.
//
// GREY PLACEMENT. Setting Locus Stock to the negative's stock applies that
// stock's grey trims (listed below): they place a correctly exposed 18%%
// grey on the stock's published neutral series at AP0 0.18 on each channel
// after the decode. Without them that grey decodes at
// %(darkest)s
// stops from 0.18 in Y. The sliders then read as offsets
// from the grey placement: with Exposure and the trims at 0 and Grey Lift Off, a
// datasheet-exposed grey decodes neutral at 0.18. The grey trims are model-derived (the scene engine's
// neutral through the monochrome cube); the rig, the roll and its
// processing add their own offset, so dial the sliders on a known neutral
// at normal exposure, once per stock/rig, and reuse them across rolls.
// With Locus Stock Off nothing is added: the sliders are the whole trim,
// and the same image needs the grey trims added to them.
//
// LOCUS STOCK (Off by default). Vision3's APD green is steeper than its red
// and blue, so one density on all three channels turns an overexposed frame
// green-cyan and an underexposed one magenta. Set Locus Stock to the
// negative's stock: each channel then moves along that stock's own neutral
// series S_c (h = stops from mid-grey, m_c = its density per stop there):
//
//   h     = S_c^-1(APD_c)
//   APD_c = S_c(h + Exposure + Trim_c / m_c),   then the stock's grey trims
//
// This is approximate, model-based EXPOSURE COMPENSATION: a grading control
// with fixed tables, never fitted to a scene. Each table is the scene
// engine's neutral series for the stock, scanned through the monochrome
// ADX16 cube, in the cube's untrimmed APD. One table per stock serves every
// scanner build; the generator checks it against each per-camera cube. The
// control works best on an OVEREXPOSED frame. Exposure up on an
// underexposed frame draws shadows out of the toe, where no neutral control
// inverts each layer's exposure response, and colours keep larger errors
// there. The evidence is a model check: the scene engine's forward model
// shares the characteristic curves with the tables and has no interimage,
// and no measured Vision3 exposure bracket exists. Beyond the ends of the
// series it goes on straight (a declared fallback, not film data).
//
// EXPOSURE corrects the camera exposure of a frame, in stops; + is lighter. It
// moves each channel along the stock's neutral series, and the unexposed film
// moves little. Large positive settings lift the black and the noise of deep
// shadows. With Locus Stock Off, Exposure adds the same density to every
// tone, the film's black included, as a printer light does.
//
// GREY LIFT (needs Locus Stock). The ACES SDR output transforms show a scene
// grey of 0.18 near 10%% of display white. Grey Lift adds the stops of Exposure
// that show a correctly exposed 18%% grey at 18%%, with the Exposure slider at 0:
//   ACES 2   for ACES 2.0 output transforms, SDR and HDR
//   ACES 1   for ACES 1.0 output transforms
//   Off      no lift: that grey decodes at 0.18 in ACES
// Stops added:
%(lifttext)s
// Leave exposure after the decode at 0, or the lift counts twice.
//
// SHADOWS (0 by default, needs Locus Stock). The ACES output transform squeezes
// the deep shadows of the picture. Shadows eases them up before it, along the
// stock's neutral series, from 1 stop under mid-grey down. 1 is a moderate lift.
// It acts on each channel alone: greys from that point up stay as they are,
// and a brighter saturated colour can move a little where one of its channels
// lies below it. Black gets lighter, and the shadows lose some contrast and
// colour: a display choice, judged by eye.
//
// The neutral series as stops:density knots, for tools that emulate this node:
%(seriestext)s
//
// Locus Stock (%(uikind)s):
//   0  Off (constant densities, no grey trims)
%(legend)s
//
// Written in a deliberately plain style (single transform(), no helper
// functions, no __CONSTANT__, ASCII only) because Resolve rejected richer
// DCTLs with "main DCTL function has wrong arguments". The named menu loads
// in Resolve with display names free of hyphens.%(uinote)s

%(encparam)s
DEFINE_UI_PARAMS(trimR, Trim R density, DCTLUI_SLIDER_FLOAT, 0.0, -0.5, 0.5, 0.001)
DEFINE_UI_PARAMS(trimG, Trim G density, DCTLUI_SLIDER_FLOAT, 0.0, -0.5, 0.5, 0.001)
DEFINE_UI_PARAMS(trimB, Trim B density, DCTLUI_SLIDER_FLOAT, 0.0, -0.5, 0.5, 0.001)
%(stockparam)s
DEFINE_UI_PARAMS(exposure, Exposure stops, DCTLUI_SLIDER_FLOAT, 0.0, -%(exporange).1f, %(exporange).1f, 0.01)
DEFINE_UI_PARAMS(shadows, Shadows, DCTLUI_SLIDER_FLOAT, 0.0, 0.0, 2.0, 0.01)
%(liftparam)s

__DEVICE__ float3 transform(int p_Width, int p_Height, int p_X, int p_Y, float p_R, float p_G, float p_B)
{
    // APD -> normalized ADX16 CV (ST 2065-3 eq. 1): CV = k*APD*8000 + 1520,
    // written as CV/65535, so an APD offset lands as k*8000/65535 per channel
    // Encoding: code range, code of the film base, codes per density
    float cmax = 65535.0f;
    float cbase = 1520.0f;
    float cden = 8000.0f;
    if (encoding == %(enckey)s)
    {
        cmax = 1023.0f;
        cbase = 95.0f;
        cden = 500.0f;
    }
    float D_TO_CV = cden / cmax;

    if (stock == %(offkey)s)
    {
        if (exposure == 0.0f && trimR == 0.0f && trimG == 0.0f && trimB == 0.0f)
        {
            return make_float3(p_R, p_G, p_B);
        }
        if (exposure != 0.0f)
        {
            float ex = exposure * %(expooff).7ff;
            return make_float3(p_R + (trimR + ex) * 1.00f * D_TO_CV,
                               p_G + (trimG + ex) * 0.92f * D_TO_CV,
                               p_B + (trimB + ex) * 0.95f * D_TO_CV);
        }
        return make_float3(p_R + trimR * 1.00f * D_TO_CV,
                           p_G + trimG * 0.92f * D_TO_CV,
                           p_B + trimB * 0.95f * D_TO_CV);
    }

    // the stock's grey trims (APD, D)
    float br = 0.0f;
    float bg = 0.0f;
    float bb = 0.0f;
%(grey)s

    // Exposure with the stock's grey lift, stops
    float gl = 0.0f;
%(lift)s
    float sx = exposure + gl;

    if (shadows > 0.0f || sx != 0.0f || trimR != 0.0f || trimG != 0.0f || trimB != 0.0f)
    {
        float sa = %(shadowrate).7ff * shadows;
        float st = 0.0f;
        float su = 0.0f;
        float vr = (p_R * cmax - cbase) / (1.00f * cden);
        float vg = (p_G * cmax - cbase) / (0.92f * cden);
        float vb = (p_B * cmax - cbase) / (0.95f * cden);
        float wr = vr;
        float wg = vg;
        float wb = vb;
%(chain)s
        // the move alone is added: an unmoved channel keeps its exact value
        return make_float3(p_R + (br + (vr - wr)) * 1.00f * D_TO_CV,
                           p_G + (bg + (vg - wg)) * 0.92f * D_TO_CV,
                           p_B + (bb + (vb - wb)) * 0.95f * D_TO_CV);
    }

    return make_float3(p_R + br * 1.00f * D_TO_CV,
                       p_G + bg * 0.92f * D_TO_CV,
                       p_B + bb * 0.95f * D_TO_CV);
}
"""


def menu_id(label):
    return "LS_" + label.upper().replace(" ", "_")


def write_dctl(path, rows, slider):
    legend = "\n".join("//  %2d  %-14s grey trims R/G/B %+.4f/%+.4f/%+.4f D" % (i + 1, r["label"], *r["tb"]) for i, r in enumerate(rows))
    darkest = ", ".join("%s %+.2f" % (r["stock"], r["grey_stops_off"]) for r in rows)
    if slider:
        key = lambda i, lbl: "%d" % (i + 1); off = "0"
        param = "DEFINE_UI_PARAMS(stock, Locus Stock, DCTLUI_SLIDER_INT, 0, 0, %d, 1)" % len(rows)
        uikind, uinote = "numbered int slider", ""
        lkey = ["%d" % i for i in range(len(GREY_LIFTS))]; enckey = "1"
        encparam = "DEFINE_UI_PARAMS(encoding, Encoding, DCTLUI_SLIDER_INT, 0, 0, 1, 1)"
        liftparam = "DEFINE_UI_PARAMS(greylift, Grey Lift, DCTLUI_SLIDER_INT, 0, 0, %d, 1)" % (len(GREY_LIFTS) - 1)
    else:
        key = lambda i, lbl: menu_id(lbl); off = "LS_OFF"
        ids = ", ".join(["LS_OFF"] + [key(i, r["label"]) for i, r in enumerate(rows)])
        labels = ", ".join(["Off"] + [r["label"] for r in rows])
        param = "DEFINE_UI_PARAMS(stock, Locus Stock, DCTLUI_COMBO_BOX, 0, { %s }, { %s })" % (ids, labels)
        lkey = [q[0] for q in GREY_LIFTS]; enckey = ENCODINGS[1][0]
        encparam = "DEFINE_UI_PARAMS(encoding, Encoding, DCTLUI_COMBO_BOX, 0, { %s }, { %s })" % tuple(", ".join(q[i] for q in ENCODINGS) for i in (0, 1))
        liftparam = "DEFINE_UI_PARAMS(greylift, Grey Lift, DCTLUI_COMBO_BOX, 0, { %s }, { %s })" % (", ".join(lkey), ", ".join(q[1] for q in GREY_LIFTS))
        uikind, uinote = "named menu", ("\n// If Resolve refuses the menu, regenerate with --slider for\n"
                                        "// a numbered slider (same numbers as the list above).")
    chain = "\n".join(emit_series(key(i, r["label"]), r["series"], i == 0) for i, r in enumerate(rows))
    grey = "\n".join("    %sif (stock == %s) { br = %sf; bg = %sf; bb = %sf; }"
                     % ("" if i == 0 else "else ", key(i, r["label"]), *[f32lit(v) for v in r["tb"]])
                     for i, r in enumerate(rows))
    lift = "\n".join("    %sif (stock == %s && greylift == %s) gl = %sf;" % ("else " if i or j else "", key(i, r["label"]), lkey[j], f32lit(r["lift"][j]))
                     for i, r in enumerate(rows) for j, q in enumerate(GREY_LIFTS) if q[2])
    lifttext = "\n".join("//   %-14s %s" % (r["label"], ", ".join("%s %+.3f" % (q[1], x) for q, x in zip(GREY_LIFTS, r["lift"]) if q[2])) for r in rows)
    Path(path).parent.mkdir(parents=True, exist_ok=True)   # dctl/ is not in a clone
    Path(path).write_text(dctl_dye_header(p["dye_density"] for p in v3.STOCKS.values())
                          + HEAD % {"legend": legend, "chain": chain, "grey": grey, "stockparam": param, "offkey": off,
                                  "uikind": uikind, "uinote": uinote, "darkest": darkest, "lift": lift, "lifttext": lifttext, "liftparam": liftparam, "encparam": encparam, "enckey": enckey, "shadowrate": SHADOW_RATE,
                                  "exporange": EXPOSURE_RANGE, "expooff": EXPOSURE_OFF, "seriestext": series_comments(rows)})
    return [["LS_OFF"] + [menu_id(r["label"]) for r in rows], [q[0] for q in GREY_LIFTS], [q[0] for q in ENCODINGS]]


# ---------------- plain reference ----------------
# The hand-written printer-lights transform (Locus Stock Off must equal it bit for bit),
# frozen here as the baseline the emitted file is checked against.
REFERENCE_DCTL = r"""DEFINE_UI_PARAMS(trimR, Trim R density, DCTLUI_SLIDER_FLOAT, 0.0, -0.5, 0.5, 0.001)
DEFINE_UI_PARAMS(trimG, Trim G density, DCTLUI_SLIDER_FLOAT, 0.0, -0.5, 0.5, 0.001)
DEFINE_UI_PARAMS(trimB, Trim B density, DCTLUI_SLIDER_FLOAT, 0.0, -0.5, 0.5, 0.001)

__DEVICE__ float3 transform(int p_Width, int p_Height, int p_X, int p_Y, float p_R, float p_G, float p_B)
{
    // APD -> normalized ADX16 CV (ST 2065-3 eq. 1): CV = k*APD*8000 + 1520,
    // written as CV/65535, so an APD offset lands as k*8000/65535 per channel
    const float D_TO_CV = 8000.0f / 65535.0f;
    return make_float3(p_R + trimR * 1.00f * D_TO_CV,
                       p_G + trimG * 0.92f * D_TO_CV,
                       p_B + trimB * 0.95f * D_TO_CV);
}
"""


# ---------------- C harness ----------------
HARNESS = r"""#include <math.h>
#include <stdio.h>
typedef struct { float x, y, z; } float3;
static float3 make_float3(float a, float b, float c){ float3 v={a,b,c}; return v; }
#define __DEVICE__ static
static float _fmaxf(float a, float b){ return fmaxf(a,b); }
static float _fminf(float a, float b){ return fminf(a,b); }
static float _powf(float a, float b){ return powf(a,b); }
#define DEFINE_UI_PARAMS(name, label, type, ...) float name = 0;
#define DCTLUI_SLIDER_FLOAT 0
#define DCTLUI_SLIDER_INT 0
#define DCTLUI_COMBO_BOX 0
%(enum)s
#include "%(dut)s"
%(stubs)s
int main(int argc, char** argv){
    greylift = %(liftoff)d;
    if (argc > 1) sscanf(argv[1], "%%f", &shadows);
    if (argc > 2) sscanf(argv[2], "%%f", &greylift);
    if (argc > 3) sscanf(argv[3], "%%f", &encoding);
    float s,m,a,b2,c,r,g,b;
    while (scanf("%%f %%f %%f %%f %%f %%f %%f %%f",&s,&m,&a,&b2,&c,&r,&g,&b)==8){
        stock=s; exposure=m; trimR=a; trimG=b2; trimB=c;
        float3 o=transform(0,0,0,0,r,g,b); printf("%%.9g %%.9g %%.9g\n",o.x,o.y,o.z);
    }
    return 0;
}
"""


def compile_dut(tmp, name, dctl, ids=None, has_stock=True):
    src = Path(tmp) / (name + ".c")
    src.write_text(HARNESS % {"enum": "\n".join("enum { %s };" % ", ".join(q) for q in ids or []), "liftoff": len(GREY_LIFTS) - 1, "dut": dctl,
                              "stubs": "" if has_stock else "float stock = 0, exposure = 0, shadows = 0, greylift = 0, encoding = 0;"})
    exe = Path(tmp) / name
    r = subprocess.run(["cc", "-O0", "-Wall", "-Wno-unused-function", str(src), "-o", str(exe), "-lm"],
                       capture_output=True, text=True)
    if r.returncode or r.stderr.strip():
        raise SystemExit("C compile of %s failed or warned:\n%s" % (name, r.stderr))
    return exe


def run_shadows(exe, rows, amount, lift=len(GREY_LIFTS) - 1, encoding=0):
    inp = "\n".join(" ".join("%.9g" % v for v in row) for row in rows)
    return subprocess.run([str(exe), "%.9g" % amount, str(lift), str(encoding)], input=inp, capture_output=True, text=True, check=True).stdout.split("\n")[:len(rows)]


def f32(v):
    """Round to the float32 the emitted literal and the C harness both carry."""
    return np.asarray(v, np.float32).astype(float)


def f32lit(v):
    s = "%.9g" % np.float32(v)
    return s if ("." in s or "e" in s) else s + ".0"


def rows_for(stock_id, cv, exposure, trims):
    n = len(cv)
    return np.column_stack([np.full(n, stock_id), np.broadcast_to(np.asarray(exposure, float), (n,)),
                            np.broadcast_to(np.asarray(trims, float), (n, 3)), cv])


# ---------------- 5e: cross-sensor ----------------
def sensor_error(su, sa):
    """Max |move on su - move on sa| over the channels and SENSOR_MOVES: (between the end knots, beyond them), D."""
    h = np.linspace(SERIES_LOW - 2.5, 7.0, 2501); gated = tail = 0.0
    for ku, ka in zip(su, sa):
        v = chords(h, ka[:, 0], ka[:, 1]); top = min(ku[-1, 0], ka[-1, 0])
        for ex, tr, sh in SENSOR_MOVES:
            err = np.abs(move(v, ku, ex, tr, sh) - move(v, ka, ex, tr, sh)); u = h + ex + tr / grey_slope(ka)
            sup = (h >= SERIES_LOW) & (h <= top) & (u >= SERIES_LOW) & (u <= top)
            gated = max(gated, float(err[sup].max())); tail = max(tail, float(err[~sup].max()))
    return gated, tail


# ---------------- 5c/5d coverage ----------------
def bracket_masks(e, L, n, lut):
    """CV of a set at 0 and at n stops, and the masks: layer exposure tables, cube domain, negative dye."""
    sn0 = e.L_to_scan_norm(L); sn = e.L_to_scan_norm(L * 2.0 ** n)
    lay = np.ones(len(L), bool); neg = np.ones(len(L), bool)
    for ll in (L, L * 2.0 ** n):
        hs = np.log10(np.maximum(ll, 1e-12)) + e.logH_mid
        for c in range(3):
            tab_h = e.neutral_tab[c][1]
            lay &= (hs[:, c] >= tab_h[0]) & (hs[:, c] <= tab_h[-1])
            neg &= interp_lin(hs[:, c], tab_h, e.neutral_tab[c][0]) >= 0
    dom = np.all((sn >= 0) & (sn <= 1), 1) & np.all((sn0 >= 0) & (sn0 <= 1), 1)
    return cube_lookup(lut, sn0), cube_lookup(lut, sn), dict(layer=lay, domain=dom, negdye=neg, supported=lay & dom & neg)


def stats(d):
    return [float(d.mean()), float(d.max())] if len(d) else [None, None]


def fmt(s):
    return "  n/a/ n/a " if s[0] is None else "%5.2f/%5.2f" % tuple(s)


# ---------------- 2.10 source (a) ----------------
def own_dye_apd(e):
    """Image-dye APD of the sheet Status M series on the stock's own dyes and mask, and its logH."""
    dj = json.load(open(e.p["dye_density"])); grid = e.DGRID[e.DGRID <= 798]
    dy, mask = ax.curves(dj, grid)
    sm = ax.resp(DATA / "standards" / "StatusM_ISO5-3.json", "responsivity_linear_peak1", grid)
    apr = ax.resp(DATA / "standards" / "APD_ST2065-2.json", None, grid)
    cd = json.load(open(e.p["char_curves"]))["char_curves"]
    h = np.array(cd["log_exposure"], float)
    d = np.array([[np.nan if x is None else x for x in cd["density"][ch]] for ch in "RGB"], float).T
    ok = np.isfinite(d).all(1); h, d = h[ok], d[ok]
    amt, res = ax.solve(d, sm, dy, mask)
    own = ax.dens(apr, amt, dy, mask) - ax.dens(apr, np.zeros((1, 3)), dy, mask)
    return h, own, d, float(res)


def dq(f, h_mid, n):
    """R/B correction returning the n-bracketed grey to mid: q(mid) - q(mid + n LOG2)."""
    a, b = f(np.array([h_mid])), f(np.array([h_mid + n * LOG2]))
    qa = a[0, [0, 2]] - a[0, 1]; qb = b[0, [0, 2]] - b[0, 1]
    return qa - qb


def interp_rows(h, arr):
    return lambda x: np.stack([np.interp(x, h, arr[:, c]) for c in range(3)], -1)


# ---------------- main ----------------
SENSOR_DIRS = (DATA / "cameras", DATA / "sensors")


def camera_builds():
    """The camera builds, builds/<model>/: every folder whose tables stamp a
    named sensor (`sensor: <file>` in the header, never `sensor: none`).

    Returns (checked, skipped): checked pairs each folder with the sensor file
    its tables stamp, found in data/cameras or data/sensors; skipped lists the
    folders whose stamped sensor file lies in neither (an unpublished
    experiment's own sensor, never a release archive)."""
    checked, skipped = [], []
    for d in sorted(p for p in (ROOT / "builds").iterdir() if p.is_dir() and not p.name.startswith("_")):
        stamps = set()
        for c in d.glob("*/*.cube"):
            with open(c, errors="replace") as f:
                stamps |= set(re.findall(r"sensor: (\S+)", f.read(4000)))
        named = stamps - {"none"}
        if not named:
            continue
        if len(named) > 1:
            raise SystemExit("%s: tables stamp more than one sensor: %s" % (d.relative_to(ROOT), sorted(named)))
        hits = [q / next(iter(named)) for q in SENSOR_DIRS if (q / next(iter(named))).exists()]
        if hits:
            checked.append((d, hits[0]))
        else:
            skipped.append(d)
    return checked, skipped


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--slider", action="store_true", help="numbered int slider in place of the named menu")
    args = ap.parse_args()
    rng = np.random.default_rng(20260930)
    cube_u = ROOT / "builds" / "monochrome" / CUBE_NAME
    lut = read_cube(cube_u, SZ)
    rows = []
    print("TABLE SOURCE: %s (monochrome), %d-point neutral series per stock" % (cube_u.relative_to(ROOT), N_DENSE))
    for s in v3.STOCKS:
        label = "Vision3 %s" % s
        if not label.isascii() or any(ch in label for ch in ",{}-"):
            raise SystemExit("%s: label %r cannot be a menu label" % (s, label))
        e = v3.V3SceneEngine(s, *v3.resolve_sensor("none"))
        tab = dense_table(e, lut)
        tb = f32(av.solve_apd_trims(tab["cv_mid"][None, :]))
        rows.append(dict(stock=s, label=label, e=e, tab=tab, tb=tb, grey=tb, series=stop_series(e, tab), dense=stop_series(e, tab, 0.0),
                         ap0_off=av.adx16_to_aces(tab["cv_mid"][None, :])[0],
                         grey_stops_off=float(np.log2(grey_Y(tab["cv_mid"]) / 0.18))))
    for r in rows:
        r["lift"] = [grey_lift(r, r["tab"]["cv_mid"], q[2]) for q in GREY_LIFTS]
    print("\nGREY PLACEMENT (stock's grey trims b_c; mid-grey decoded with the stock Off at neutral settings)")
    print("stock           knots R/G/B    b R/G/B D                    AP0, stock Off             Y vs 0.18")
    for r in rows:
        print("%-14s  %-11s    %+.4f/%+.4f/%+.4f      %.4f/%.4f/%.4f       %+.2f stops"
              % (r["label"], "/".join(str(len(k)) for k in r["series"]), *r["tb"], *r["ap0_off"], r["grey_stops_off"]))
    ids = write_dctl(OUT, rows, args.slider)
    report = dict(target="approximate model-based exposure compensation on the ADX16 chain",
                  cube=str(cube_u.relative_to(ROOT)), stocks={})
    fails = []

    with tempfile.TemporaryDirectory() as tmp:
        menu_path = Path(tmp) / "menu.dctl"; slider_path = Path(tmp) / "slider.dctl"
        write_dctl(menu_path, rows, False); write_dctl(slider_path, rows, True)
        exe = compile_dut(tmp, "menu", menu_path, ids)
        exe_sl = compile_dut(tmp, "slider", slider_path)
        ref_path = Path(tmp) / "reference.dctl"; ref_path.write_text(REFERENCE_DCTL)
        exe_ref = compile_dut(tmp, "reference", ref_path, has_stock=False)

        # ---- 5a ----
        print("\n5a  EMITTED C vs the double reference (Exposure, trims, Shadows 0 to 2) and vs the dense series")
        allrows = []
        for i, r in enumerate([None] + rows):
            name = r["label"] if r else "Off"
            cv, ex, tr = random_rows(r or rows[1], rng, N_RANDOM); R_ = rows_for(i, cv, ex, tr); allrows.append(R_); worst = 0.0
            for amount in (0.0, 0.01, 0.5, 1.0, 2.0):
                o = as_arr(run_shadows(exe, R_, amount))
                worst = max(worst, float((np.abs(o - node(cv, r, tr, float(np.float32(amount)), ex)) / SCALE).max()))
                if not np.all(np.isfinite(o)): fails.append("%s non-finite output" % name)
            if worst > NUM_TOL: fails.append("%s 5a APD error %.2e D" % (name, worst))
            if r is None:
                print("%-14s  %d rows, max APD err %.2e D" % (name, len(cv), worst)); continue
            cv, ex = bracket_rows(r["e"], lut); R_ = rows_for(i, cv, ex, np.zeros(3)); allrows.append(R_); o = as_arr(run_c(exe, R_))
            worst = max(worst, float((np.abs(o - node(cv, r, np.zeros(3), 0.0, ex)) / SCALE).max()))
            added = de(lab(o), lab(node(cv, dict(r, series=r["dense"]), np.zeros(3), 0.0, ex))); ins = inside(cv, ex, r["series"])
            added, beyond = float(added[ins].max()), float(added[~ins].max())
            print("%-14s  %d rows, max APD err %.2e D; brackets, max added dE2000 vs the dense series: %.3f (%d rows), beyond the end knots %.2f (%d rows)"
                  % (name, N_RANDOM, worst, added, ins.sum(), beyond, (~ins).sum()))
            if worst > NUM_TOL: fails.append("%s 5a bracket APD error %.2e D" % (name, worst))
            if added > ADDED_DE_MAX: fails.append("%s 5a added dE %.4f" % (name, added))
            report["stocks"][name] = dict(
                knots=[len(k) for k in r["series"]], dropped_knots=r["tab"]["dropped"], mid_apd=r["tab"]["apd_mid"].tolist(),
                grey_trims_emitted_D=r["tb"].tolist(), ap0_mid_at_off_defaults=r["ap0_off"].tolist(),
                grey_stops_at_off_defaults=r["grey_stops_off"], emitted_apd_err_D=worst, emitted_added_de=added, added_de_beyond_end_knots=beyond)

        # Encoding ADX10 on the same densities
        worst = 0.0
        for i, r in enumerate([None] + rows):
            cv, ex, tr = random_rows(r or rows[1], rng, 4000)
            for amount, j in ((0.0, 2), (1.0, 0), (0.0, 1)):
                a = as_arr(run_shadows(exe, rows_for(i, cv, ex, tr), amount, j))
                b = as_arr(run_shadows(exe, rows_for(i, to_adx10(cv), ex, tr), amount, j, 1))
                worst = max(worst, float((np.abs(to_adx10(a) - b) * 1023.0 / 500.0 / K).max()))
        print("  Encoding ADX10 against ADX16 on the same densities, every stock and Off: max %.2e D" % worst)
        if worst > NUM_TOL: fails.append("ADX10 differs from ADX16 by %.2e D" % worst)
        report["adx10_max_err_D"] = worst

        # the grey lift: the same move as Exposure, and the mid-grey's gain
        for i, r in enumerate(rows):
            cv, ex, tr = random_rows(r, rng, 4000); worst = 0.0; gains = []
            for j, q in enumerate(GREY_LIFTS):
                for amount in (0.0, 1.0):
                    o = as_arr(run_shadows(exe, rows_for(i + 1, cv, ex, tr), amount, j))
                    worst = max(worst, float((np.abs(o - node(cv, r, tr, amount, ex + r["lift"][j])) / SCALE).max()))
                mid = as_arr(run_shadows(exe, rows_for(i + 1, r["tab"]["cv_mid"][None, :], 0.0, np.zeros(3)), 0.0, j))
                gains.append(float(np.log2(grey_Y(mid) / 0.18)))
                if abs(gains[-1] - q[2]) > 1e-4: fails.append("%s grey lift %s gives %.4f stops" % (r["label"], q[1], gains[-1]))
            if worst > NUM_TOL: fails.append("%s grey lift error %.2e D" % (r["label"], worst))
            print("  %-14s Grey Lift %s: Exposure %s, mid-grey %s stops in Y; max APD err %.2e D"
                  % (r["label"], "/".join(q[1] for q in GREY_LIFTS), "/".join("%+.3f" % x for x in r["lift"]), "/".join("%+.4f" % x for x in gains), worst))
            report["stocks"][r["label"]]["grey_lift_stops"] = r["lift"]

        # ---- 5b ----
        print("\n5b  BEHAVIOUR (emitted C)")
        big = np.concatenate(allrows)
        same = run_c(exe, big) == run_c(exe_sl, big)
        print("  menu build vs --slider build, %d rows: %s" % (len(big), "BIT-IDENTICAL" if same else "DIFFER"))
        if not same: fails.append("menu vs slider differ")
        N = 20000
        rr = np.column_stack([np.zeros((N, 2)), rng.uniform(-TRIM_RANGE, TRIM_RANGE, (N, 3)) * (rng.random((N, 3)) < 0.5),
                              rng.uniform(0, 1, (N, 3))])
        ok = run_c(exe, rr) == run_c(exe_ref, rr)
        print("  Off vs frozen reference transform, %d random rows: %s" % (N, "BIT-IDENTICAL" if ok else "DIFFER"))
        if not ok: fails.append("Off differs from the frozen reference")
        dfl = rr.copy(); dfl[:, :5] = 0
        lines_d = run_c(exe, dfl)
        inp32 = np.array([[np.float32(float("%.9g" % v)) for v in row] for row in dfl[:, 5:8]], np.float32)
        ok = np.array_equal(as_arr(lines_d).astype(np.float32), inp32) and lines_d == run_c(exe_ref, dfl)
        print("  Off at neutral settings: %s" % ("BIT-IDENTICAL to input" if ok else "CHANGED"))
        if not ok: fails.append("Off at neutral settings changes the input")
        okg = True
        for i, r in enumerate(rows):
            d_s = dfl.copy(); d_s[:, 0] = i + 1
            d_r = dfl.copy(); d_r[:, 2:5] = r["tb"]
            okg &= run_c(exe, d_s) == run_c(exe_ref, d_r)
            ap0 = av.adx16_to_aces(as_arr(run_c(exe, rows_for(i + 1, r["tab"]["cv_mid"][None, :], 0.0, np.zeros(3)))))[0]
            gerr = float(np.abs(ap0 - 0.18).max())
            print("  %-14s at neutral settings: mid-grey AP0 %.5f/%.5f/%.5f (max |err| %.1e)" % (r["label"], *ap0, gerr))
            if gerr > GREY_TOL: fails.append("%s neutral settings place mid-grey %.1e off AP0 0.18" % (r["label"], gerr))
            report["stocks"][r["label"]]["mid_grey_ap0_at_defaults"] = ap0.tolist()
        print("  each stock at neutral settings vs frozen reference with trims = its grey trims, %d rows each: %s"
              % (N, "BIT-IDENTICAL" if okg else "DIFFER"))
        if not okg: fails.append("a stock at neutral settings differs from Off with its grey trims")

        # a knot of the tone or of its destination, each channel: the step stays under the steepest slope ratio times the separation
        for i, r in enumerate(rows):
            eps = 1e-5; worst = 0.0; rev = 0.0; nrev = 0
            for ex in (-1.3, 1.3):
                hk = np.concatenate([np.r_[k[:, 0], k[:, 0] - ex] for k in r["series"]])
                mid = np.stack([chords(hk, k[:, 0], k[:, 1]) for k in r["series"]], -1)
                a, b = (as_arr(run_c(exe, rows_for(i + 1, enc(mid + q), ex, np.zeros(3)))) for q in (-eps, eps))
                worst = max(worst, float((np.abs(a - b) / SCALE).max()))
            slopes = [np.diff(k[:, 1]) / np.diff(k[:, 0]) for k in r["series"]]; ratio = max(float(q.max() / q.min()) for q in slopes)
            cv, ex, _ = random_rows(r, rng, 4000); z = np.zeros(3); ins = inside(cv, ex, r["series"]) & (ex != 0)
            o1 = as_arr(run_c(exe, rows_for(i + 1, cv, ex, z))) - r["tb"] * SCALE
            o2 = as_arr(run_c(exe, rows_for(i + 1, o1, -ex, z))) - r["tb"] * SCALE
            rev = float((np.abs(o2 - cv) / SCALE)[ins].max())
            print("  %-14s largest step across a knot at separation 2e-05: %.2e D (limit %.2e); +Exposure then -Exposure, %d pts: %.2e D"
                  % (r["label"], worst, 2 * eps * ratio + 2e-6, int(ins.sum()), rev))
            if worst > 2 * eps * ratio + 2e-6: fails.append("%s jumps %.2e D at a knot" % (r["label"], worst))
            if rev > NUM_TOL: fails.append("%s Exposure reversal error %.2e D" % (r["label"], rev))
            report["stocks"][r["label"]].update(knot_step_D=worst, exposure_reversal_err_D=rev)

        # ---- 5f ----
        print("\n5f  SHADOWS START, RISING RAMPS, COMMENT LINES (emitted C)")
        if {k: [q.tolist() for q in v] for k, v in read_series(Path(OUT).read_text()).items()} != {menu_id(r["label"]): [q.tolist() for q in r["series"]] for r in rows}:
            fails.append("the series comment lines differ from the tables")
        for i, r in enumerate(rows):
            cv, ex, tr = random_rows(r, rng, 6000); R_ = rows_for(i + 1, cv, ex, tr); plain = as_arr(run_c(exe, R_)); same = True; fall = 0.0
            v = unenc(node(cv, r, tr, 0.0, ex)) - r["tb"]; ends = np.array([chords(np.array([SHADOW_START]), k[:, 0], k[:, 1])[0] for k in r["series"]])
            above = v > ends + 2 * NUM_TOL
            ramp = enc(np.repeat(np.linspace(r["tab"]["g"][0] - 0.2, 1.0, 4000)[:, None], 3, 1))
            for amount in (0.0, 0.05, 0.5, 1.0, 2.0):
                same &= bool(np.array_equal(as_arr(run_shadows(exe, R_, amount))[above], plain[above]))
                for x, ut in ((0.0, np.zeros(3)), (0.0, np.array([-0.5, 0.5, -0.5])), (0.0, np.array([0.5, -0.5, 0.5])), (-3.0, np.zeros(3)), (-0.7, np.zeros(3)), (1.3, np.zeros(3)), (3.0, np.zeros(3))):
                    fall = min(fall, float((np.diff(as_arr(run_shadows(exe, rows_for(i + 1, ramp, x, ut), amount)), axis=0) / SCALE).min()))
            t = np.array([-0.1, 0.05, 0.05]); o0, o1 = (as_arr(run_c(exe, rows_for(i + 1, np.stack([r["tab"]["cv_mid"], np.full(3, CV0)]), 0.0, q))) for q in (np.zeros(3), t))
            print("  %-14s trims -0.100/+0.050/+0.050 D move mid-grey by %s and the film base by %s D"
                  % (r["label"], *["/".join("%+.4f" % q for q in row) for row in (o1 - o0) / SCALE]))
            print("  %-14s from 1 stop under grey up: %s; largest fall on a rising ramp %.1e D"
                  % (r["label"], "BIT-IDENTICAL" if same else "CHANGED", fall))
            if not same: fails.append("%s 5f changes tones above its start" % r["label"])
            if fall < -2e-6: fails.append("%s 5f falls by %.1e D" % (r["label"], fall))
            report["stocks"][r["label"]]["largest_fall_D"] = fall

    # ---- 5e: cross-sensor ----
    checked, skipped = camera_builds()
    apps = [p for p, _ in checked]
    sensor_of = dict(checked)
    print("\n5e  CROSS-SENSOR (gate: max |move on the shared series - move on the camera's own| <= %.4f D between the end knots)" % SENSOR_TOL)
    print("  apparatus: %s" % ([str(p.relative_to(ROOT)) for p in apps] or "none"))
    if skipped:
        print("  skipped, sensor file in neither data/cameras nor data/sensors: %s"
              % [str(p.relative_to(ROOT)) for p in skipped])
    report["cross_sensor"] = {}
    grey_rows = []
    if not apps:
        fails.append("no per-camera build to check; build them with --sensor")
    missing = [p for p in apps if not (p / CUBE_NAME).exists()]
    for p in missing:
        fails.append("%s lacks %s" % (p.relative_to(ROOT), CUBE_NAME))
    print("  stock           apparatus                 max error D (gated)   tails (reported)   brackets returned with Exposure, mean/max dE2000")
    for p in apps:
        if p in missing:
            continue
        name = p.name
        lut_a = read_cube(p / CUBE_NAME, SZ)
        for r in rows:
            e_a = v3.V3SceneEngine(r["stock"], *v3.resolve_sensor(str(sensor_of[p])))
            ta = dense_table(e_a, lut_a); own = stop_series(e_a, ta)
            tb_a = av.solve_apd_trims(ta["cv_mid"][None, :])
            ap0_a = av.adx16_to_aces((ta["cv_mid"] + r["tb"] * SCALE)[None, :])[0]
            grey_rows.append((r["label"], name, tb_a - r["tb"], ap0_a))
            gated, tail = sensor_error(r["series"], own)
            cv, ex = bracket_rows(e_a, lut_a)
            st = stats(de(*(lab(node(cv, dict(grey=tb_a, series=q), np.zeros(3), 0.0, ex)) for q in (r["series"], own))))
            print("  %-14s  %-24s  %.5f               %.5f            %s" % (r["label"], name, gated, tail, fmt(st)))
            if gated > SENSOR_TOL:
                fails.append("%s %s 5e error %.5f D" % (r["label"], name, gated))
            report["cross_sensor"].setdefault(name, {})[r["label"]] = dict(
                max_error_D=gated, tail_max_error_D=tail, rendered_de=st, grey_balance_trims_D=tb_a.tolist(),
                own_minus_universal_grey_trims_D=(tb_a - r["tb"]).tolist(), mid_grey_ap0_under_universal=ap0_a.tolist())
    if grey_rows:
        print("  grey placement per apparatus (reported): own grey trims minus the stock's, D; its mid-grey decoded under the stock's")
        for lbl, name, dtb, ap0 in grey_rows:
            print("  %-14s  %-24s  %+.4f/%+.4f/%+.4f   AP0 %.4f/%.4f/%.4f (%+.3f stops max)"
                  % (lbl, name, *dtb, *ap0, float(np.abs(np.log2(ap0 / 0.18)).max())))

    # ---- 5c/5d: brackets (reported), monochrome ----
    print("\n5c/5d  EXPOSURE BRACKETS (reported; goal mean <= %.0f, max <= %.0f dE2000; '!' = Exposure misses the goal); CC24 rows" % GOAL)
    print("stock           n   sup/layer/domain/negdye   equal lights   gain mean/max  Exposure mean/max")
    for r in rows:
        e, tb = r["e"], r["tb"]
        rep = []
        for n in NS:
            cvg = cube_lookup(lut, e.L_to_scan_norm(np.full((1, 3), 2.0 ** n)))[0]
            pl = brentq(lambda t: grey_Y(cvg + (tb + t) * SCALE) - 0.18, -2, 2)
            gain = 0.18 / grey_Y(cvg + tb * SCALE)
            for sname, L in bracket_sets(e):
                cv0, cv, mk = bracket_masks(e, L, n, lut)
                sup = mk["supported"]
                ref = lab(cv0[sup] + tb * SCALE)
                outs = [lab(cv[sup] + (tb + pl) * SCALE),
                        colour.XYZ_to_Lab(av.aces_to_xyz_d65(av.adx16_to_aces(cv[sup] + tb * SCALE)) * gain, av.D65),
                        lab(node(cv[sup], r, np.zeros(3), 0.0, -float(n)))]
                cells = [stats(de(o, ref)) for o in outs]
                miss = cells[2][0] is not None and (cells[2][0] > GOAL[0] or cells[2][1] > GOAL[1])
                cnt = [int(sup.sum())] + [int((~mk[k]).sum()) for k in ("layer", "domain", "negdye")]
                if sname == "CC24":
                    print("%-14s %+d   %3d/%3d/%3d/%3d           %s   %s   %s%s" % (r["label"], n, *cnt, *map(fmt, cells), "!" if miss else ""))
                rep.append(dict(set=sname, n=n, pl_offset=pl, aces_gain=gain, total=len(L), supported=cnt[0], outside_layer_tables=cnt[1],
                                outside_cube_domain=cnt[2], negative_dye=cnt[3], pl=cells[0], gain=cells[1], exposure=cells[2], goal_met=not miss))
        report["stocks"][r["label"]]["brackets"] = rep

    # ---- 2.10: source comparisons (reported) ----
    print("\nTABLE SOURCES: R/B correction dq_c(n) = q_c(mid) - q_c(mid + n log2), D  (b dense cube table, a own-dye APD, c Annex C)")
    print("stock           n    b R/B              a R/B              c R/B")
    for r in rows:
        e, tab = r["e"], r["tab"]
        fb = lambda x: at_logH(tab, x)
        h_a, own, d_sheet, res = own_dye_apd(e)
        fa = interp_rows(h_a, own)
        fc = None
        if r["stock"] in ANNEX_KEYS:
            A = ax.ANNEX[ANNEX_KEYS[r["stock"]]]
            fc = interp_rows(h_a, d_sheet @ np.array(A["matrix"]).T + np.array(A["offset"]))
        src = []; mba = mbc = 0.0
        for n in NS:
            b = dq(fb, e.logH_mid, n); a = dq(fa, e.logH_mid, n)
            c = dq(fc, e.logH_mid, n) if fc else None
            mba = max(mba, float(np.abs(b - a).max()))
            if c is not None:
                mbc = max(mbc, float(np.abs(b - c).max()))
            print("%-14s %+d   %+.4f/%+.4f    %+.4f/%+.4f    %s"
                  % (r["label"], n, b[0], b[1], a[0], a[1], ("%+.4f/%+.4f" % (c[0], c[1])) if c is not None else "not in Annex C"))
            src.append(dict(n=n, b=b.tolist(), a=a.tolist(), c=c.tolist() if c is not None else None))
        print("%-14s max |b-a| %.4f D   max |b-c| %s   (own-dye neutral solve resid %.4f D)"
              % (r["label"], mba, ("%.4f D" % mbc) if fc else "not in Annex C", res))
        report["stocks"][r["label"]]["sources"] = dict(rows=src, max_b_minus_a=mba,
                                                       max_b_minus_c=mbc if fc else None, own_dye_solve_resid=res)

    REPORT.parent.mkdir(parents=True, exist_ok=True)
    REPORT.write_text(json.dumps(report, indent=1, default=float) + "\n")
    print("\nwrote %s (%s)" % (OUT.relative_to(ROOT), "slider" if args.slider else "named menu"))
    print("report %s" % REPORT.relative_to(ROOT))
    if fails:
        raise SystemExit("ACCEPTANCE FAILED:\n  " + "\n  ".join(fails))
    print("ACCEPTANCE: 5a, 5b, 5e and 5f pass on every stock")


if __name__ == "__main__":
    main()
