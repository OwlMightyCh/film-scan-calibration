#!/usr/bin/env python3
"""Known-answer test of the C-41 surrogate dye split, and its spread across single-stock Vision3 bases.

The aggregate RMSE of the dye fit scores the SUM of the three layers only. This
script scores the SPLIT: section A against stocks whose per-layer curves are
published (Vision3 250D, Ektachrome E100), section B as the spread across the
single-stock Vision3 bases on the C-41 fleet, section C as the fitted cyan peak
and red tail on the three Vision3 stocks whose neutral is traced past 718 nm.
Scan error comes from the shipped Status M inversion (bounds -0.5..6.0) with no
censoring of any input.

Exit: 0 ok; nonzero when section B's parity gate or section C's cyan-peak gate fails.

Read-only: it reads JSON and CSV under data/ and PRINTS. It writes no file.

portra_decompose.py runs its fit at import time, so it cannot be imported; its
warp fit is re-implemented here (basis load, warp, support, bounds, seeded
multistart) and section B gates itself on the shipped fit_audit RMSE.
"""
import os
os.environ.setdefault("OMP_NUM_THREADS", "1")          # one BLAS thread per worker
os.environ.setdefault("OPENBLAS_NUM_THREADS", "1")
os.environ.setdefault("VECLIB_MAXIMUM_THREADS", "1")

import argparse
import itertools
import json
import multiprocessing as mp
import re
import sys
from pathlib import Path

import numpy as np
from scipy.optimize import least_squares, nnls

ROOT = Path(__file__).resolve().parents[2]
DATA = ROOT / "data"
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from engine.common.spectral import resample, resample_dye, density   # noqa: E402
from portra_stocks import STOCKS                                      # noqa: E402

GRID = np.arange(400, 701, 1.0)
BW = np.arange(380.0, 801.0, 1.0)
CH = ("cyan", "magenta", "yellow")

# fit settings, identical to portra_decompose.py
SHIFT_BOUND = 25.0
WIDTH_BOUND = {"cyan": (0.85, 1.15), "magenta": (0.5, 2.0), "yellow": (0.5, 2.0)}
N_STARTS = 64
MULTISTART_SEED = 20260819
AMP_START_RANGE = (0.2, 3.0)
P0 = [1.0, 1.0, 1.0, 0, 0, 0, 1.0, 1.0, 1.0]
FIT_LO = [0, 0, 0] + [-SHIFT_BOUND] * 3 + [WIDTH_BOUND[k][0] for k in CH]
FIT_HI = [10, 10, 10] + [SHIFT_BOUND] * 3 + [WIDTH_BOUND[k][1] for k in CH]

# scan and densitometer model
LED_COLS = ("R100_G0_B0", "R0_G100_B0", "R0_G0_B100")
LEVELS = (0.0, 0.55, 1.1, 1.65, 2.2)
TRIPLETS = np.array(list(itertools.product(LEVELS, repeat=3)))      # 125 x 3
UNEQUAL = ~((TRIPLETS[:, 0] == TRIPLETS[:, 1]) & (TRIPLETS[:, 1] == TRIPLETS[:, 2]))
AMOUNT_BOUNDS = (-0.5, 6.0)          # the shipped Status M engine's clip
NEG_TOL = 1e-3                       # a solved amount below -NEG_TOL counts as negative (zero-amount inputs solve within ~1e-6 of 0)
RESID_FAIL = 1e-4                    # scan residual (D) above which an inversion failed
PARITY_TOL = 2e-5                    # D, aggregate RMSE (shipped value has 5 decimals)
CURVE_PARITY_TOL = 1.5e-4            # peak-normalised dye curves (shipped values have 4 decimals)

BASIS_FILES = {
    "vision3":    "Vision3_dye_density.json",
    "e100":       "EktachromeE100_dye_density.json",
    "provia100f": "Provia100F_dye_density.json",
    "velvia50":   "Velvia50_dye_density.json",
    "velvia100":  "Velvia100_dye_density.json",
    "v3_50d":     "Vision3_50D_dye_density.json",
    "v3_200t":    "Vision3_200T_dye_density.json",
    "v3_250d":    "Vision3_250D_dye_density.json",
    "v3_500t":    "Vision3_500T_dye_density.json",
}
SINGLE_V3 = ("v3_50d", "v3_200t", "v3_250d", "v3_500t")
V3_LOO_FILES = {t: tuple(m for m in SINGLE_V3 if m != "v3_" + t) for t in ("50d", "200t", "250d")}

