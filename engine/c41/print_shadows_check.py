#!/usr/bin/env python3
"""Derivation and check of dctl/output/Print Shadows.dctl.

  python3 -B engine/c41/print_shadows_check.py

1. Solves A for every stock and paper and compares the paper medians with the numbers in the DCTL. A puts the nominal film
   black (the least mean k of the sheet's neutral series, its distance from mid-grey scaled by SCALE = 0.80) on the k where the
   neutral print reaches 0.90 of its maximum density. The cubes subtract the paper's black; the solve adds it back.
2. Compiles the DCTL with cc and checks: no-op at Shadows 0, a channel at or above the start bit-exact, neutral stays neutral,
   no channel falls when it is raised (to float32 rounding), agreement with the formula in double precision.
3. Through the shipped print cubes: L* of the neutral ramp off and on; brightness never reverses when one channel rises;
   in the lifted shadows colour perturbations grow no faster than L* ones; the anchored film base of the a7R III tables
   lands within 2 L* of the nominal target (skipped without that camera's tables).
   Parts 1 and 3 need builds/print/DisplayP3; part 2 needs a C compiler (cc). Exits 1 on a failed check."""
import json, re, sys, tempfile
from pathlib import Path
import numpy as np
import colour
from scipy.optimize import brentq
ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "engine" / "colorchecker"), str(ROOT / "engine" / "c41"), str(ROOT)]
import colorchecker_calibration as cc, sheet_model as sm, endura_print_engine as E       # noqa: E402,E401
from engine.common.lut import read_cube, tetralerp_unit                                  # noqa: E402
from engine.common.spectral import resample, resample_dye                                # noqa: E402
from neutral_locus import sheet_neutral_locus                                            # noqa: E402
from portra_stocks import STOCKS, cube_prefix                                            # noqa: E402

DCTL = ROOT / "dctl" / "output" / "Print Shadows.dctl"
START, SCALE, BASE = 0.205, 0.80, 0.10
GAMMA = 1.00                                             # start value of Print Adjustment.dctl
PAPERS = {"EnduraPremier": "endura", "PortraEndura": "endura", "Minilab": "minilab", "MinilabSP3000": "minilab"}
P3 = colour.RGB_COLOURSPACES["Display P3"]
RAMP = np.linspace(0, .3, 601)
bad = []


def check(ok, text):
    print("  %s  %s" % ("PASS" if ok else "FAIL", text))
    if not ok:
        bad.append(text)


def film_black(stock):
    dye, curves = E.neg_paths(stock)
    d, sp = json.load(open(dye))["shared_full_curves"], json.load(open(curves))["spectral"]
    dyes = np.stack([resample_dye(np.array(d["wavelength_nm"], float), d[c], sm.GRID) for c in ("cyan", "magenta", "yellow")])
    L = sheet_neutral_locus(curves, resample(np.array(sp["wavelength_nm"], float), sp["dmin"], sm.GRID), dyes, sm.prt_n(), 3.30)
    return float((L.locus - L.offset).mean(1).min())


def neutral_y(stock, paper, own_black=False):
    """Luminance of the neutral ramp through the cube; own_black=True puts the paper's black, which the cube subtracts, back on its nodes."""
    path = ROOT / "builds" / "print" / "DisplayP3" / ("%s_%s_DisplayP3.cube" % (cube_prefix(STOCKS[stock]), paper))
    lut, dec = read_cube(path, 65), lambda v: colour.cctf_decoding(v, function="sRGB")
    if own_black:
        lut = colour.cctf_encoding(E.restore_black(dec(lut), E.cube_black(path)), function="sRGB")
    return (dec(tetralerp_unit(lut, np.repeat(RAMP[:, None], 3, 1))) @ P3.matrix_RGB_to_XYZ.T)[:, 1]


def curve(k, a):
    x = np.maximum(START - k, 0)
    return np.clip(k + (x + np.expm1(-a * x) / a if a > 0 else 0), 0, 1)


text = DCTL.read_text()
shipped = {"EnduraPremier": float(re.search(r"float a = ([\d.]+)f", text)[1]), "PortraEndura": float(re.search(r"PORTRA_ENDURA\) a = ([\d.]+)f", text)[1]),
           "Minilab": float(re.search(r"MINILAB\) a = ([\d.]+)f", text)[1])}
shipped["MinilabSP3000"] = shipped["Minilab"]
lstar = lambda Y: np.where(Y > 216 / 24389, 116 * np.cbrt(Y) - 16, Y * 24389 / 27)

print("1. A per paper")
Ys = {}
for paper, kind in PAPERS.items():
    A = []
    for s in [s for s in STOCKS if STOCKS[s]["print_paper"] == kind]:
        Ys[s, paper] = neutral_y(s, paper); D = BASE - np.log10(neutral_y(s, paper, own_black=True))
        kt, kb = float(np.interp(-.90 * D.max(), -D, RAMP)), .22 + (film_black(s) - .22) * SCALE
        A.append(brentq(lambda a: -np.expm1(-a * (START - kb)) / a - (START - kt), 1e-6, 400))
    check(abs(np.median(A) - shipped[paper]) < .006, "%-14s median %.3f, DCTL %.2f (stocks %.2f to %.2f)" % (paper, np.median(A), shipped[paper], min(A), max(A)))

