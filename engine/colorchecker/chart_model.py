#!/usr/bin/env python3
"""ColorChecker calibration: the chart's spectral exposure model, the Print Adjustment Locus curve parser and the
corner homography, shared by the route-neutral core and both routes.

Reference set (no reflectance of the chart on the roll is measured): colour-science `babel_average` (BabelColor average,
380-730 nm, 10 nm) and `cc_ohta` (380-780 nm, 5 nm), both measured on production before November 2014. The two sets
are scenarios; they do not bound the spectra of the chart on the roll.

Exposure model, per patch p and film layer l, illuminant S, linear layer sensitivity s_l (10 ** the datasheet
log sensitivity) and transmission T:
    D_l(p) = log10 integral(S T rho_p s_l) - log10 integral(S T rho_N5 s_l)
Light cases: REFS x ILLUMS x CUTS, central case CASES[IC]. A layer's sensitivity is zero outside its traced support,
except an untraced band where the sheet starts drawing above 380 nm (untraced_bands, extend_sens); tail_fill gives the
fleet-cap alternatives beyond a traced curve.

Model(stock): the C-41 sheet model of sheet_model.Sheet through the a7R III Status M cube.
"""
import json, re, sys, warnings
from pathlib import Path
import numpy as np
import colour
from scipy.optimize import least_squares

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT)); sys.path.insert(0, str(ROOT / "engine" / "c41"))
from engine.common.spectral import resample                         # noqa: E402
from sheet_model import Sheet, statusm, DMAX                          # noqa: E402
from neutral_locus import K_MID                                      # noqa: E402
import portra_stocks as _ps                                          # noqa: E402
import locus_follow_dctl as lf                                       # noqa: E402

DATA = ROOT / "data"


SENSOR = "Sony_ILCE-7RM3"


WL = np.arange(380, 701, 1.0)


REFS = ("babel_average", "cc_ohta")


ILLUMS = ("D50", "D55", "D65")


CUTS = (380.0, 400.0)


CASES = [(r, i, c) for r in REFS for i in ILLUMS for c in CUTS]


CENTRAL = ("babel_average", "D55", 380.0)


IC = CASES.index(CENTRAL)


N5 = 21                                   # 0-based index of 'neutral 5 (.70 D)'


ANCHOR_TOL_D = 1e-3                       # N5 anchor residual above this -> frame not predicted


DRAWN_TOL_NM = 2.0                        # a curve starting within this of where the sheet starts drawing is cut by the drawing


DRAWN_MIN_REL = 0.10                      # ...and only when its first traced value is at least this share of the layer's traced peak


BAND_MODES = ("prior", "zero", "fleet_min", "fleet_max", "hold")


LAYERS = ("cyan", "magenta", "yellow")


def chart_spectra(name):
    sds = colour.SDS_COLOURCHECKERS[name]
    names = list(sds)
    R = np.stack([resample(sds[n].wavelengths, sds[n].values, WL) for n in names])
    return names, R


def sens_file(stem):
    return json.load(open(DATA / "films" / ("%s_spectral_sensitivity.json" % stem)))


def traced_sensitivity(stem, layer, d=None):
    """(wavelengths, linear sensitivity) of one layer from its first to its last traced sample.

    Every sensitivity file carries a contiguous 1 nm wavelength grid. A JSON null inside the traced span marks a stretch
    where the curve falls below the chart floor; it is a bracket [0, floor] and is never bridged by interpolation, so
    the loader sets it to zero. Nulls before the first and after the last traced sample lie outside the support and are
    dropped."""
    d = sens_file(stem) if d is None else d
    w = np.array(d["wavelength_nm"], float)
    v = np.array([np.nan if x is None else 10.0 ** x for x in d["log_sensitivity"][layer]])
    m = np.flatnonzero(np.isfinite(v))
    i0, i1 = m[0], m[-1]
    return w[i0:i1 + 1], np.where(np.isfinite(v[i0:i1 + 1]), v[i0:i1 + 1], 0.0)


def layer_sens(stock_stem):
    out = []
    d = sens_file(stock_stem)
    for layer in LAYERS:                                         # R, G, B order
        w, v = traced_sensitivity(stock_stem, layer, d)
        out.append(resample(w, v, WL))
    return np.stack(out)


