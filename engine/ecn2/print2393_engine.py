#!/usr/bin/env python3
"""Vision3 negative printed on KODAK VISION Premier 2393 and projected: the primary
ECN-2 route. Display-ready, with no ACES stage. An exact match to a real 2393 print is
not the primary aim: the data sheet sets the starting point, and the black level, the deep
shadows and the SDR brightness are adjusted for a good picture on a display.

    python3 engine/ecn2/print2393_engine.py [--sensor <camera>]

One run writes the pair of one scanner into builds/monochrome/ecn2/ or
builds/<Body>/ecn2/:
    Vision3 to 2393 Print.cube        one table for the four stocks
    Printer Lights 2393.dctl          the lights, with each stock's neutral series as
                                      THIS scanner reads it
The two belong together: the series of two cameras differ by up to 0.06 D at the ends.

Resolve chain (node 3 never without node 2: node 2 writes the cube's own input scale):
    1  Preshaper 3.3.dctl
    2  Printer Lights 2393.dctl           Stock = the roll's stock; Print = SDR or HDR
    3  Vision3 to 2393 Print.cube         tetrahedral
    4  Projector Lamp PQ.dctl             HDR only (hand-written): Lamp = nits of clear film
       Print Black SDR.dctl               SDR only, optional (hand-written)

Cube, per node: scan density over base -> family dye amounts (Gauss-Newton under
LED x sensor x 10^-Dmin) -> negative spectral density -> 2393 layer exposures (three
printer beams through the negative) -> 2393 dye amounts (the three Status A curves of
the sheet solved together) -> projected XYZ against CLEAR FILM -> CAT02 to D65 ->
Display P3, sRGB-encoded, clipped to 0..1.
Input scale: (scan density + FLOOR) / (DMAX + FLOOR). The room under the base
belongs to the printer lights: a negative density there is a stronger light, and the
unmix lets the dyes go below zero to carry it.

Node 2, per channel, on the stock's own neutral series S (scan density against
stops from 18 % grey), h = S^-1(density):
    h' = toe(h + Exposure);  density' = density + S(h') - S(h) + trims + print light
  * Exposure is a camera-exposure correction, not a printer light. Each channel
    reads its own curve. Outside -4.5..+7 stops S goes on straight.
  * Shadows eases h below 1 stop under grey: x = -1 - h', h'' = -1 - (1 - exp(-A x)) / A.
    It follows Exposure in stops, so a corrected frame gets a normal frame's shadows,
    and a neutral stays on the series. A puts the film base, median of the four
    stocks, at L* 2.5 of the SDR print (the C-41 papers' film black: 1.9-3.2). The HDR
    print has one A per stock, which puts the lowest channel of its film base at BLACK, the
    light that Projector Lamp PQ.dctl subtracts. Shadows under 1 needs a lower Black there.
  * Trims: each is the camera-exposure shift worth that density at mid-grey, so it fades
    out at the film base, which needs no colour correction. Stock Off: plain density.
  * Print: SDR prints 18 % grey neutral at Y 0.18 of clear film; HDR adds one fixed
    light that prints it neutral at the brightness of the LAD aim (0.107), for a
    strong lamp. Against the LAD aim, the SDR print has about 16 % less mid-tone contrast
    and 15 % less ColorChecker saturation.

What the sheets do not give is one point of a bracket (BASE against ALTS; the run prints
the highlight tint for each): the printer kernel, the lamp, light below 402 nm, the
minimum density and the projector.

Choices, not measurements: both print levels, clear film as display white (the
film's warm base tint goes), neutral grey against clear film, Shadows, the
base of the bracket. The highlight tint is the two films' slopes parting in the print's toe plus the balance point. The cube keeps the print's own black; node 4 subtracts it.
Not measured: any part of it. The sheets are the only source.
"""
import argparse, contextlib, io, json, re, shutil, subprocess, sys, tempfile
from pathlib import Path
import numpy as np
import colour
from scipy.optimize import brentq

ROOT = Path(__file__).resolve().parents[2]; DATA = ROOT / "data"; BUILDS = ROOT / "builds"
sys.path.insert(0, str(ROOT))
from engine.common.lut import read_cube, tetralerp_unit
from engine.common.spectral import resample, resample_dye, cube_credit, dctl_credit, dye_stamp
from engine.ecn2 import v3_scene_engine as V

CUBE_NAME, DCTL_NAME = "Vision3 to 2393 Print.cube", "Printer Lights 2393.dctl"

DMAX, FLOOR, SZ, GREY_Y, HDR_Y = 3.30, 0.30, 65, 0.18, 0.107
BLACK = 0.0005                                           # of clear film, HDR; a choice, equal to the constant in Projector Lamp PQ.dctl
BLACK_SDR = 0.0021                                       # the same for Print Black SDR.dctl; under the film base of every stock
STOCKS = [("50D", "Vision3 50D"), ("250D", "Vision3 250D"), ("200T", "Vision3 200T"), ("500T", "Vision3 500T")]
D65 = colour.xy_to_XYZ(np.array([0.3127, 0.3290]))
XYZ2P3 = np.array(colour.RGB_COLOURSPACES["P3-D65"].matrix_XYZ_to_RGB)