# section C: 500T's traced neutral ends at 640 nm, so it is a basis member only
CYAN_TARGETS = ("50d", "200t", "250d")
GATED_CUTS = (700, 718)        # the fleet's support edge; the Fujifilm-family traced tail
LIMIT_CUTS = (670, 680)        # published peak 3-15 nm beyond the support: reported, not gated
TAIL = np.arange(701.0, 719.0)  # 701-718 nm, the span of Fujicolor 100's traced tail


# ---------- basis loading (matches portra_decompose.py) ----------
def _nan_array(v):
    return np.array([np.nan if x is None else x for x in v], float)


def _make_basis(curves):
    """Peak-normalise each dye on BW and record its peak wavelength."""
    curves = {k: v / v.max() for k, v in curves.items()}
    return {"curves": curves,
            "peak": {k: float(BW[np.argmax(v)]) for k, v in curves.items()}}


def load_basis(name):
    if name == "parametric":
        def asym(peak, wl, wr):
            s = np.where(BW < peak, wl, wr)
            return np.exp(-0.5 * ((BW - peak) / s) ** 2)
        return _make_basis({"cyan": asym(680.0, 45.0, 30.0),
                            "magenta": asym(540.0, 35.0, 40.0),
                            "yellow": asym(440.0, 30.0, 35.0)})
    fc = json.load(open(DATA / "films" / BASIS_FILES[name]))["shared_full_curves"]
    w = np.array(fc["wavelength_nm"], float)
    curves = {}
    for k in CH:
        v = _nan_array(fc[k])
        m = ~np.isnan(v)
        curves[k] = np.interp(BW, w[m], v[m], left=v[m][0], right=v[m][-1])
    return _make_basis(curves)


def load_v3_loo(left_out):
    """Mean of the peak-normalised shared_full_curves of the other three single-stock
    Vision3 sets, peak-normalised again; held beyond the support where all three are defined."""
    curves = {}
    for k in CH:
        stack, inside = [], np.ones_like(BW, bool)
        for member in V3_LOO_FILES[left_out]:
            fc = json.load(open(DATA / "films" / BASIS_FILES[member]))["shared_full_curves"]
            w = np.array(fc["wavelength_nm"], float)
            v = _nan_array(fc[k])
            m = ~np.isnan(v)
            vn = v[m] / v[m].max()
            stack.append(np.interp(BW, w[m], vn))
            inside &= (BW >= w[m].min()) & (BW <= w[m].max())
        mean = np.mean(stack, axis=0)
        curves[k] = np.interp(BW, BW[inside], mean[inside],
                              left=mean[inside][0], right=mean[inside][-1])
    return _make_basis(curves)


def warp(basis, name, s, w, grid=GRID):
    """Basis dye interpolated onto peak + (l - peak)/w - s, ends held."""
    p = basis["peak"][name]
    src = p + (grid - p) / w - s
    v = basis["curves"][name]
    return np.interp(src, BW, v, left=v[0], right=v[-1])


def fitted_dyes(basis, x, grid=GRID):
    """(3, N) per-layer curves: amplitude x warped basis dye (unit amount = midscale neutral)."""
    a = x[0:3]
    s = x[3:6]
    w = x[6:9]
    return np.array([a[i] * warp(basis, k, s[i], w[i], grid) for i, k in enumerate(CH)])


