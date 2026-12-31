#!/usr/bin/env python3
"""C-41 -> digital minilab print of the camera scan: narrowband RGB scan, one curve per channel, Crystal Archive dyes.

Usage: python3 engine/c41/minilab_print_engine.py [--stock STOCK ...] [--scanner own|sp3000 ...] [--out DIR]
(default: every Fujifilm C-41 stock, both scanners)
Writes builds/print/DisplayP3/<Stock>_Minilab_DisplayP3.cube (own) and <Stock>_MinilabSP3000_DisplayP3.cube, and reports their metrics.

Per node (input = that of every print cube: normalised Status M density after <Stock>_StatusM.cube):
 1. Status M -> negative dye amounts -> spectrum with the orange mask            (endura_print_engine)
 2. density as a scanner reads it. own: this project's, measured RGB light x camera (film_scanner_SPD_combined.csv, Sony_ILCE-7RM3_ssf.json);
    sp3000: the LED bands of a chart of the Frontier SP-3000, its level floor taken off as background   (data/equipment/FrontierSP3000_led.json)
 3. each channel put on the green channel's grey scale, so a neutral is R = G = B
 4. one curve per channel -> paper dye amount, solved so that greys print neutral at the tone of Crystal Archive DP II
 5. paper dyes -> D50 view -> Display P3                                         (endura_print_engine)
No colour matrix is built in: colorchecker/colour_matrix.py fits one to a roll's own chart, for a node ahead of the cube.

ASSUMPTIONS
 - SCAN, own: one light and one camera (Sony a7R III) stand for every scan. The six other Bayer cameras
   with tables move colours by at most 0.20 dE2000 on average, a monochrome sensor by 1.3 to 1.5. A light with other LEDs moves them more.
 - SCAN, sp3000: the bands come from an unverified chart. Each curve stands on a level floor far from its peak; the floor is taken as
   the background of the measurement and subtracted (sp3000_bands). That is an inference from the curves' shape. With the floor
   left in, the colours are 0.87 to 0.89 times as strong. The sensor's response is taken as flat.
 - TONE: the greys take the lightness a straight print of the negative has on Fujicolor Crystal Archive Digital Paper DP II, from its
   characteristic curves (AF3-212E, laser exposure, Status A): tone_engine exposes that paper through the negative at the Frontier's
   laser lines, 473/532/685 nm (685 inferred), and puts mid-grey, k = 0.22, at Y = 0.18.
   A Frontier's software may set another tone; none is published.
   Each curve is read above its own D-min, so blank paper is white. The bulletin's axes are relative; the mid-grey anchor absorbs the origin.
 - TONE, one gap: the bulletin does not draw green below D 0.76, where it meets blue. The file holds blue's values there; red's,
   the other neighbour, moves the greys by at most 0.6 L*.
 - DYES: the trace of Crystal Archive Type CA (AF3-0250U2, 2018). The current DP II sheet prints the same dyes within 0.005 D rms.
 - The paper's spectral sensitivity is not used: a digital minilab exposes from image data, one curve per channel here.
 - The dye traces end at 699 nm (cyan, magenta) and 663 nm (yellow, 0.02 D left); density is 0 beyond. Holding the last value
   instead moves printable colours by at most 0.15 dE2000.
 - Fujifilm's own colour processing is not public and is not included. The route does not match a Fujifilm minilab.
"""
import argparse
import json
import sys
from pathlib import Path

import colour
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))    # sibling module import

from endura_print_engine import (  # noqa: E402
    BLACK_HEADER, BUILDS, DATA, DMAX, K_MID, NEG_STOCKS, PrintConfig, PrintEmulationEngine, cube_prefix, dye_stamp, neg_paths, report_cube_fidelity,
    paper_black, stocks_for_paper, subtract_black, view_illuminant_spd, write_cube,
)