print("2. compiled DCTL")
rng = np.random.default_rng(1); k = np.float32(rng.uniform(0, 1, (20000, 3))); dark = np.float32(rng.uniform(0, .3, (20000, 3)))
g = np.repeat(np.float32(np.linspace(0, .3, 3001))[:, None], 3, 1)
with tempfile.TemporaryDirectory() as tmp:
    ctl = cc.parse_controls(DCTL); dut = cc.CompiledDctl(DCTL, ctl, tmp); run = lambda k, p, s: np.float32(dut.run(dict(paper=p, shadows=s), k))
    check([c["label"] for c in ctl.values()] == ["Paper", "Shadows"] and ctl["paper"]["labels"] == ["Endura Premier", "Portra Endura", "Minilab"], "controls and menu")
    check(text.isascii(), "ASCII only")
    for p, name in enumerate(("EnduraPremier", "PortraEndura", "Minilab")):
        a = shipped[name]
        check(np.array_equal(run(k, p, 0), k), "%s: Shadows 0 returns the input bit for bit" % name)
        up = k >= np.float32(START)
        check(all(np.array_equal(run(k, p, s)[up], k[up]) for s in (.01, 1, 2)), "%s: channels at or above the start unchanged (%d values)" % (name, up.sum()))
        o = run(g, p, 2); check((np.ptp(o, axis=1) == 0).all() and (np.diff(o[:, 0]) > -1e-7).all() and o[-1, 0] > o[0, 0], "%s: neutral stays neutral and never falls at Shadows 2" % name)
        d = dark.astype(float)
        check(max(np.abs(run(dark, p, s) - curve(d, a * s)).max() for s in (.01, .1, 1, 2)) < 2e-6, "%s: agrees with the formula at Shadows 0.01, 0.1, 1 and 2" % name)

black = {}
for (s, paper), Y in Ys.items():
    k = max(.22 + (film_black(s) - .22) * GAMMA, 0)
    black.setdefault(paper, []).append([float(lstar(np.interp(v, RAMP, Y))) for v in (k, curve(k, shipped[paper]))])
print("   nominal film black at Gamma %.2f, L* without -> with this node (range over the stocks)" % GAMMA)
for paper, v in black.items():
    v = np.array(v)
    print("   %-14s %.1f to %.1f -> %.1f to %.1f" % (paper, *(f(v[:, j]) for j in (0, 1) for f in (np.min, np.max))))

print("3. neutral print, L* at stops under grey (Gamma %.2f, k = 0.22 - 0.0494 per stop, straight-line approximation)" % GAMMA)
at = .22 - .0494 * np.array([0, 1, 2, 3, 4])
for s, paper in (("portra160", "EnduraPremier"), ("portra160", "PortraEndura"), ("fujifilm400", "Minilab"), ("fujifilm400", "MinilabSP3000")):
    f = lambda k: np.round(lstar(np.interp(k, RAMP, Ys[s, paper])), 1)
    print("  %-12s %-14s off %s  on %s" % (s, paper, f(at), f(curve(np.repeat(at[:, None], 3, 1), shipped[paper])[:, 0])))
lab = lambda lut, k: colour.XYZ_to_Lab(colour.cctf_decoding(tetralerp_unit(lut, np.clip(k, 0, 1)), function="sRGB") @ P3.matrix_RGB_to_XYZ.T, P3.whitepoint)
rnd = rng.uniform(.03, .35, (20000, 3))
for s, paper in (("portra160", "EnduraPremier"), ("portra800", "PortraEndura"), ("fujifilm400", "Minilab")):
    lut = read_cube(ROOT / "builds" / "print" / "DisplayP3" / ("%s_%s_DisplayP3.cube" % (cube_prefix(STOCKS[s]), paper)), 65)
    a, L = shipped[paper], lambda k: lab(lut, k)
    rev = max(((L(curve(rnd + .004 * e, a))[:, 0] - L(curve(rnd, a))[:, 0] < -.1) & (L(rnd + .004 * e)[:, 0] > L(rnd)[:, 0])).mean() for e in np.eye(3))
    check(rev < .001, "%s, %s: L* reverses on %.2f%% of random colours when one channel rises" % (s, paper, 100 * rev))
    worst = 0
    for k0 in (.10, .14, .18):
        g = []
        for v in ((1, 1, 1), (1, -1, 0), (1, 1, -2)):
            q = k0 + 2e-4 * np.array([[-1], [1]]) * np.array(v, float); d0, d1 = np.diff(L(q), axis=0)[0], np.diff(L(curve(q, a)), axis=0)[0]
            g.append(abs(d1[0] / d0[0]) if v == (1, 1, 1) else np.hypot(*d1[1:]) / np.hypot(*d0[1:]))
        worst = max(worst, max(g[1:]) / g[0])
    check(worst < 1.15, "%s, %s: colour perturbations grow at most %.2f times as fast as L* ones" % (s, paper, worst))
    statusm = ROOT / "builds" / "Sony_ILCE-7RM3" / "c41" / ("%s_StatusM.cube" % cube_prefix(STOCKS[s]))
    if not statusm.is_file():
        print("  SKIP  %s: no %s" % (s, statusm.name)); continue
    base = read_cube(statusm, 65)[0, 0, 0]
    x, y = L(curve(np.stack([.22 + (base - .22) * SCALE, np.full(3, .22 + (film_black(s) - .22) * SCALE)]), a))[:, 0]
    check(abs(x - y) < 2, "%s, %s: anchored film base prints at L* %.1f, nominal film black at %.1f" % (s, paper, x, y))
print("ALL PASS" if not bad else "%d FAILED" % len(bad)); sys.exit(bool(bad))