# ---------- the fit (one job per spec; run in worker processes) ----------
def fit_job(spec):
    basis, agg, mask = spec["basis"], spec["agg"], spec["mask"]
    tail_wl, tail_agg = spec.get("tail_wl"), spec.get("tail_agg")

    if spec.get("mode") == "amp":          # amplitudes only, shifts 0, widths 1
        cols = np.array([warp(basis, k, 0.0, 1.0) for k in CH])
        amps, _ = nnls(cols[:, mask].T, agg[mask])
        x = np.concatenate([amps, [0, 0, 0], [1, 1, 1]])
        r = (amps @ cols - agg)[mask]
        return {"x": x, "rmse": float(np.sqrt(np.mean(r ** 2)))}

    def model(p, grid=GRID):
        return fitted_dyes(basis, p, grid).sum(axis=0)

    def resid(p):
        r = (model(p) - agg)[mask]
        if tail_wl is not None:
            r = np.concatenate([r, model(p, tail_wl) - tail_agg])
        return r

    def run(start):
        return least_squares(resid, start, bounds=(FIT_LO, FIT_HI), method="trf",
                             max_nfev=20000)

    def rms(sol):
        return float(np.sqrt(np.mean(np.asarray(resid(sol.x)) ** 2)))

    sol = run(P0)
    best = rms(sol)
    rng = np.random.default_rng(MULTISTART_SEED)
    lo, hi = np.asarray(FIT_LO, float), np.asarray(FIT_HI, float)
    amp_hi = np.minimum(hi[:3], AMP_START_RANGE[1])
    for _ in range(1, N_STARTS + 1):
        s0 = np.asarray(P0, float).copy()
        s0[:3] = rng.uniform(AMP_START_RANGE[0], amp_hi)
        s0[3:] = lo[3:] + rng.random(6) * (hi[3:] - lo[3:])
        try:
            cand = run(s0)
        except Exception:                      # a diverged start is not an error
            continue
        v = rms(cand)
        if v < best - 1e-12:                   # strict improvement only
            sol, best = cand, v
    return {"x": np.asarray(sol.x, float), "rmse": best}


def run_fits(specs, nproc):
    if nproc <= 1 or len(specs) == 1:
        return [fit_job(s) for s in specs]
    with mp.get_context("fork").Pool(min(nproc, len(specs))) as pool:
        return pool.map(fit_job, specs, chunksize=1)


# ---------- scan and densitometer model ----------
def load_leds():
    t = np.genfromtxt(DATA / "equipment" / "film_scanner_SPD_combined.csv",
                      delimiter=",", names=True)
    wl = t["wavelength_nm"]
    return np.array([np.interp(GRID, wl, t[c], left=0, right=0) for c in LED_COLS])


def load_status(fname):
    j = json.load(open(DATA / "standards" / fname))
    wl = np.array(j["wavelength_nm"], float)
    r = j["responsivity_linear_peak1"]
    W = np.array([np.interp(GRID, wl, np.array(r[k], float), left=0, right=0)
                  for k in ("red", "green", "blue")])
    return W / W.sum(axis=1, keepdims=True)


def make_phi(leds, dmin=None):
    """Scan weights: LED x 10^-Dmin(lambda) of the target (masked), rows summing to 1."""
    phi = leds * (10.0 ** -dmin) if dmin is not None else leds.copy()
    return phi / phi.sum(axis=1, keepdims=True)


def scan_error(phi, W, dye_ref, dye_cand):
    """Forward the 125 amount triplets through dye_ref and phi, invert with dye_cand
    (bounds -0.5..6.0, started at the true amounts), and compare densitometer readings."""
    q = TRIPLETS
    target = density(phi, q, dye_ref)
    sol = np.empty_like(q)
    res = np.empty(len(q))
    for i in range(len(q)):
        def fun(x, t=target[i]):
            return density(phi, x, dye_cand)[0] - t
        r = least_squares(fun, q[i], bounds=AMOUNT_BOUNDS, method="trf",
                          xtol=1e-12, ftol=1e-12, gtol=1e-12)
        sol[i] = r.x
        res[i] = np.abs(r.fun).max()
    err = np.abs(density(W, sol, dye_cand) - density(W, q, dye_ref))[UNEQUAL]
    return {"max": err.max(axis=0), "mean": err.mean(axis=0),
            "neg": float(np.mean((sol < -NEG_TOL).any(axis=1))),
            "fail": float(np.mean(res > RESID_FAIL))}


def fmt3(v):
    return " ".join("%.4f" % x for x in v)


# ---------- section A ----------
def _defined_span(wl, v):
    m = ~np.isnan(v)
    return float(wl[m].min()), float(wl[m].max())


def _on_grid(wl, v):
    """Defined samples interpolated onto GRID, ends held (used only where a span mask allows,
    and for the D-min of the scan mask, where the two blue-most samples are held)."""
    m = ~np.isnan(v)
    return np.interp(GRID, wl[m], v[m])