KK = np.linspace(0.0, 1.0, 1001)
SZ = 65
FUJI_STOCKS = stocks_for_paper("minilab")
PAPER = DATA / "papers" / "CrystalArchiveTypeCA_paper.json"          # the dyes
TONE_PAPER = DATA / "papers" / "CrystalArchiveDPII_paper.json"       # the characteristic curves
LIGHT = DATA / "equipment" / "film_scanner_SPD_combined.csv"
CAMERA = DATA / "cameras" / "Sony_ILCE-7RM3_ssf.json"
SP3000 = DATA / "equipment" / "FrontierSP3000_led.json"
SCANNERS = {        # scanner -> name part of its cubes, header lines
    "own": ("Minilab", "digital minilab print of the camera scan",
            "SCAN = density through measured RGB LED light x Sony a7R III sensitivity (bands peak at 450/543/640 nm), orange mask included",
            "SCAN RANGE = 400-700 nm, the negative's measured range"),
    "sp3000": ("MinilabSP3000", "digital minilab print, scanned with the light of a Frontier SP-3000 chart",
               "SCAN = density through the LED bands of an unverified SP-3000 chart (peaks 464/537/630 nm; its level floor ASSUMED to be background and subtracted), orange mask included",
               "SCAN RANGE = 400-700 nm, the negative's measured range; the chart's light beyond it is left out; flat sensor response assumed"),
}


def tone_engine(stock, **over):
    """The stock's negative, printed straight on DP II: the source of the grey tone, and of the negative and colorimetry the route uses.
    over: PrintConfig fields to change, for tests and sensitivity runs."""
    dye, curves = neg_paths(stock)
    return PrintEmulationEngine(PrintConfig(**{**dict(
        neg_dye_path=dye, neg_curves_path=curves, print_medium_path=TONE_PAPER, hd_above_base=True,
        view_illuminant_spd=view_illuminant_spd("D50"), adapt_view_white_to_d65=True), **over}))


def scan_bands(grid, camera=CAMERA):
    """Red, green and blue bands of the scan on grid: each LED at full drive x the camera channel that reads it (camera None = flat)."""
    names = LIGHT.read_text().split("\n", 1)[0].strip().split(",")
    spd = np.loadtxt(LIGHT, delimiter=",", skiprows=1)
    led = [np.interp(grid, spd[:, 0], spd[:, names.index(n)], 0, 0) for n in ("R100_G0_B0", "R0_G100_B0", "R0_G0_B100")]
    if camera is None:
        return np.stack(led)
    ssf = json.loads(Path(camera).read_text())
    return np.stack([l * np.interp(grid, ssf["ssf_bands"], ssf[c + "_ssf"]) for l, c in zip(led, ("red", "green", "blue"))])


# Where each curve of the SP-3000 chart runs level far from its peak (nm). Its median there is that curve's background.
SP3000_LEVEL = {"red": (380, 440), "green": (650, 680), "blue": (600, 680)}


def sp3000_bands(grid, floor=True):
    """Red, green and blue LED bands of the SP-3000 chart on grid, the sensor taken as flat. floor: subtract each curve's
    background, nothing below 0; False = the bands as drawn, each scaled to its own peak.
    Why a background: green and blue agree within 0.0005 of peak at 380-420 and 720-730 nm, and green holds 0.0066 of peak 137 nm
    short of its own, where this project's measured green LED holds 0.0001."""
    spd = json.loads(SP3000.read_text())
    wl, out = np.asarray(spd["wavelength_nm"]), []
    for n, (lo, hi) in SP3000_LEVEL.items():
        y = np.asarray(spd[n])
        base = np.median(y[(wl >= lo) & (wl <= hi)]) if floor else 0.0
        out.append(np.interp(grid, wl, np.maximum(y - base, 0.0), 0, 0))
    return np.stack(out)


def cube_name(prefix, scanner="own"):
    return "%s_%s_DisplayP3.cube" % (prefix, SCANNERS[scanner][0])


def lab_d65(xyz):
    return colour.XYZ_to_Lab(xyz, colour.xyY_to_xy(np.array([0.3127, 0.3290, 1.0])))