LAYERS = ("cyan", "magenta", "yellow")
LAD = np.array([1.09, 1.06, 1.03])
VG = np.arange(380.0, 750.0, 1.0)                      # print densitometry and viewing grid
PG = np.arange(358.0, 729.0, 1.0)                      # printing grid (2393 sensitivity support)
BASE = dict(kernel="additive", lamp=3200.0, uv="truncate", dmin="toe", projector="5400K")
ALTS = dict(kernel="ideal", lamp=2850.0, uv="hold", dmin="residual", projector="D65")


def planck(wl, kelvin):
    lam = wl * 1e-9
    p = lam ** -5 / (np.exp(1.438777e-2 / (lam * kelvin)) - 1.0)
    return p / p.max()


# ---------------------------------------------------------------- the 2393 sheet
PF = json.loads((ROOT / "data" / "films" / "Kodak2393_print_film.json").read_text())

dye_wl = np.array(PF["visual_neutral"]["wavelength_nm"], float)
DYE = np.stack([np.interp(VG, dye_wl, PF["layers"][l]["dye"]["density"]) for l in LAYERS])
NEUTRAL = np.interp(VG, dye_wl, PF["visual_neutral"]["density"])
RESID = NEUTRAL - DYE.sum(0)

sa = json.loads((ROOT / "data" / "standards" / "StatusA_ISO5-3.json").read_text())
prod = sa["log10_spectral_products_as_published"]
SA = []
for key in ("red", "green", "blue"):
    w = np.array(sorted(int(k) for k in prod[key]), float)
    v = 10.0 ** (np.array([prod[key][str(int(x))] for x in w]) - 5.0)
    SA.append(np.interp(VG, w, v, left=0.0, right=0.0))
SA = np.stack(SA)
SA /= SA.sum(1, keepdims=True)

cm = json.loads((ROOT / "data" / "standards" / "CIE1931_2deg_CMFs.json").read_text())
CMF = np.stack([np.interp(VG, cm["wavelength_nm"], cm[k]) for k in ("x_bar", "y_bar", "z_bar")])

HD_LOGE = np.array(PF["layers"]["cyan"]["hd"]["logE"], float)
HD = np.stack([PF["layers"][l]["hd"]["statusA_density"] for l in LAYERS], axis=1)   # (n, RGB)

SENS = []                                              # linear, zero outside the trace
for l in LAYERS:
    s = PF["layers"][l]["sensitivity"]
    w, v = np.array(s["wavelength_nm"], float), np.array(s["log_sensitivity"], float)
    SENS.append(np.where((PG >= w[0]) & (PG <= w[-1]), 10.0 ** np.interp(PG, w, v), 0.0))
SENS = np.stack(SENS)


def status_a(dens):
    """Status A (R, G, B) of spectral densities (n, VG)."""
    return -np.log10(np.clip(10.0 ** -np.atleast_2d(dens) @ SA.T, 1e-14, None))


def projector(name):
    if name == "D65":
        return colour.SDS_ILLUMINANTS["D65"].copy().align(colour.SpectralShape(380, 749, 1)).values
    return planck(VG, 5400.0)


# ---------------------------------------------------------------- print film
class Print:
    """2393 from the sheet: D-min spectrum, per-layer amount tables."""

    def __init__(self, dmin_mode):
        if dmin_mode == "residual":
            self.k = 1.0
        else:                                          # least squares on the first sample
            ks = np.linspace(0.3, 1.2, 901)
            err = [np.sum((status_a(k * RESID)[0] - HD[0]) ** 2) for k in ks]
            self.k = float(ks[int(np.argmin(err))])
        self.dmin = self.k * RESID
        self.dmin_status_a = status_a(self.dmin)[0]
        S = status_a(np.eye(3) @ DYE).T                # column l = Status A of unit dye l
        amt = (HD - self.dmin_status_a) @ np.linalg.inv(S).T
        for _ in range(60):
            amt = np.clip(amt - self._step(amt, HD), -0.5, 14.0)
        self.amt = amt
        self.solve_resid = float(np.max(np.abs(status_a(amt @ DYE + self.dmin) - HD)))
        self.negative_rows = int((amt < 0).any(1).sum())
        self.tab = []
        for j in range(3):                             # strictly increasing in amount
            a, keep, m = amt[:, j], np.zeros(len(amt), bool), np.inf
            for i in range(len(a) - 1, -1, -1):
                if a[i] < m - 1e-9:
                    keep[i], m = True, a[i]
            self.tab.append((HD_LOGE[keep], a[keep]))
        self.logE_d1 = np.array([np.interp(1.0, HD[:, j], HD_LOGE) for j in range(3)])

    def _step(self, amt, target):
        T = 10.0 ** -(amt @ DYE + self.dmin)
        integ = T @ SA.T
        J = np.einsum("nl,il,jl->nij", T, SA, DYE) / integ[:, :, None]
        r = -np.log10(np.clip(integ, 1e-14, None)) - target
        return np.linalg.solve(J, r[:, :, None])[:, :, 0]

    def amounts_for_status_a(self, target):
        a = np.ones((1, 3))
        for _ in range(60):
            a = a - self._step(a, np.atleast_2d(target))
        return a[0]

    def amounts(self, logE):
        """Layer log exposures (n, 3) -> amounts; clamped at the table ends.
        Returns (amounts, samples clamped low, samples clamped high)."""
        logE = np.atleast_2d(logE)
        out = np.stack([np.interp(logE[:, j], *self.tab[j]) for j in range(3)], axis=1)
        lo = int(sum((logE[:, j] < self.tab[j][0][0]).sum() for j in range(3)))
        hi = int(sum((logE[:, j] > self.tab[j][0][-1]).sum() for j in range(3)))
        return out, lo, hi

    def logE_of(self, amt):
        return np.array([np.interp(amt[j], self.tab[j][1], self.tab[j][0]) for j in range(3)])

    def density(self, amt):
        return np.atleast_2d(amt) @ DYE + self.dmin