def target_250d():
    j = json.load(open(DATA / "films" / "Vision3_250D_dye_density.json"))
    fc = j["shared_full_curves"]
    wl = np.array(fc["wavelength_nm"], float)
    cur = {k: _nan_array(fc[k]) for k in CH}
    common = ~np.isnan(cur["cyan"]) & ~np.isnan(cur["magenta"]) & ~np.isnan(cur["yellow"])
    truth = np.array([resample_dye(wl[common], cur[k][common], GRID) for k in CH])
    mw, mv = np.array(j["midscale_neutral"]["wavelength_nm"], float), _nan_array(j["midscale_neutral"]["density"])
    dw, dv = np.array(j["minimum_density"]["wavelength_nm"], float), _nan_array(j["minimum_density"]["density"])
    agg = _on_grid(mw, mv) - _on_grid(dw, dv)
    spans = [(wl[common].min(), wl[common].max()), _defined_span(mw, mv), _defined_span(dw, dv)]
    lo, hi = max(s[0] for s in spans), min(s[1] for s in spans)
    return {"name": "250D", "truth": truth, "agg": agg, "mask": (GRID >= lo) & (GRID <= hi),
            "dmin": _on_grid(dw, dv), "status": "StatusM_ISO5-3.json", "masked": True,
            "bases": ["v3_loo", "e100", "provia100f", "velvia50", "velvia100", "parametric",
                      "v3_loo_unwarped"]}


def target_e100():
    j = json.load(open(DATA / "films" / "EktachromeE100_dye_density.json"))
    fc = j["fine_curves_1nm"]
    wl = np.array(fc["wavelength_nm"], float)
    cur = {k: _nan_array(fc[k]) for k in CH}
    nv = _nan_array(j["published_neutral_midscale_1nm"]["values"])
    # the neutral carries no axis of its own: it is taken on the fine_curves_1nm axis
    if nv.size != wl.size:
        raise SystemExit("published_neutral_midscale_1nm has %d values, fine_curves_1nm %d "
                         "wavelengths: the shared axis assumption fails" % (nv.size, wl.size))
    truth = np.array([resample_dye(wl[~np.isnan(cur[k])], cur[k][~np.isnan(cur[k])], GRID)
                      for k in CH])
    common = ~np.isnan(nv)
    for k in CH:
        common &= ~np.isnan(cur[k])
    agg = np.interp(GRID, wl[common], nv[common])
    mask = (GRID >= wl[common].min()) & (GRID <= wl[common].max())
    return {"name": "E100", "truth": truth, "agg": agg, "mask": mask, "dmin": None,
            "status": "StatusA_ISO5-3.json", "masked": False,
            "bases": ["vision3", "provia100f", "velvia50", "velvia100", "parametric", "e100"]}