class Minilab:
    """The route on one stock's tone_engine. matrix: 3x3 on the scan densities, rows scaled to sum 1, for tests in the
    printable window (None = the shipped cube). scanner: a key of SCANNERS."""

    def __init__(self, eng, matrix=None, scanner="own"):
        self.e, g = eng, eng.CGRID
        self.M = np.eye(3) if matrix is None else matrix / matrix.sum(1, keepdims=True)
        dye = json.load(open(PAPER))["layers"]
        self.D = np.stack([np.interp(g, dye[l]["dye"]["wavelength_nm"], dye[l]["dye"]["density"], 0, 0)
                           for l in ("cyan", "magenta", "yellow")])
        self.led = {"own": scan_bands, "sp3000": sp3000_bands}[scanner](eng.DGRID)
        self.base = np.interp(eng.DGRID, g, eng.dmin_spec_C)
        self.calibrate()

    def calibrate(self):
        """The grey scale of each scan channel and the dye curves, from the bands and dyes held."""
        eng = self.e
        self.ref = (self.led * 10.0 ** -self.base).sum(1)
        ramp = np.repeat(KK[:, None], 3, 1)
        ch = self.scan(ramp)
        # Neutral scan densities, strictly rising: scale[i] = (channel i's own density, green's density there).
        self.scale = []
        for i in range(3):
            up = np.maximum.accumulate(ch[:, i])
            keep = np.r_[True, np.diff(up) > 1e-9]
            self.scale.append((up[keep], np.maximum.accumulate(ch[:, 1])[keep]))
        self.green = self.scale[1][0]
        keep = np.r_[True, np.diff(np.maximum.accumulate(ch[:, 1])) > 1e-9]
        Y = np.minimum(eng.dnorm_to_linP3(ramp)[1][:, 1], 0.9999)
        self.amount, self.solve_err = self.solve_neutral(Y)
        rises = np.diff(self.amount[keep], axis=0).max(0)
        assert (rises < 1e-5).all(), "a tone curve is not monotonic: %s" % rises
        self.tab = self.amount[keep]

    def scan(self, K):
        n = self.e.invert_statusm(self.e.input_to_od(K))
        return -np.log10((10.0 ** -(n @ self.e.DYE_neg + self.base)) @ self.led.T / self.ref)

    def view(self, a):
        return self.e.adapt_to_display(self.e.medium_to_XYZ(10.0 ** -(np.atleast_2d(a) @ self.D)))

    def solve_neutral(self, Y):
        white = self.e.adapt_to_display(self.e.medium_to_XYZ(np.ones((1, self.D.shape[1]))))[0]
        tgt = np.log10(Y[:, None] * white)
        f = lambda a: np.log10(np.clip(self.view(a), 1e-9, None))
        a = np.repeat(-np.log10(Y)[:, None], 3, 1) * 0.6
        for _ in range(60):
            v = f(a)
            J = np.stack([(f(a + d) - v) / 1e-5 for d in np.eye(3) * 1e-5], 2)
            a = np.clip(a - np.clip(np.linalg.solve(J, (v - tgt)[..., None])[..., 0], -0.15, 0.15), 0, 6)
        return a, float(np.abs(f(a) - tgt).max())

    @staticmethod
    def _lin(x, xp, fp):
        """np.interp with end slopes carried on, so the matrix sees a channel beyond the grey ramp."""
        y, n = np.interp(x, xp, fp), min(20, len(xp) - 1)
        lo, hi = (fp[n] - fp[0]) / (xp[n] - xp[0]), (fp[-1] - fp[-1 - n]) / (xp[-1] - xp[-1 - n])
        return np.where(x < xp[0], fp[0] + lo * (x - xp[0]), np.where(x > xp[-1], fp[-1] + hi * (x - xp[-1]), y))

    def xyz(self, K):
        c = self.scan(np.atleast_2d(K))
        g = np.stack([self._lin(c[:, i], *self.scale[i]) for i in range(3)], 1) @ self.M.T
        # Beyond the grey ramp the paper is at its white or its black.
        return self.view(np.stack([np.interp(g[:, i], self.green, self.tab[:, i]) for i in range(3)], 1))

    def lin_p3(self, K, chunk=20000):
        K = np.atleast_2d(K)
        return np.concatenate([self.xyz(K[i:i + chunk]) @ self.e.XYZ_to_P3.T for i in range(0, len(K), chunk)])


def encode(lin):
    return colour.cctf_encoding(np.clip(lin, 0.0, 1.0), function="sRGB")


def primaries_in_order(m, d=0.03):
    """True when raising one Status M channel about mid-grey raises that same channel of the print the most. The neutral solve holds
    for swapped scan bands or paper dyes too, so only an off-neutral check can catch them."""
    lin = m.lin_p3(K_MID + np.vstack([np.zeros(3), d * np.eye(3)]))
    return bool((np.argmax(lin[1:] / lin[0], axis=1) == np.arange(3)).all())