BEAMS = np.stack([PG < 500.0, (PG >= 500.0) & (PG < 600.0), PG >= 600.0])   # B, G, R


# ---------------------------------------------------------------- family negative
DJ = DATA / "films" / "Vision3_dye_density.json"
_j = json.loads(DJ.read_text()); _fc = _j["shared_full_curves"]; _wl = np.array(_fc["wavelength_nm"], float)
_nan = lambda v: np.array([np.nan if x is None else x for x in v], float)
_v = {k: _nan(_fc[k]) for k in LAYERS}; _m = [_wl[~np.isnan(_v[k])] for k in LAYERS]
NG = np.arange(np.ceil(max(400., min(m.min() for m in _m))), np.floor(min(800., max(m.max() for m in _m))) + 1, 1.)
NDYE = np.stack([resample_dye(_wl[~np.isnan(_v[k])], _v[k][~np.isnan(_v[k])], NG) for k in LAYERS])
_md = _j["minimum_density"]; _mw = np.array(_md["wavelength_nm"], float); _mv = _nan(_md["density"])
NDMIN = resample(_mw[~np.isnan(_mv)], _mv[~np.isnan(_mv)], NG)
_raw = (DATA / "equipment" / "film_scanner_SPD_combined.csv").read_text().strip().splitlines()
_h = _raw[0].split(","); _d = np.array([[float(x) for x in r.split(",")] for r in _raw[1:]])
LED = [resample(_d[:, 0], _d[:, _h.index(n)], NG) for n in ("R100_G0_B0", "R0_G100_B0", "R0_G0_B100")]


def phi_of(sensor):
    path, _ = V.resolve_sensor(sensor)
    if path is None: S = [1.0] * 3
    else:
        ct = Path(path).read_text()
        arr = lambda k: np.array([float(x) for x in re.findall(r'-?\d+\.?\d*(?:[eE][-+]?\d+)?',
                    re.search(k + r'"?\s*:\s*\[([0-9eE.,\s\\-]*?)\]', ct).group(1))])
        S = [resample(arr("ssf_bands"), arr(k), NG) for k in ("red_ssf", "green_ssf", "blue_ssf")]
    p = np.stack([LED[i] * S[i] for i in range(3)]) * 10.0 ** -NDMIN
    return p / p.sum(1, keepdims=True)


def unmix(PHI, scan):
    """Family dye amounts whose density under PHI equals `scan` (n, 3)."""
    g = np.array(np.meshgrid(*[np.linspace(0, 2, 9)] * 3, indexing="ij")).reshape(3, -1).T
    fwd = lambda d: -np.log10(np.clip(10.0 ** -(d @ NDYE) @ PHI.T, 1e-14, None))
    d = scan @ np.linalg.inv(np.linalg.lstsq(g, fwd(g), rcond=None)[0])
    for _ in range(14):
        T = 10.0 ** -(d @ NDYE); I = T @ PHI.T
        J = np.einsum("nl,il,jl->nij", T, PHI, NDYE) / I[:, :, None]
        d = np.clip(d - np.linalg.solve(J, (-np.log10(np.clip(I, 1e-14, None)) - scan)[:, :, None])[:, :, 0], -0.5, 6.0)
    return d, np.abs(fwd(d) - scan).max(1)


# ---------------------------------------------------------------- print
class Printer:
    """Negative spectra -> display XYZ (D65, clear film Y = 1)."""

    def __init__(self, grey_dens, grid, cfg):
        self.cfg, self.grid = cfg, grid
        self.pr = Print(cfg["dmin"]); self.proj = projector(cfg["projector"])
        self.white = CMF @ (self.proj * 10.0 ** -self.pr.dmin)
        self.cat = colour.adaptation.matrix_chromatic_adaptation_VonKries(self.white / self.white[1], D65, transform="CAT02")
        a = np.ones(3) * 0.7                                 # amounts of a visual neutral at GREY_Y
        f = lambda a: self.view(a[None])[0] / D65 - GREY_Y
        for _ in range(40):
            J = np.stack([(f(a + 1e-4 * e) - f(a)) / 1e-4 for e in np.eye(3)], 1); a = a - np.linalg.solve(J, f(a))
        assert np.abs(f(a)).max() < 1e-9
        self.a_grey = a; self.req = self.pr.logE_of(a)
        m = self.beams(grey_dens)[0]
        if cfg["kernel"] == "additive":
            self.gains = np.linalg.solve(m, 10.0 ** (self.req - self.pr.logE_d1)); assert (self.gains > 0).all(), self.gains
        else: self.w = m.sum(1)

    def view(self, amt):
        return ((10.0 ** -self.pr.density(amt) * self.proj) @ CMF.T / self.white[1]) @ self.cat.T

    def beams(self, dens):
        dens = np.atleast_2d(dens); pg = np.stack([np.interp(PG, self.grid, r) for r in dens])
        live = (PG >= self.grid[0]) if self.cfg["uv"] == "truncate" else 1.0
        return np.einsum("nl,jl,bl->njb", planck(PG, self.cfg["lamp"]) * live * 10.0 ** -pg, SENS, BEAMS.astype(float))

    def __call__(self, dens):
        m = self.beams(dens)
        logE = (self.pr.logE_d1 + np.log10(np.clip(m @ self.gains, 1e-30, None)) if self.cfg["kernel"] == "additive"
                else self.req + np.log10(m.sum(2) / self.w))
        self.low = np.stack([logE[:, j] < self.pr.tab[j][0][0] for j in range(3)], 1).any(1)
        return self.view(self.pr.amounts(logE)[0])