def section_a(nproc, leds):
    print("=" * 118)
    print("SECTION A: KNOWN-ANSWER SPLIT TEST")
    print("Amounts are in neutral-forming units: truth dye k = a*_k x published curve k, candidate dye k = "
          "fitted amplitude x warped basis. Scan inversion: 125 triplets, bounds %.1f..%.1f, errors over the "
          "120 unequal triplets, shares over all 125." % AMOUNT_BOUNDS)
    print("=" * 118)
    targets = [target_250d(), target_e100()]
    specs, tags = [], []
    for t in targets:
        for b in t["bases"]:
            if b == "v3_loo":
                basis, mode = load_v3_loo("250d"), "warp"
            elif b == "v3_loo_unwarped":
                basis, mode = load_v3_loo("250d"), "amp"
            else:
                basis, mode = load_basis(b), "warp"
            specs.append({"basis": basis, "agg": t["agg"], "mask": t["mask"], "mode": mode})
            tags.append((t, b, basis))
    fits = run_fits(specs, nproc)

    lines = {}
    for (t, b, basis), f in zip(tags, fits):
        mask, truth = t["mask"], t["truth"]
        A = truth[:, mask].T
        astar, _ = nnls(A, t["agg"][mask])
        if b == t["bases"][0]:
            clos = float(np.sqrt(np.mean((A @ astar - t["agg"][mask]) ** 2)))
            print("\n%s: fit support %.0f-%.0f nm (%d samples); a* C/M/Y = %s; true closure RMSE %.4f D"
                  % (t["name"], GRID[mask][0], GRID[mask][-1], int(mask.sum()),
                     "/".join("%.4f" % v for v in astar), clos))
            print("%-5s %-16s %7s | %-20s | %7s %6s | %-23s | %-23s | %6s %6s"
                  % ("tgt", "basis", "aggRMSE", "per-layer RMSE C/M/Y", "cyan s", "cyan w",
                     "scan max err R/G/B", "scan mean err R/G/B", "neg%", "fail%"))
        x = f["x"]
        dye_c = fitted_dyes(basis, x)
        dye_t = astar[:, None] * truth
        layer = np.sqrt(np.mean((dye_c - dye_t)[:, mask] ** 2, axis=1))
        phi = make_phi(leds, t["dmin"] if t["masked"] else None)
        e = scan_error(phi, load_status(t["status"]), dye_t, dye_c)
        label = b + (" CONTROL" if (t["name"] == "E100" and b == "e100") else "")
        print("%-5s %-16s %.4f  | %s | %+7.2f %6.3f | %s | %s | %5.1f%% %5.1f%%"
              % (t["name"], label[:16], f["rmse"], fmt3(layer), x[3], x[6], fmt3(e["max"]),
                 fmt3(e["mean"]), 100 * e["neg"], 100 * e["fail"]))
        if (t["name"], b) in (("E100", "vision3"), ("250D", "e100")):
            lines[(t["name"], b)] = (float(layer.max()), f["rmse"])
    print("\nCONTROL: E100 on its own basis is circular (the basis is the target's coarse curves).")
    for (tn, b), (lay, rm) in lines.items():
        print("known-answer split: %s/%s worst per-layer RMSE %.4f D at aggregate RMSE %.4f D"
              % (tn, b, lay, rm))


# ---------- section B ----------
def load_stock(key):
    st = STOCKS[key]
    dj = json.load(open(DATA / "films" / st["curves_json"]))
    sp = dj["spectral"]
    swl = np.array(sp["wavelength_nm"], float)
    mid = resample(swl, sp["midscale_neutral"], GRID)
    dmin = resample(swl, sp["dmin"], GRID)
    try:
        ep = dj["digitization_audit"]["spectral_dye_density"]["endpoints"]
    except (KeyError, TypeError):
        raise SystemExit("%s carries no digitization_audit.spectral_dye_density.endpoints block"
                         % st["curves_json"])
    lo = max(max(v["wavelength_range_nm"][0] for v in ep.values()), float(swl.min()))
    hi = min(min(v["wavelength_range_nm"][1] for v in ep.values()), float(swl.max()))
    mask = (GRID >= lo) & (GRID <= hi)
    tail_wl = tail_agg = None
    if dj.get("spectral_full_support"):          # every traced sample is fitted
        fs = dj["spectral_full_support"]
        fw = np.array(fs["wavelength_nm"], float)
        fm, fd = _nan_array(fs["midscale_neutral"]), _nan_array(fs["dmin"])
        tm = (fw > GRID[-1]) & ~np.isnan(fm) & ~np.isnan(fd)
        tail_wl, tail_agg = fw[tm], (fm - fd)[tm]
    sj = json.load(open(DATA / "films" / st["dye_density_json"]))
    shipped = sj["fit_audit"]["aggregate_rmse_density"]
    sc = sj["shared_full_curves"]
    shipped_curves = np.stack([np.interp(GRID, np.array(sc["wavelength_nm"], float),
                                         _nan_array(sc[k])) for k in ("cyan", "magenta", "yellow")])
    return {"key": key, "name": st.get("display_name", key), "agg": mid - dmin, "dmin": dmin,
            "mask": mask, "tail_wl": tail_wl, "tail_agg": tail_agg, "shipped": float(shipped),
            "shipped_curves": shipped_curves}