# ---------------- sensitivity outside the traced span ----------------
def untraced_bands(stem):
    """{layer: first traced nm} for the layers whose curve the sheet cuts where it starts drawing.

    The sensitivity file records where the sheet starts drawing its curves (curves_drawn_from_nm; three of the four Fuji
    sheets (Fujifilm 200, Fujifilm 400, Superia Premium 400) draw from 400 nm inside a frame that starts near 380 nm). A
    layer counts when its first traced sample lies within DRAWN_TOL_NM of that start, above WL[0], and its first traced
    value is at least DRAWN_MIN_REL of the layer's traced peak: a curve cut by the drawing starts high, a curve that
    reaches the floor near the drawing start does not. The band [WL[0], first) of such a layer carries no data at a value
    the film keeps below it. The detection covers only curves the sheet cuts where it starts drawing. Curves that end
    elsewhere (Fuji curves end in mid-air about 1.5 decades below peak; Kodak curves end on or above the axis floor) are
    tails, zero in the model and reported through the tail alternatives."""
    d = sens_file(stem)
    start = d.get("curves_drawn_from_nm")
    out = {}
    if start is None or start <= WL[0]:
        return out
    for layer in LAYERS:
        w, v = traced_sensitivity(stem, layer, d)
        first = float(w[0])
        if WL[0] < first <= start + DRAWN_TOL_NM and v[0] >= DRAWN_MIN_REL * v.max():
            out[layer] = first
    return out


def registry_stems():
    """Sorted datasheet stems of the C-41 registry (the stock_stem rule of route_c41)."""
    return sorted({v["curves_json"].split("_datasheet_curves")[0] for v in _ps.STOCKS.values()})


def fleet_taper(layer, first, exclude_stem):
    """(reference stems, ratios (n_ref, n_band)): each reference stock's traced sensitivity on WL below first over its
    own value at first.

    References: every registry stock with sensitivity data whose curve of that layer is traced continuously from
    WL[0] + 1 nm or below through first, other than exclude_stem. Every such C-41 curve falls below 400 nm (the
    format's UV-absorbing top layer and gelatin): the references are chosen on that physical ground, never by
    manufacturer."""
    g = WL[WL < first]
    stems, rows = [], []
    for st in registry_stems():
        if st == exclude_stem or not (DATA / "films" / ("%s_spectral_sensitivity.json" % st)).is_file():
            continue
        wm, vm = traced_sensitivity(st, layer)
        if wm.min() > WL[0] + 1.0 or wm.max() < first:
            continue
        rows.append(np.interp(g, wm, vm) / np.interp(first, wm, vm))
        stems.append(st)
    return stems, np.array(rows)


def extend_sens(sens, stem, mode="prior"):
    """(sens (3, n) on WL with each untraced band filled, {layer: description}).

    prior: the first traced value times the references' median fall-off (a chosen prior under hard constraint 1; the
    report carries its alternatives end to end). zero: no sensitivity (the traced data alone). fleet_min, fleet_max: the
    references' lowest and highest ratio per wavelength. hold: the first traced value held flat."""
    if mode not in BAND_MODES:
        raise ValueError("band mode %r not in %s" % (mode, BAND_MODES))
    out = np.array(sens, float).copy()
    info = {}
    for layer, first in untraced_bands(stem).items():
        i = LAYERS.index(layer)
        band = WL < first
        v0 = float(np.interp(first, WL, sens[i]))
        stems, Rr = fleet_taper(layer, first, stem)
        if not stems:
            raise SystemExit("ABORT: no reference stock traces the %s layer below %g nm; the untraced band of %s has no prior"
                             % (layer, first, stem))
        r = dict(prior=np.median(Rr, 0), zero=np.zeros(band.sum()), fleet_min=Rr.min(0), fleet_max=Rr.max(0),
                 hold=np.ones(band.sum()))[mode]
        out[i, band] = v0 * r
        info[layer] = dict(first_traced_nm=first, mode=mode, references=stems,
                           ratio_at_380=dict(median=float(np.median(Rr[:, 0])), min=float(Rr[:, 0].min()),
                                             max=float(Rr[:, 0].max())))
    return out, info


def fleet_cap(stem, layer, edge, side, references=None):
    """(reference stems, cap (len(WL),)): the fleet cap of a tail of one layer of stock stem beyond its traced edge.

    side "short": wavelengths below edge; "long": above edge; every other entry of cap is 0. For a tail wavelength l,
    cap(l) = min(1, max over reference stocks k of s_k(l) / s_k(edge)); references are the stems in `references`
    (default registry_stems(), the C-41 stocks) with a sensitivity file, other than stem, whose traced support of the
    layer covers both l and edge; 0 where none covers l. No slope is extrapolated."""
    tail = (WL < edge) if side == "short" else (WL > edge)
    ratios, stems = [], []
    for st in (registry_stems() if references is None else references):
        if st == stem or not (DATA / "films" / ("%s_spectral_sensitivity.json" % st)).is_file():
            continue
        wm, vm = traced_sensitivity(st, layer)
        cover = (wm.min() <= np.minimum(WL, edge)) & (wm.max() >= np.maximum(WL, edge)) & tail
        if not cover.any():
            continue
        r = np.interp(WL, wm, vm) / np.interp(edge, wm, vm)
        ratios.append(np.where(cover, r, np.nan)); stems.append(st)
    cap = np.zeros(len(WL))
    if ratios:
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", RuntimeWarning)
            m = np.nanmax(np.array(ratios), 0)
        cap = np.where(np.isfinite(m), np.minimum(1.0, m), 0.0)
    return stems, cap