def encode(xyz):
    lin = xyz @ XYZ2P3.T; c = np.clip(lin, 0, 1)
    return np.where(c <= 0.0031308, 12.92 * c, 1.055 * c ** (1 / 2.4) - 0.055), lin
def decode(v):
    v = np.asarray(v, float); lin = np.where(v <= 0.04045, v / 12.92, ((v + 0.055) / 1.055) ** 2.4)
    return lin @ np.linalg.inv(XYZ2P3).T
lab = lambda x: colour.XYZ_to_Lab(np.clip(x, 0, None), np.array([0.3127, 0.3290]))
de = lambda a, b: colour.delta_E(lab(a), lab(b), method="CIE 2000")

# ---------------------------------------------------------------- printer lights (python twin of the DCTL)
H_LO, H_HI, TOL, TOE_START, STOP_D = -4.5, 7.0, 0.0005, -1.0, 0.165
def pack(d): return np.clip((np.asarray(d, float) + FLOOR) / (DMAX + FLOOR), 0, 1)
def series(eng):
    """Per channel the knots (stops, density) of the stock's neutral series, straight between knots to TOL."""
    h = np.linspace(H_LO, H_HI, 2301); d = eng.L_to_scan_norm(2.0 ** h[:, None] * np.ones(3)) * DMAX; out = []
    for c in range(3):
        y = d[:, c]; assert (np.diff(y) > 0).all(); keep = [0]; a = 0
        while a < len(h) - 1:                                    # longest chord within TOL
            lo, hi = a + 1, len(h) - 1
            while lo < hi:
                m = (lo + hi + 1) // 2
                ok = np.abs(y[a:m + 1] - np.interp(h[a:m + 1], h[[a, m]], y[[a, m]])).max() <= TOL
                lo, hi = (m, hi) if ok else (lo, m - 1)
            a = lo; keep.append(a)
        out.append(np.round(np.stack([h[keep], y[keep]], 1), 7))
    return out
def pl(x, kx, ky):
    """Piecewise linear, the end pieces carried on straight."""
    i = np.clip(np.searchsorted(kx, x, side="left") - 1, 0, len(kx) - 2)
    return ky[i] + (x - kx[i]) * (ky[i + 1] - ky[i]) / (kx[i + 1] - kx[i])
def toe(h, a):
    x = np.maximum(TOE_START - h, 0.0)
    return h if a <= 0 else np.where(x > 0, TOE_START - (1 - np.exp(-a * x)) / a, h)
def slope(tab):
    """Density per stop about mid-grey, per channel."""
    return np.array([np.diff(pl(np.array([-0.5, 0.5]), k[:, 0], k[:, 1]))[0] for k in tab])
def lights(n, tab=None, trim=np.zeros(3), stops=0.0, a=0.0, light=np.zeros(3), shift=np.zeros(3)):
    """n: Preshaper output -> cube input. a: toe rate x Shadows; light: the HDR print light; shift: the user trims in stops."""
    d = np.atleast_2d(n) * DMAX
    if tab is None: return pack(d + stops * STOP_D + trim + light)
    o = np.empty_like(d)
    for c in range(3):
        k = tab[c]; h = pl(d[:, c], k[:, 1], k[:, 0]); o[:, c] = d[:, c] + pl(toe(h + stops + shift[c], a), k[:, 0], k[:, 1]) - pl(h, k[:, 0], k[:, 1])
    return pack(o + trim + light)