def section_b(nproc, leds, keys):
    print("\n" + "=" * 118)
    print("SECTION B: SPREAD ACROSS SINGLE-STOCK VISION3 BASES ON THE C-41 FLEET")
    print("REFERENCE = the vision3 fit's curves (forward), CANDIDATE = the member's curves (inverse); "
          "Status M; PHI masked by the stock's D-min.")
    print("=" * 118)
    stocks = [load_stock(k) for k in keys]
    groups = {}                                    # identical inputs are fitted once
    for s in stocks:
        gk = (s["agg"].tobytes(), s["mask"].tobytes(),
              None if s["tail_wl"] is None else (s["tail_wl"].tobytes(), s["tail_agg"].tobytes()))
        groups.setdefault(gk, []).append(s)
    group_list = list(groups.values())
    members = ("vision3",) + SINGLE_V3
    bases = {m: load_basis(m) for m in members}
    specs = [{"basis": bases[m], "agg": g[0]["agg"], "mask": g[0]["mask"],
              "tail_wl": g[0]["tail_wl"], "tail_agg": g[0]["tail_agg"]}
             for g in group_list for m in members]
    fits = run_fits(specs, nproc)
    statusm = load_status("StatusM_ISO5-3.json")

    green_worst, beat, nmem = [], 0, 0
    n_stock_names = 0
    for gi, g in enumerate(group_list):
        res = dict(zip(members, fits[gi * len(members):(gi + 1) * len(members)]))
        names = "/".join(s["name"] for s in g)
        n_stock_names += len(g)
        ref = res["vision3"]
        print("\n%s" % names)
        dye_ref = fitted_dyes(bases["vision3"], ref["x"])
        norm_ref = dye_ref / dye_ref.max(axis=1, keepdims=True)
        failed = []
        for s in g:
            d = ref["rmse"] - s["shipped"]
            dc = float(np.max(np.abs(norm_ref - s["shipped_curves"])))
            bad = abs(d) > PARITY_TOL or dc > CURVE_PARITY_TOL
            print("  parity %-18s fitted vision3 aggRMSE %.5f  shipped fit_audit %.5f  diff %+.5f"
                  "  curves max|d| %.2e%s"
                  % (s["name"], ref["rmse"], s["shipped"], d, dc, "  PARITY FAIL" if bad else ""))
            if bad:
                failed.append(s["name"])
        if failed:
            # the member rows are only meaningful against a reproduced shipped fit
            raise SystemExit("PARITY FAIL on %s: this script's fit no longer reproduces the "
                             "shipped decomposition; nothing further is reported" % ", ".join(failed))
        phi = make_phi(leds, g[0]["dmin"])
        print("  %-9s %7s %9s | %-22s | %-23s | %-23s" % (
            "member", "aggRMSE", "cyan pk", "mean|dD| C/M/Y vs v3", "scan max err R/G/B", "scan mean err R/G/B"))
        print("  %-9s %.4f  %9.2f | %-22s | %-23s | %-23s" % (
            "vision3", ref["rmse"], bases["vision3"]["peak"]["cyan"] + ref["x"][3] * ref["x"][6],
            "(reference)", "-", "-"))
        worst = np.zeros(3)
        for m in SINGLE_V3:
            r = res[m]
            x = r["x"]
            dye_m = fitted_dyes(bases[m], x)
            norm_m = dye_m / dye_m.max(axis=1, keepdims=True)
            dd = np.mean(np.abs(norm_m - norm_ref), axis=1)
            e = scan_error(phi, statusm, dye_ref, dye_m)
            worst = np.maximum(worst, e["max"])
            better = r["rmse"] < ref["rmse"]
            beat += int(better)
            nmem += 1
            print("  %-9s %.4f%s %9.2f | %-22s | %-23s | %-23s" % (
                m, r["rmse"], "*" if better else " ", bases[m]["peak"]["cyan"] + x[3] * x[6],
                fmt3(dd), fmt3(e["max"]), fmt3(e["mean"])))
        nb = sum(res[m]["rmse"] < ref["rmse"] for m in SINGLE_V3)
        print("  summary %s: worst member scan max err R/G/B %s; members below vision3 aggRMSE: %d of %d (* marks them)"
              % (names, fmt3(worst), nb, len(SINGLE_V3)))
        green_worst.extend([worst[1]] * len(g))
    print("\nsingle-V3 spread: per-layer scan-to-Status-M max %.4f-%.4f D (green) over %d stocks; "
          "members beating vision3 aggregate RMSE: %d of %d fits"
          % (min(green_worst), max(green_worst), n_stock_names, beat, nmem))