def tail_fill(stem, side, references=None):
    """{layer: (edge nm, fill (len(WL),), reference stems)} of the fleet-capped tails beyond the traced ends of a stock.

    side "short": every layer whose traced support starts above WL[0], other than an untraced-band layer (the band has its
    own modes); fill = s(edge) * cap on [WL[0], edge). side "long": every layer whose support ends below WL[-1]; fill
    on (edge, WL[-1]]. Layers without a tail are absent. `references` is passed to fleet_cap."""
    out = {}
    bands = untraced_bands(stem)
    d = sens_file(stem)
    for layer in LAYERS:
        w, v = traced_sensitivity(stem, layer, d)
        if side == "short":
            if not w[0] > WL[0] or layer in bands:
                continue
            edge, v0 = float(w[0]), float(v[0])
        else:
            if not w[-1] < WL[-1]:
                continue
            edge, v0 = float(w[-1]), float(v[-1])
        stems, cap = fleet_cap(stem, layer, edge, side, references)
        out[layer] = (edge, v0 * cap, stems)
    return out


def illum(name):
    sd = colour.SDS_ILLUMINANTS[name]
    return resample(sd.wavelengths, sd.values, WL)


def deltas(R, sens, S, cut, T=None, extra=None):
    """D_l(p): (24, 3) per-layer log exposure relative to N5.

    extra (24, 3), optional: exposure added before the logarithm and the N5 normalisation (light outside the WL grid)."""
    w = S * (WL >= cut) * (1.0 if T is None else T)
    X = R @ (sens * w).T
    E = np.log10(X if extra is None else X + extra)
    return E - E[N5]


# ---------------- C-41 chart model ----------------
class Model:
    def __init__(self, stock, dye_json=None, band="prior"):
        self.sheet = Sheet(stock, SENSOR, dye_json)
        self.cube = ROOT / "builds" / SENSOR / "c41" / ("%s_StatusM.cube" % self.sheet.cube_prefix)
        self.sens_traced = layer_sens(self.sheet.stem)
        self.sens = extend_sens(self.sens_traced, self.sheet.stem, band)[0]
        self.lo, self.hi = float(self.sheet.lh[0]), float(self.sheet.lh[-1])

    def M(self, logE3):
        return statusm(self.sheet.scan(np.atleast_2d(logE3)), self.cube)

    def inside(self, logE):
        return np.all((logE >= self.lo) & (logE <= self.hi), -1)

    def kmid_logh(self):
        g = self.M(np.repeat(self.sheet.lh[:, None], 3, 1))[:, 1]
        k = np.r_[True, g[1:] > np.maximum.accumulate(g)[:-1]]
        return float(np.interp(K_MID * DMAX, g[k], self.sheet.lh[k]))

    def anchor(self, m_n5, a0):
        a0 = np.clip(a0, self.lo + 1e-6, self.hi - 1e-6)
        r = least_squares(lambda a: self.M(a)[0] - m_n5, a0, bounds=(self.lo, self.hi))
        ok = (np.abs(r.fun).max() <= ANCHOR_TOL_D) and np.all((r.x > self.lo + 1e-6) & (r.x < self.hi - 1e-6))
        return r.x, bool(ok), float(np.abs(r.fun).max())



# ---------------- Print Adjustment Locus curves ----------------
DCTL = ROOT / "dctl" / "output" / "Print Adjustment.dctl"


# ---------------- Print Adjustment curves ----------------
_LEGEND = re.compile(r"^//\s+(\d+)\s+(\S+)\s+(\d+) knots, support k (-?\d+\.\d+)-(-?\d+\.\d+)\s*$", re.M)


_CLAMP = re.compile(r"h = _fminf\(_fmaxf\(x, (-?\d+\.\d+)f\), (-?\d+\.\d+)f\);")