def report_sheet_neutral(m):
    """The stock's published neutral through the route: the sheet's series about mid-grey, which no curve here is fitted to."""
    sh = m.e.sheet
    if sh is not None:
        lab = lab_d65(m.xyz(sh.locus[sh.band] - m.e.locus_offset))
        print("sheet neutral series printed about k = %.2f (n=%d): |a*| max %.2f, |b*| max %.2f (its own curvature; not fitted)"
              % (K_MID, len(lab), np.abs(lab[:, 1]).max(), np.abs(lab[:, 2]).max()))


def build(stock, out, scanners=tuple(SCANNERS)):
    eng = tone_engine(stock)
    eng.check_statusm_cube_offset(BUILDS / "monochrome" / "c41" / ("%s_StatusM.cube" % cube_prefix(NEG_STOCKS[stock])))
    prefix, name = cube_prefix(NEG_STOCKS[stock]), NEG_STOCKS[stock]["display_name"]
    ax = np.linspace(0.0, 1.0, SZ)
    node = np.array(np.meshgrid(ax, ax, ax, indexing="ij")).reshape(3, -1).T
    for scanner in scanners:
        build_one(eng, prefix, name, node, scanner, Path(out) / cube_name(prefix, scanner))


def build_one(eng, prefix, name, node, scanner, path):
    m = Minilab(eng, scanner=scanner)
    _, title, *scan = SCANNERS[scanner]
    print("\n=== %s ===" % path.name)
    grey = lab_d65(m.xyz(np.repeat(np.linspace(0, 1, 777)[:, None], 3, 1)))
    C, w = np.hypot(grey[:, 1], grey[:, 2]), (grey[:, 0] >= 10) & (grey[:, 0] <= 92)
    print("neutral solve max |dlog XYZ| %.1e; grey chroma L* 10-92 max %.3f, whole ramp max %.3f; L* %.1f to %.1f"
          % (m.solve_err, C[w].max(), C.max(), grey[:, 0].min(), grey[:, 0].max()))
    if not primaries_in_order(m):
        raise SystemExit("%s: scan bands or paper dyes are out of order" % path.name)
    report_sheet_neutral(m)
    print("dye amount at black C/M/Y: %s" % np.round(m.tab[0], 2).tolist())
    lin = m.lin_p3(node)
    print("outside Display P3 before clipping: %.1f%% of nodes" % (100 * ((lin < 0) | (lin > 1)).any(1).mean()))
    black = paper_black(lin[0])                         # node 0 is k = (0, 0, 0)
    print("paper black subtracted: b = %.6f; %.2f%% of nodes gain a channel at 0" % (black, 100 * ((lin > 0) & (lin < black)).any(1).mean()))
    lut = encode(subtract_black(lin, black)).reshape(SZ, SZ, SZ, 3)
    write_cube(path, lut, SZ, [
        dye_stamp(eng.cfg.neg_dye_path),
        "%s -> %s, Crystal Archive (Type CA) dyes" % (name, title),
        *scan,
        "TONE = greys as on Crystal Archive DP II (bulletin AF3-212E, laser exposure); Fujifilm's own colour processing is not included",
        "PRINT SUPPORT = dyes measured 400-699 nm (yellow 400-663 nm), density 0 beyond, viewed over 400-700 nm",
        "INPUT  = normalized Status M density [0,1]^3 = OD/%.2f, D-MIN EXCLUDED (after %s_StatusM.cube)" % (DMAX, prefix),
        "VIEW = D50 illuminant, observer adapted (CAT02) to the D65 display white",
        "OUTPUT = Display P3 (D65), sRGB-encoded, clipped [0,1]",
        BLACK_HEADER % black])
    report_cube_fidelity(path, lut, SZ, lambda P: encode(subtract_black(m.lin_p3(P), black)))


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--stock", choices=FUJI_STOCKS, action="append", help="default: every Fujifilm stock")
    ap.add_argument("--scanner", choices=tuple(SCANNERS), action="append", help="default: both")
    ap.add_argument("--out", type=Path, default=BUILDS / "print" / "DisplayP3")
    a = ap.parse_args(argv)
    a.out.mkdir(parents=True, exist_ok=True)
    for stock in a.stock or FUJI_STOCKS:
        build(stock, a.out, a.scanner or tuple(SCANNERS))


if __name__ == "__main__":
    main()