# ---------- section C ----------
def cyan_target(t):
    """Published layers, aggregate (midscale - D-min) and the cyan peak's one-pixel top."""
    fname = BASIS_FILES["v3_" + t]
    j = json.load(open(DATA / "films" / fname))
    fc = j["shared_full_curves"]
    wl = np.array(fc["wavelength_nm"], float)
    cur = {k: _nan_array(fc[k]) for k in CH}
    cm = ~np.isnan(cur["cyan"])
    cw, cv = wl[cm], cur["cyan"][cm]
    i = int(np.argmax(cv))
    m = re.search(r"density = (-?[0-9.]+) \* y_px", j["digitization_audit"]["y_axis"]["device_to_data"])
    if m is None:
        raise SystemExit("%s: no density-per-pixel slope in digitization_audit.y_axis" % fname)
    px = abs(float(m.group(1)))
    lo_i = hi_i = i                       # contiguous run within one pixel of the maximum
    while lo_i > 0 and cv[lo_i - 1] >= cv[i] - px:
        lo_i -= 1
    while hi_i < cv.size - 1 and cv[hi_i + 1] >= cv[i] - px:
        hi_i += 1
    mw, mv = np.array(j["midscale_neutral"]["wavelength_nm"], float), _nan_array(j["midscale_neutral"]["density"])
    dw, dv = np.array(j["minimum_density"]["wavelength_nm"], float), _nan_array(j["minimum_density"]["density"])
    spans = [_defined_span(mw, mv), _defined_span(dw, dv)] + [_defined_span(wl, cur[k]) for k in CH]
    lo, hi = max(s[0] for s in spans), min(s[1] for s in spans)
    if hi < TAIL[-1]:
        raise SystemExit("%s: published curves end at %.0f nm, before %.0f" % (fname, hi, TAIL[-1]))

    def agg_at(g):
        return np.interp(g, mw[~np.isnan(mv)], mv[~np.isnan(mv)]) - np.interp(g, dw[~np.isnan(dv)], dv[~np.isnan(dv)])

    def truth_at(g):
        return np.array([np.interp(g, wl[~np.isnan(cur[k])], cur[k][~np.isnan(cur[k])]) for k in CH])

    g_all = np.concatenate([GRID[GRID >= lo], TAIL])     # a*: true closure on the whole 718 nm support
    astar, _ = nnls(truth_at(g_all).T, agg_at(g_all))
    return {"name": t.upper(), "lo": lo, "peak": float(cw[i]), "px": px,
            "top": (float(cw[lo_i]), float(cw[hi_i])), "agg_at": agg_at, "truth_at": truth_at,
            "astar": astar}


def cyan_basis(t, name):
    """'family' is the fleet's situation on a stock with a known answer: the family basis
    without the target. Any other name is one fixed basis for every target."""
    return load_v3_loo(t) if name == "family" else load_basis(name)