_SEG = re.compile(r"(?:if \(h <= (-?\d+\.\d+)f\) )?\{ hr = (-?\d+\.\d+)f \+ \(h ([+-]) (\d+\.\d+)f\) \* "
                  r"(-?\d+\.\d+e[+-]\d+)f; hb = (-?\d+\.\d+)f \+ \(h [+-] \d+\.\d+f\) \* (-?\d+\.\d+e[+-]\d+)f; \}")


_CURVES = {}


def parse_dctl(path=None):
    """{stem: dict(curve, n_knots, support, ordinal, clamp, segs)} from the shipped Print Adjustment DCTL.

    The comment table maps ordinal -> stem, knot count and support. Each `if (stock == LS_<STEM>)` block holds the
    clamp line (g[0], g[-1]) and one line per segment (g[i], R[i], B[i], slopes); the last knot's R and B follow
    from the last segment's slope. The Contrast stage's basis block for the same stock carries no clamp line and is
    skipped. Raises ValueError when a block disagrees with the comment table."""
    path = Path(path) if path else DCTL
    key = str(path)
    if key in _CURVES:
        return _CURVES[key]
    text = path.read_text()
    out = {}
    for ordinal, stem, nk, s0, s1 in _LEGEND.findall(text):
        blks = [b.group(1) for b in re.finditer(r"stock == LS_%s\)\s*\{(.*?)\n\s*\}" % re.escape(stem.upper()),
                                                text, re.S) if _CLAMP.search(b.group(1))]
        if len(blks) != 1:
            raise ValueError("%s: %d locus blocks in the DCTL" % (stem, len(blks)))
        body = blks[0]
        cl = _CLAMP.search(body)
        segs, g, R, B = [], [], [], []
        for upper, r0, sign, gabs, sr, b0, sb in _SEG.findall(body):
            gi = float(gabs) if sign == "-" else -float(gabs)
            segs.append((float(upper) if upper else None, gi, float(r0), float(sr), float(b0), float(sb)))
            g.append(gi); R.append(float(r0)); B.append(float(b0))
        if not cl or not segs:
            raise ValueError("%s: block does not parse" % stem)
        lo, hi = float(cl.group(1)), float(cl.group(2))
        dg = hi - g[-1]
        g.append(hi); R.append(R[-1] + dg * segs[-1][3]); B.append(B[-1] + dg * segs[-1][5])
        if abs(g[0] - lo) > 1e-9 or len(g) != int(nk):
            raise ValueError("%s: %d knots parsed (clamp low %g vs g[0] %g), comment table says %s"
                             % (stem, len(g), lo, g[0], nk))
        if abs(g[0] - float(s0)) > 6e-5 or abs(g[-1] - float(s1)) > 6e-5:
            raise ValueError("%s: support %g-%g differs from comment table %s-%s" % (stem, g[0], g[-1], s0, s1))
        for i, s in enumerate(segs[:-1]):
            if abs(s[0] - g[i + 1]) > 1e-6:
                raise ValueError("%s: segment %d upper bound %g differs from knot %g" % (stem, i, s[0], g[i + 1]))
        out[stem] = dict(curve=lf.Curve(g, R, B), n_knots=len(g), support=(g[0], g[-1]), ordinal=int(ordinal),
                         clamp=(lo, hi), segs=segs)
    if not out:
        raise ValueError("no stocks parsed from %s" % path)
    _CURVES[key] = out
    return out



# ---------------- corner homography ----------------
# ---------------- geometry ----------------
def apply_h(H, pts):
    pts = np.atleast_2d(np.asarray(pts, float))
    ph = np.c_[pts, np.ones(len(pts))] @ np.asarray(H, float).T
    return ph[:, :2] / ph[:, 2:3]


def _normalise(pts):
    c = pts.mean(0)
    s = np.sqrt(2.0) / np.sqrt(((pts - c) ** 2).sum(1)).mean()
    return np.array([[s, 0, -s * c[0]], [0, s, -s * c[1]], [0, 0, 1.0]])


def dlt_homography(src, dst):
    """Homography src -> dst from >= 4 correspondences (normalised DLT)."""
    src = np.asarray(src, float); dst = np.asarray(dst, float)
    Ts, Td = _normalise(src), _normalise(dst)
    s, d = apply_h(Ts, src), apply_h(Td, dst)
    A = []
    for (x, y), (u, v) in zip(s, d):
        A.append([-x, -y, -1, 0, 0, 0, u * x, u * y, u])
        A.append([0, 0, 0, -x, -y, -1, v * x, v * y, v])
    H = np.linalg.svd(np.array(A))[2][-1].reshape(3, 3)
    H = np.linalg.inv(Td) @ H @ Ts
    return H / H[2, 2]

