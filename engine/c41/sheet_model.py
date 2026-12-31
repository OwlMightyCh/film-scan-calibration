#!/usr/bin/env python3
"""Sheet model: the stock's datasheet neutral series as per-layer dye amounts, scanned with the camera's response through the LED panel; Status M through a camera cube.

Sheet builds the neutral series from the stock's dye-density and spectral
curves at balanced Status M densities up to DMAX, and holds the per-layer dye
amounts against per-layer log exposure together with the camera response: the
LED panel filtered by the D-min mask, normalised per channel. scan turns
per-layer log exposure into anchored scanner density. prt_n gives the Status M
printing responses used to build the series. cube reads a 3D LUT (cached) and
statusm maps scanner density through it.
"""
import json, re, sys
from pathlib import Path
import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT)); sys.path.insert(0, str(Path(__file__).resolve().parent))
from engine.common.spectral import density, resample, resample_dye   # noqa: E402
from engine.common.lut import read_cube, tetralerp_unit          # noqa: E402
from portra_stocks import STOCKS, cube_prefix                    # noqa: E402
from neutral_locus import sheet_neutral_locus                    # noqa: E402

DATA = ROOT / "data"
GRID = np.arange(400, 701, 1.0); DMAX = 3.30


def prt_n():
    smj = json.load(open(DATA / "standards" / "StatusM_ISO5-3.json"))
    smw = np.array(smj["wavelength_nm"], float)
    P = np.stack([resample(smw, smj["responsivity_linear_peak1"][c], GRID) for c in ("red", "green", "blue")])
    return P / P.sum(1, keepdims=True)


class Sheet:
    def __init__(self, stock, sensor, dye_json=None):
        # dye_json: an alternative dye-density file (a basis swap); default the stock's own
        st = STOCKS[stock]; self.stock = stock
        self.stem = st["curves_json"].split("_datasheet_curves")[0]
        self.cube_prefix = cube_prefix(st)
        fc = json.load(open(dye_json or DATA / "films" / st["dye_density_json"]))["shared_full_curves"]
        wl = np.array(fc["wavelength_nm"], float)
        self.dye = np.stack([resample_dye(wl, fc[c], GRID) for c in ("cyan", "magenta", "yellow")])
        sp = json.load(open(DATA / "films" / st["curves_json"]))["spectral"]
        self.dmin = resample(np.array(sp["wavelength_nm"], float), sp["dmin"], GRID)
        self.prt = prt_n()
        L = sheet_neutral_locus(DATA / "films" / st["curves_json"], self.dmin, self.dye, self.prt, DMAX)
        w = L.window; o = np.argsort(L.log_h[w])
        self.lh = L.log_h[w][o]; self.amounts = L.amounts[w][o]
        self.bal = ((L.locus - L.offset) * DMAX)[w][o]          # balanced Status M D along the series
        # The series in EXPOSURE order; the knots used as a function of G are the
        # strictly increasing branch (running maximum). Toe samples that repeat or
        # reverse G are dropped and reported, never re-sorted into order.
        keep = np.r_[True, self.bal[1:, 1] > np.maximum.accumulate(self.bal[:, 1])[:-1]]
        self.dropped = dict(count=int((~keep).sum()),
                            G=[round(float(g), 6) for g in self.bal[~keep, 1]])
        self.sG = self.bal[keep]
        self.slope = [np.gradient(self.sG[:, c], self.sG[:, 1]) for c in (0, 2)]
        self.phi = self._phi(sensor)

    def _phi(self, sensor):
        raw = open(DATA / "equipment" / "film_scanner_SPD_combined.csv").read().strip().splitlines()
        hdr = raw[0].split(","); dat = np.array([[float(x) for x in r.split(",")] for r in raw[1:]])
        led = [resample(dat[:, 0], dat[:, hdr.index(n)], GRID) for n in ("R100_G0_B0", "R0_G100_B0", "R0_G0_B100")]
        ct = open(DATA / "cameras" / ("%s_ssf.json" % sensor)).read()
        def arr(k):
            m = re.search(k + r'"?\s*:\s*\[([0-9eE.,\s\\-]*?)\]', ct)
            return np.array([float(x) for x in re.findall(r'-?\d+\.?\d*(?:[eE][-+]?\d+)?', m.group(1))])
        wc = arr("ssf_bands")
        ssf = [resample(wc, arr(k), GRID) for k in ("red_ssf", "green_ssf", "blue_ssf")]
        P = np.stack([led[i] * ssf[i] for i in range(3)]) * 10.0 ** (-self.dmin)
        return P / P.sum(1, keepdims=True)

    def departure(self, M):
        G = M[..., 1]
        return np.stack([M[..., 0] - np.interp(G, self.sG[:, 1], self.sG[:, 0]),
                         M[..., 2] - np.interp(G, self.sG[:, 1], self.sG[:, 2])], -1)

    def local_slope(self, G):
        return np.stack([np.interp(G, self.sG[:, 1], s) for s in self.slope], -1)

    def scan(self, logE3):
        """Per-layer log exposure (...,3) -> anchored scanner density, layers independent."""
        a = np.stack([np.interp(logE3[..., c], self.lh, self.amounts[:, c]) for c in range(3)], -1)
        sh = a.shape; return density(self.phi, a.reshape(-1, 3), self.dye).reshape(sh)


_cubes = {}
def cube(path):
    if path not in _cubes:
        n = int([l for l in open(path) if l.startswith("LUT_3D_SIZE")][0].split()[1]); _cubes[path] = read_cube(path, n)
    return _cubes[path]


def statusm(D, path):
    sh = D.shape
    return (tetralerp_unit(cube(path), np.clip(D.reshape(-1, 3) / DMAX, 0, 1)) * DMAX).reshape(sh)