def write_dctl(path, rows, A, AH, light, label):
    F = lambda v: "%.7ff" % v
    ids = ["LS_" + n.upper().replace(" ", "_") for _, n in STOCKS]
    o = ["// dye policy: signed; " + "\n// dye policy: signed; ".join(
        dye_stamp(DATA / "films" / ("Vision3_%s_dye_density.json" % s)).split("signed; ")[-1] for s, _ in STOCKS) + "\n", dctl_credit(),
        "// Printer Lights 2393.dctl -- GENERATED by engine/ecn2/print2393_engine.py; do not edit.\n"
        "// Sensor: %s. Use it with the 2393 cube of the same folder alone.\n"
        "// Place AFTER Preshaper 3.3 and BEFORE the 2393 cube;\n"
        "// the cube reads this node's output scale only, so never disable this node alone.\n//\n"
        "// Stock     the roll's stock. Off: no grey trims, no Shadows.\n"
        "// Print     SDR: 18%% grey at 18%% of white. HDR: the darker, richer laboratory\n"
        "//           print, for Projector Lamp PQ.dctl after the cube.\n"
        "// Exposure  corrects the camera exposure, in stops; + is lighter.\n"
        "// Shadows   opens the deep shadows of both prints, a rendering choice after the\n"
        "//           toe of ACEScct; 0 is the print's own, 1 the\n"
        "//           standard lift of each print (gentler in HDR).\n"
        "// Trims     density per channel at mid-grey; + adds that colour. They fade out\n"
        "//           towards black, which stays neutral.\n//\n"
        "DEFINE_UI_PARAMS(stock, Stock, DCTLUI_COMBO_BOX, 0, { LS_OFF, %s }, { Off, %s })\n" % (label, ", ".join(ids), ", ".join(n for _, n in STOCKS)),
        "DEFINE_UI_PARAMS(mode, Print, DCTLUI_COMBO_BOX, 0, { PM_SDR, PM_HDR }, { SDR, HDR })\n"
        "DEFINE_UI_PARAMS(expo, Exposure stops, DCTLUI_SLIDER_FLOAT, 0.0, -3.0, 3.0, 0.01)\n"
        "DEFINE_UI_PARAMS(shadows, Shadows, DCTLUI_SLIDER_FLOAT, 1.0, 0.0, 2.0, 0.01)\n"]
    o += ["DEFINE_UI_PARAMS(trim%s, Trim %s density, DCTLUI_SLIDER_FLOAT, 0.0, -0.3, 0.3, 0.001)\n" % (c, c) for c in "RGB"]
    o += ["\n__DEVICE__ float3 transform(int p_Width, int p_Height, int p_X, int p_Y, float p_R, float p_G, float p_B)\n{\n",
          "".join("    float %s = p_%s * %s;\n    float t%s = 0.0f;\n" % (c, c.upper(), F(DMAX), c) for c in "rgb"),
          "    float a = %s * shadows;\n    int moved = 0;\n    if (expo != 0.0f || a > 0.0f || trimR != 0.0f || trimG != 0.0f || trimB != 0.0f) moved = 1;\n    int fade = 0;\n    if (stock != LS_OFF) fade = 1;\n    float s = 0.0f;\n"
          "    float h = 0.0f;\n    float u = 0.0f;\n    float x = 0.0f;\n    float y0 = 0.0f;\n    float y1 = 0.0f;\n" % F(A)]
    def chain(var, inp, kx, ky, ind):
        q = ""
        for n in range(len(kx) - 1):
            pre = "if (%s <= %s) " % (inp, F(kx[n + 1])) if n < len(kx) - 2 else ""
            q += ind + ("else " if n else "") + pre + "%s = %s + (%s - %s) * %s;\n" % (var, F(ky[n]), inp, F(kx[n]), F((ky[n + 1] - ky[n]) / (kx[n + 1] - kx[n])))
        return q
    for i, (tab, t) in enumerate(rows):
        o.append("    %sif (stock == %s)\n    {\n        tr = %s;\n        tg = %s;\n        tb = %s;\n        if (mode == PM_HDR) a = %s * shadows;\n        if (moved == 1)\n        {\n" % ("else " if i else "", ids[i], *map(F, t), F(AH[i])))
        for c, v in enumerate("rgb"):
            k = tab[c]; ind = " " * 12
            o.append(ind + "s = 0.0f;\n" + ind + "if (fade == 1) s = trim%s / %s;\n" % (v.upper(), F(slope(tab)[c])) + chain("h", v, k[:, 1], k[:, 0], ind) + ind + "u = h + expo + s;\n" + ind + "x = %s - u;\n" % F(TOE_START)
                     + ind + "if (a > 0.0f && x > 0.0f) u = %s - (1.0f - _powf(2.718281828f, -a * x)) / a;\n" % F(TOE_START)
                     + chain("y0", "h", k[:, 0], k[:, 1], ind) + chain("y1", "u", k[:, 0], k[:, 1], ind) + ind + "%s = %s + y1 - y0;\n" % (v, v))
        o.append("        }\n    }\n")
    o.append("    else\n    {\n" + "".join("        %s = %s + expo * %s;\n" % (c, c, F(STOP_D)) for c in "rgb") + "    }\n"
             "    if (mode == PM_HDR)\n    {\n" + "".join("        t%s = t%s + (%s);\n" % (c, c, F(v)) for c, v in zip("rgb", light)) + "    }\n"
             + "".join("    if (fade == 0) t%s = t%s + trim%s;\n    %s = (%s + t%s + %s) / %s;\n" % (c, c, c.upper(), c, c, c, F(FLOOR), F(DMAX + FLOOR)) for c in "rgb")
             + "    return make_float3(_fminf(_fmaxf(r, 0.0f), 1.0f), _fminf(_fmaxf(g, 0.0f), 1.0f), _fminf(_fmaxf(b, 0.0f), 1.0f));\n}\n")
    path.write_text("".join(o))


def sheet_checks():
    """Against sheet quantities the print chain does not use."""
    pr = Print(BASE["dmin"]); print("== the 2393 sheet against itself")
    for j, c in enumerate("RGB"):
        g = float(np.interp(LAD[j], HD[:, j], np.gradient(HD[:, j], HD_LOGE)))
        print("   %s gradient at the LAD aim: %.2f (Kodak H-61B: 0.07 D per printer light = 2.80)" % (c, g))
    a = pr.amounts_for_status_a(LAD); proj = projector(BASE["projector"])
    vis = -np.log10(CMF[1] @ (proj * 10.0 ** -pr.density(a)[0]) / (CMF[1] @ proj))
    print("   LAD aim: dye amounts C/M/Y %s (the charted visual neutral is 1/1/1), visual density %.3f (sheet 1.0)" % (np.round(a, 3), vis))
    print("   neutral-series solve: worst residual %.1e D; minimum density Status A %s (sheet %s)" % (pr.solve_resid, np.round(pr.dmin_status_a, 3), np.round(HD[0], 3)))