def section_c(nproc, basis_name="family"):
    print("\n" + "=" * 118)
    print("SECTION C: FITTED CYAN PEAK AND RED TAIL ON VISION3 STOCKS WITH PUBLISHED LAYERS")
    print("Basis = %s. Fitted peak = basis peak + sC x wC; published "
          "top = the 1 nm samples within one trace pixel of the cyan maximum. GATE: at cuts %s the fitted "
          "peak lies inside the published top. Cuts %s put the published peak beyond the support, as on "
          "the C-41 fleet: reported, not gated. Tail = %.0f-%.0f nm, fitted or extrapolated."
          % ("the other three single-stock Vision3 sets" if basis_name == "family" else basis_name,
             "/".join(map(str, GATED_CUTS)), "/".join(map(str, LIMIT_CUTS)), TAIL[0], TAIL[-1]))
    print("=" * 118)
    cuts = LIMIT_CUTS + GATED_CUTS
    targets = [cyan_target(t) for t in CYAN_TARGETS]
    bases = [cyan_basis(t, basis_name) for t in CYAN_TARGETS]
    specs = []
    for t, basis in zip(targets, bases):
        agg = t["agg_at"](GRID)
        for c in cuts:
            tw = TAIL[TAIL <= c] if c > GRID[-1] else None
            specs.append({"basis": basis, "agg": agg, "mask": (GRID >= t["lo"]) & (GRID <= min(c, GRID[-1])),
                          "tail_wl": tw, "tail_agg": None if tw is None else t["agg_at"](tw)})
    fits = iter(run_fits(specs, nproc))
    print("%-5s %4s %8s | %7s %7s %7s %6s | %-11s | %7s | %-18s | %-18s"
          % ("tgt", "cut", "aggRMSE", "pub pk", "fit pk", "err", "cyan w", "pub top",
             "in top", "tail agg rms/mean", "tail cyan rms/mean"))
    failed, gated_err, gated_tail, limit_err, limit_tail = [], [], [], [], []
    for t, basis in zip(targets, bases):
        agg_tail = t["agg_at"](TAIL)
        cyan_true = t["astar"][0] * t["truth_at"](TAIL)[0]
        for c in cuts:
            f = next(fits)
            x = f["x"]
            pk = basis["peak"]["cyan"] + x[3] * x[6]
            inside = t["top"][0] <= pk <= t["top"][1]
            ea = fitted_dyes(basis, x, TAIL).sum(axis=0) - agg_tail
            ec = fitted_dyes(basis, x, TAIL)[0] - cyan_true
            gated = c in GATED_CUTS
            verdict = ("yes" if inside else "NO") if gated else ("(yes)" if inside else "(no)")
            print("%-5s %4d %.5f  | %7.0f %7.2f %+7.2f %6.4f | %4.0f-%-6.0f | %7s | %.4f / %+.4f  | %.4f / %+.4f"
                  % (t["name"], c, f["rmse"], t["peak"], pk, pk - t["peak"], x[6], t["top"][0], t["top"][1],
                     verdict, np.sqrt(np.mean(ea ** 2)), ea.mean(), np.sqrt(np.mean(ec ** 2)), ec.mean()))
            if gated:
                gated_err.append(pk - t["peak"])
                if c == GRID[-1]:
                    gated_tail.append(float(np.sqrt(np.mean(ea ** 2))))
                if not inside:
                    failed.append("%s cut %d" % (t["name"], c))
            else:
                limit_err.append(pk - t["peak"])
                limit_tail.append(float(np.sqrt(np.mean(ea ** 2))))
        print("      %s: one trace pixel = %.4f D; a* C/M/Y = %s"
              % (t["name"], t["px"], "/".join("%.4f" % v for v in t["astar"])))
    print("\ncyan-peak known answer: fitted peak minus published %+.2f to %+.2f nm at cuts %s "
          "(gate: inside the published top); the %d nm fits miss the %.0f-%.0f nm aggregate by %.4f-%.4f D RMS. "
          "Published peak beyond the support (cuts %s): %+.2f to %+.2f nm, tail %.4f-%.4f D RMS."
          % (min(gated_err), max(gated_err), "/".join(map(str, GATED_CUTS)), GRID[-1], TAIL[0], TAIL[-1],
             min(gated_tail), max(gated_tail), "/".join(map(str, LIMIT_CUTS)), min(limit_err),
             max(limit_err), min(limit_tail), max(limit_tail)))
    if failed:
        raise SystemExit("CYAN PEAK FAIL on %s: the fitted cyan peak lies outside the published "
                         "one-pixel top" % ", ".join(failed))


def main():
    ap = argparse.ArgumentParser(description="Known-answer test of the C-41 surrogate dye split.")
    ap.add_argument("--section", choices=("A", "B", "C", "all"), default="all")
    ap.add_argument("--stocks", default="all",
                    help="comma list of STOCKS keys for section B (default: all twelve)")
    ap.add_argument("--c-basis", default="family", choices=("family", "parametric") + tuple(BASIS_FILES),
                    help="section C basis (default: family, the other three single-stock Vision3 sets)")
    ap.add_argument("--procs", type=int, default=min(8, os.cpu_count() or 1))
    a = ap.parse_args()
    keys = sorted(STOCKS) if a.stocks == "all" else [k.strip() for k in a.stocks.split(",") if k.strip()]
    bad = [k for k in keys if k not in STOCKS]
    if bad:
        raise SystemExit("unknown stock key(s): %s (known: %s)" % (", ".join(bad), ", ".join(sorted(STOCKS))))
    leds = load_leds()
    if a.section in ("A", "all"):
        section_a(a.procs, leds)
    if a.section in ("B", "all"):
        section_b(a.procs, leds, keys)
    if a.section in ("C", "all"):
        section_c(a.procs, a.c_basis)


if __name__ == "__main__":
    main()