HARNESS = r"""#include <math.h>
#include <stdio.h>
typedef struct {float x,y,z;} float3; static float3 make_float3(float a,float b,float c){float3 v={a,b,c};return v;}
#define __DEVICE__ static
static float _fmaxf(float a,float b){return fmaxf(a,b);} static float _fminf(float a,float b){return fminf(a,b);} static float _powf(float a,float b){return powf(a,b);}
enum {LS_OFF,LS_VISION3_50D,LS_VISION3_250D,LS_VISION3_200T,LS_VISION3_500T}; enum {PM_SDR,PM_HDR};
#define DEFINE_UI_PARAMS(name,...) static float name=0;
#include "dut3.h"
int main(){float r,g,b,m,s,q,p;float R,G,B;while(scanf("%f %f %f %f %f %f %f %f %f %f",&r,&g,&b,&m,&s,&q,&p,&R,&G,&B)==10){trimR=R;trimG=G;trimB=B;expo=m;stock=s;shadows=q;mode=p;float3 o=transform(0,0,0,0,r,g,b);printf("%.8f %.8f %.8f\n",o.x,o.y,o.z);}}
"""

def check_compiled(path, rows, A, AH, light):
    """The emitted file, compiled as C, against lights(); a miss stops the run."""
    if not shutil.which("cc"): raise SystemExit("no C compiler (cc): the emitted DCTL is unchecked")
    rng = np.random.default_rng(0); worst, mono, n = 0.0, 0.0, 0
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp); (tmp / "t.c").write_text(HARNESS); shutil.copy(path, tmp / "dut3.h")
        subprocess.run(["cc", "-w", "-o", str(tmp / "t"), str(tmp / "t.c"), "-lm"], check=True)
        def run(x, *ctl):
            t = "\n".join("%.8f %.8f %.8f " % tuple(v) + "%g %d %g %d %g %g %g" % ctl for v in x)
            return np.array([l.split() for l in subprocess.run([str(tmp / "t")], input=t, capture_output=True, text=True, check=True).stdout.splitlines()], float)
        ramp = np.repeat(np.linspace(0, .75, 3000)[:, None], 3, 1)
        for k in range(5):
            tab, t = rows[k - 1] if k else (None, np.zeros(3))
            for ut in (np.zeros(3), np.array([-.078, .042, .036]), np.array([.3, -.3, .3])):
                for e, q, p in ((0, 0, 0), (0, 1, 0), (-3, 1, 0), (-1, .5, 0), (1, 2, 0), (3, 0, 1), (0, 1, 1), (0, .5, 1), (1, 2, 1), (-3, 1, 1)):
                    ctl = (e, k, q, p, *ut); x = np.r_[np.zeros((1, 3)), rng.uniform(0, .75, (2000, 3))]
                    ref = lights(x, tab, t + ut * (not k), e, q * (AH[k - 1] if p and k else A), light * p, ut / slope(tab) if k else np.zeros(3))
                    worst = max(worst, np.abs(run(x, *ctl) - ref).max()); mono = min(mono, np.diff(run(ramp, *ctl), axis=0).min()); n += 1
    print("compiled DCTL against Python, %d settings: max |diff| %.1e; most negative step as a channel rises %.1e" % (n, worst, mono))
    if worst > 1e-5 or mono < -1e-6: raise SystemExit("ACCEPTANCE FAILED: %s" % path.name)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--sensor", default="none", help="camera name in data/cameras/, or a response file; default: monochrome")
    args = ap.parse_args(); sheet_checks()
    st = lambda s: 0.18 * 2.0 ** np.asarray(s, float)
    sc = np.array([-4., -2, -1, 0, 1, 2, np.log2(1 / .18), 3.5, 4.5]); ramp = 2.0 ** sc[:, None] * np.ones(3)
    trims = {}
    for sensor in (args.sensor,):
        path, label = V.resolve_sensor(sensor)
        folder = BUILDS / ("monochrome" if path is None else V.sensor_stem(sensor)) / "ecn2"; folder.mkdir(parents=True, exist_ok=True)
        print("\n######## sensor: %s" % label); PHI = phi_of(sensor)
        with contextlib.redirect_stdout(io.StringIO()):
            eng = {s: V.V3SceneEngine(s, *V.resolve_sensor(sensor)) for s, _ in STOCKS}
        greys = np.array([eng[s].L_to_scan_norm(np.ones((1, 3)))[0] * DMAX for s, _ in STOCKS])
        ref = greys.mean(0); dref, _ = unmix(PHI, ref[None])
        pr = Printer(dref @ NDYE + NDMIN, NG, BASE)
        print("reference grey, scan density %s; beam gains B,G,R %s" % (np.round(ref, 4), np.round(pr.gains, 3)))
        print("2393 Status A of the 18%% neutral %s (LAD aim 1.09/1.06/1.03)" % np.round(status_a(pr.pr.density(pr.a_grey[None]))[0], 3))
        ax = np.linspace(-FLOOR, DMAX, SZ); node = np.array(np.meshgrid(ax, ax, ax, indexing="ij")).reshape(3, -1).T
        out = np.empty_like(node); res, neg, low = np.empty(len(node)), np.empty(len(node), bool), np.empty(len(node), bool)
        for i in range(0, len(node), 8192):
            sl = slice(i, i + 8192); d, res[sl] = unmix(PHI, node[sl]); q = d @ NDYE + NDMIN; out[sl] = encode(pr(q))[0]; neg[sl] = (q < 0).any(1); low[sl] = pr.low
        print("unmix residual over the lattice: above 0.02 D on %.1f%% of nodes (out-of-gamut corners)" % (100 * np.mean(res > .02)))
        print("lattice nodes with a negative total density (light beyond the base, by design): %.1f%%; with a 2393 layer clamped at its darkest-exposure end: %.1f%%" % (100 * neg.mean(), 100 * low.mean()))
        lut = out.reshape(SZ, SZ, SZ, 3); cube = folder / CUBE_NAME
        with open(cube, "w") as f:
            f.write("# Vision3 scan density -> Vision Premier 2393 print, projected -> Display P3 (D65, sRGB-encoded)\n"
                    "# INPUT = the output of Printer Lights 2393.dctl, (scan density + 0.30) / 3.60; at 0.00 print light 18%% grey prints to Y 0.18 of clear film\n"
                    "# sensor: %s\n# %s\n" % (label, dye_stamp(DJ)) + cube_credit() + "LUT_3D_SIZE %d\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 1 1 1\n" % SZ)
            np.savetxt(f, lut.transpose(2, 1, 0, 3).reshape(-1, 3), fmt="%.6f")
        C = read_cube(cube, SZ); look = lambda n: tetralerp_unit(C, n)
        rng = np.random.default_rng(1); dp = rng.uniform(0, 1.6, (4000, 3)); sp = -np.log10(10.0 ** -(dp @ NDYE) @ PHI.T)
        ex, lin = encode(pr(dp @ NDYE + NDMIN)); e = de(decode(look(pack(sp))), decode(ex))
        print("file, tetrahedral, against the exact chain (dye 0..1.6): dE2000 mean %.3f p99 %.3f max %.2f; clipped by P3 %.1f%% of probes"
              % (e.mean(), np.percentile(e, 99), e.max(), 100 * np.mean(((lin < -1e-4) | (lin > 1 + 1e-4)).any(1))))
        rows = []
        for s, name in STOCKS:
            g = greys[[x for x, _ in STOCKS].index(s)]; tab = series(eng[s]); t = ref - g       # start: reference scan
            for _ in range(20):
                f = lambda t: (decode(look(lights(g[None] / DMAX, tab, t)))[0] / D65 - GREY_Y)
                J = np.stack([(f(t + 2e-3 * q) - f(t - 2e-3 * q)) / 4e-3 for q in np.eye(3)], 1); t = t - np.linalg.solve(J, f(t))
            rows.append((tab, t)); trims[label, s] = t
            # direct chain: this stock's own dyes and mask, no cube, no trims
            E = eng[s]; own = lambda L: neg_amounts(E, L) @ E.DYE + E.DMIN
            dp_ = Printer(own(np.ones((1, 3))), E.DGRID, BASE)
            Ls = np.concatenate([ramp] + [E.cc_L * 2.0 ** k for k in (-2, 0, 1)]); n = len(ramp)
            got = decode(look(lights(E.L_to_scan_norm(Ls), tab, t))); want = decode(encode(dp_(own(Ls)))[0]); q = de(got, want)
            la = lab(got[:n])
            print("== %s  grey trims R/G/B %s D | grey residual %.1e" % (name, np.round(t, 4), np.abs(f(t)).max()))
            print("   scene stop %s\n   display Y  %s\n   a*         %s\n   b*         %s" % tuple(
                " ".join("%7.*f" % (p, x) for x in v) for p, v in ((2, sc), (3, got[:n, 1]), (1, la[:, 1]), (1, la[:, 2]))))
            print("   one cube + trims vs this stock's own dyes printed direct: neutrals dE mean %.2f max %.2f; ColorChecker -2/0/+1 mean %.2f max %.2f"
                  % (q[:n].mean(), q[:n].max(), q[n:].mean(), q[n:].max()))
            un = dp_(own(Ls)); print("   the same against the direct print before the P3 clip: max %.2f" % de(got, un).max())
            for ds in (-2., -1., 1., 2.):                          # an exposure error, corrected
                q = de(decode(look(lights(E.L_to_scan_norm(E.cc_L * 2.0 ** ds), tab, t, -ds))), decode(look(lights(E.L_to_scan_norm(E.cc_L), tab, t))))
                print("   ColorChecker exposed %+d stops, corrected, against the normal frame: dE mean %.2f max %.2f" % (ds, q.mean(), q.max()))
        # one HDR print light and one toe rate for the four stocks
        ref_d = ref.copy(); light = np.zeros(3)
        for _ in range(20):
            f = lambda v: decode(look(pack(ref_d + v)[None]))[0] / D65 - HDR_Y
            light = light - np.linalg.solve(np.stack([(f(light + 2e-3 * q) - f(light - 2e-3 * q)) / 4e-3 for q in np.eye(3)], 1), f(light))
        base = lambda i, a: lab(decode(look(lights(np.zeros((1, 3)), *rows[i], 0.0, a))))[0, 0]
        A = brentq(lambda a: np.median([base(i, a) for i in range(4)]) - 2.5, 0.05, 3.0)
        print("\n== HDR print light R/G/B %s D; toe rate A %.4f per stop" % (np.round(light, 4), A))
        lin = lambda v: np.where(v <= 0.04045, v / 12.92, ((v + 0.055) / 1.055) ** 2.4)
        AH = np.array([brentq(lambda a: lin(look(lights(np.zeros((1, 3)), *rows[i], 0.0, a, light))).min() - BLACK, 0.01, 3.0) for i in range(4)])
        print("HDR toe rate per stop, 50D/250D/200T/500T: %s; film base R/G/B x 1e5: %s" % (np.round(AH, 4),
              [np.round(1e5 * lin(look(lights(np.zeros((1, 3)), *rows[i], 0.0, AH[i], light)))[0], 1).tolist() for i in range(4)]))
        bs = np.array([lin(look(lights(np.zeros((1, 3)), *rows[i], 0.0, A)))[0].min() for i in range(4)])
        print("SDR film base, lowest channel x 1e5, 50D/250D/200T/500T: %s" % np.round(1e5 * bs, 1)); assert bs.min() > BLACK_SDR
        cc = eng["250D"].cc_L
        for i, (s, name) in enumerate(STOCKS):
            E = eng[s]; hs = np.array([0., -1, -2, -3, -4, -6]); n = np.concatenate([E.L_to_scan_norm(2.0 ** hs[:, None] * np.ones(3)), np.zeros((1, 3))])
            z = [lab(decode(look(lights(n, *rows[i], 0.0, a)))) for a in (0.0, A)]
            nz = [lab(decode(look(lights(n[3] + rng.normal(0, .01 / DMAX, (3000, 3)), *rows[i], 0.0, a)))).std(0) for a in (0.0, A)]
            c0, c1 = (decode(look(lights(E.L_to_scan_norm(E.cc_L), *rows[i], 0.0, a))) for a in (0.0, A)); q = de(c0, c1); l0 = lab(c0)[:, 0]
            print("%s  L* at 0/-1/-2/-3/-4/-6 stops, base: Shadows 0 %s\n%43s Shadows 1 %s" % (name, np.round(z[0][:, 0], 1), "", np.round(z[1][:, 0], 1)))
            print("   shadow neutrals C* max %.1f -> %.1f; ColorChecker moved: mean %.2f, max %.2f, max above L* 25 %.2f; noise at -3 stops L* x%.2f, a*b* x%.2f" % (
                *(np.hypot(x[2:, 1], x[2:, 2]).max() for x in z), q.mean(), q.max(), q[l0 > 25].max(), nz[1][0] / nz[0][0], np.hypot(*nz[1][1:]) / np.hypot(*nz[0][1:])))
            same = [lab(decode(look(lights(E.L_to_scan_norm(np.full((1, 3), 2.0 ** (-3 + d))), *rows[i], -d, A))))[0, 0] for d in (-1., 0., 1.)]
            print("   -3 stops seen after correcting a frame exposed -1/0/+1: L* %s" % np.round(same, 2))
            y = decode(look(lights(E.L_to_scan_norm(ramp), *rows[i], 0.0, 0.0, light))); g = decode(look(lights(E.L_to_scan_norm(2.0 ** np.array([[-.2], [.2]]) * np.ones(3)), *rows[i], 0.0, 0.0, light)))[:, 1]
            print("   HDR print at lamp 475, Shadows 0: nits at %s stops: %s; mid gradient %.2f; grey a*b* %s" % (np.round(sc, 1), " ".join("%.1f" % v for v in y[:, 1] * 475), np.log10(g[1] / g[0]) / (.4 * np.log10(2)), np.round(lab(y[3:4] / y[3, 1] * .18)[0, 1:], 2)))
            dmin_ = min((lights(np.zeros((1, 3)), *rows[i], e, 0.0, light)).min() for e in (-3., 0., 3.)); print("   lowest cube input at the film base, HDR, Exposure -3..+3: %.3f (0 = clipped)" % dmin_)
        write_dctl(folder / DCTL_NAME, rows, A, AH, light, label); check_compiled(folder / DCTL_NAME, rows, A, AH, light)
    print("\n== highlight tint, 250D own dyes, one assumption changed at a time: white (scene 1.0) Y, a*, b* ; +4.5 stops a*, b*")
    with contextlib.redirect_stdout(io.StringIO()): E = V.V3SceneEngine("250D", None, "none")
    for k, v in [(None, None)] + list(ALTS.items()):
        cfg = dict(BASE);
        if k: cfg[k] = v
        try:
            pp = Printer(neg_amounts(E, np.ones((1, 3))) @ E.DYE + E.DMIN, E.DGRID, cfg); x = pp(neg_amounts(E, ramp[[6, 8]]) @ E.DYE + E.DMIN); l = lab(x)
            print("   %-20s %.3f  %+5.1f %+5.1f ;  %+5.1f %+5.1f" % ("base" if not k else "%s=%s" % (k, v), x[0, 1], *l[0, 1:], *l[1, 1:]))
        except AssertionError as err: print("   %s=%s: no positive printer lights %s" % (k, v, err))


def neg_amounts(eng, L):
    """Relative layer exposures (n, 3) -> the stock's own dye amounts (forward model)."""
    logH = np.log10(np.clip(np.atleast_2d(L), 1e-12, None)) + eng.logH_mid
    return np.stack([V.interp_lin(logH[:, l], eng.neutral_tab[l][1], eng.neutral_tab[l][0]) for l in range(3)], axis=1)


if __name__ == "__main__":
    main()
