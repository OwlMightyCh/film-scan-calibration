#!/usr/bin/env python3
"""Colour matrix option of the ColorChecker calibration: a colour matrix for a print table, fitted to the roll's own chart.

Usage:
  colour_matrix.py REPORT.json [--strength 1.0] [--gamma GAMMA] [--matrix own|off] [--scanner own|sp3000|premier] [--out DIR] [--sheet FRAME,FRAME]
REPORT.json is a C-41 report of colorchecker_calibration.py. Only its measured patches and its inputs are read.
Without --gamma the fit uses the report's inputs.gamma, else the paper's default route_c41.default_gamma(paper). At another
Gamma node 1 keeps its slopes and Gain R/G/B follow Gamma (route_c41.gains_at_gamma): these are the values the user enters.
Writes matrix.json beside it, or in --out. --scanner sp3000 fits the colour matrix of the SP-3000 print table
(<Stock>_MinilabSP3000_DisplayP3.cube) and writes matrix_sp3000.json; --scanner premier does the same for Endura Premier
(<Stock>_EnduraPremier_DisplayP3.cube, matrix_premier.json). The print tables come from tables_for(stock, paper): a minilab
paper (Minilab or MinilabSP3000) gives the two tables Minilab (own) and MinilabSP3000 (sp3000), Portra Endura gives itself
(own) and Endura Premier (premier); any other paper gives its own table. Each print table has its own colour matrix; node 1 and Print Adjustment are the same for both. A roll
without a chart has no colour matrix: use the plain cube alone.

CHAIN (normalised Status M density k = OD / 3.30, P = 0.22):
  Status M cube -> node 1  Density Crosstalk, Hold Neutral OFF: the roll's three slopes
                -> node 2  Print Adjustment (Gamma, Gain R/G/B, Locus Stock)
                -> node 3  Density Crosstalk, Hold Neutral ON, Layer Basis Off: the colour matrix, six off-diagonal sliders x strength
                -> Print Shadows.dctl, a display rendering choice that this fit leaves out
                -> PLAIN print table (the plain cube)
  The result calls node 1 node_A_density_crosstalk, node 2 print_adjustment and node 3 node_B_density_crosstalk.
  Node 3 stands AFTER node 2: Hold Neutral keeps only balanced greys, and Gain R/G/B balances them. Ahead of Print
  Adjustment it turns the trims into a cast. The film model's greys follow the stock's own neutral series, slightly off R = G = B,
  so the colour matrix moves them a little (0.4 to 1.9 dE2000 on the Fujifilm 400 chart frame, 0.4 to 2.2 with sp3000). Two crosstalk nodes, because Hold Neutral cancels the slopes.
1. GREYS   the calibration tool's greys fit, unchanged: density of greys 19-23 against the film model.
2. MATRIX  six sliders, least squares on the dE2000 of the 18 colour patches against the real chart's colours, greys kept by
           Hold Neutral. Frame exposure (Gain) puts Neutral 5 on its reference L*; it belongs to the chart frame alone.
           Always the roll's own chart; no colour matrix is carried from one roll to another.
3. CHECK   every colour patch is left out once and predicted by a refit. NO_CLEAR_GAIN is a notice, not a block: on left-out
           patches the colour matrix does not beat the plain cube by MARGIN dE2000 AND by two standard errors of the paired difference.
Every number is evaluated after rounding to the slider step.
"""
import argparse, json, sys, tempfile, warnings  # noqa: E401
from datetime import datetime
from pathlib import Path
import numpy as np
ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "engine" / "colorchecker"), str(ROOT / "engine" / "c41"), str(ROOT)]
warnings.filterwarnings("ignore")
import colour  # noqa: E402
from scipy.optimize import brentq, least_squares  # noqa: E402
import route_c41 as rc, colorchecker_calibration as cc, locus_follow_dctl as lf, sheet_model  # noqa: E402,E401

OFFD, DIAG, PIVOT, N5 = rc.OFFD, rc.DIAG, rc.PIVOT, cc.N5
COL = np.arange(18)
MARGIN = 0.25                       # dE2000, as in the calibration tool's recommendation rule
OUTPUT = {"own": "matrix", "sp3000": "matrix_sp3000", "premier": "matrix_premier"}      # table key -> name of the result file
CMF = "CIE 1931 2 Degree Standard Observer"
# Chart colours the print is compared with: (reference set, viewing light). The first is the central case.
TARGETS = tuple((r, l) for r in ("babel_average", "cc_ohta") for l in ("D50", "D55", "D65"))


class MatrixUnavailable(Exception):
    """The chart or its print table cannot give a colour matrix."""


def tables_for(stock, paper):
    """Ordered (key, table token) of the print tables the stock's paper uses: a minilab paper has the two minilab
    tables Minilab (own) and MinilabSP3000 (sp3000); Portra Endura has itself (own) and Endura Premier (premier); any other
    paper has its own table."""
    if paper in ("Minilab", "MinilabSP3000"):
        return [("own", "Minilab"), ("sp3000", "MinilabSP3000")]
    if paper == "PortraEndura":
        return [("own", "PortraEndura"), ("premier", "EnduraPremier")]
    return [("own", paper)]


def chart_lab(ref, light):
    """Lab (24, 3) of the real chart under the light, adapted to D65 by CAT02 exactly as the print cube adapts the print: a perfect
    print of the chart scores 0.15 dE2000 at most (spectral sampling) before the display cube subtracts the paper's black, and up to 0.91
    after it: the target keeps the chart's own light, the fit sees the cube as delivered. Lab relative to the light's own white is another adaptation, 4.8 dE2000
    away on the blue patch."""
    sh = colour.SpectralShape(380, 730, 10)
    cm, il = colour.MSDS_CMFS[CMF].copy().align(sh), colour.SDS_ILLUMINANTS[light].copy().align(sh)
    xyz = np.stack([colour.sd_to_XYZ(s.copy().align(sh), cm, il) / 100 for s in colour.SDS_COLOURCHECKERS[ref].values()])
    d65 = lf.P3.whitepoint
    xyz = colour.adaptation.chromatic_adaptation_VonKries(xyz, colour.xy_to_XYZ(colour.CCS_ILLUMINANTS[CMF][light]),
                                                          colour.xy_to_XYZ(d65), transform="CAT02")
    return colour.XYZ_to_Lab(xyz, d65)


def matrix(p):
    """Node 3's 3x3 of the six off-diagonal sliders (OFFD order) with Hold Neutral on: rows sum to 1."""
    M = np.array([[0, p[0], p[1]], [p[2], 0, p[3]], [p[4], p[5], 0]], float)
    return M + np.diag(1 - M.sum(1))


class Roll:
    """One chart: measured patches, the greys fit (node 1 and Print Adjustment Gain R/G/B) and the chain into the plain print table."""

    def __init__(self, report, gamma=None, cubes=ROOT / "builds" / "print" / "DisplayP3", K=None, scanner="own", table=None):
        self.report = json.load(open(report)) if isinstance(report, (str, Path)) else report
        i = self.report["inputs"]
        if i.get("route", "c41") != "c41":
            raise MatrixUnavailable("the colour matrix needs a C-41 chart report")
        self.name = "/".join(Path(i["chart_file"]).parts[-3:])
        stock, paper = i["stock"], i["paper"]
        if stock not in rc.STOCKS:
            raise MatrixUnavailable("stock %r is not a key of portra_stocks.STOCKS" % stock)
        if table is None:
            tables = tables_for(stock, paper)
            if scanner not in dict(tables):
                raise MatrixUnavailable("no %s print table for %s on paper %s; the paper's tables are %s"
                                        % (scanner, stock, paper, ", ".join("%s (%s)" % kv for kv in tables)))
            table = dict(tables)[scanner]
        self.table = table
        self.cube_path = Path(cubes) / ("%s_%s_DisplayP3.cube" % (rc.cube_prefix(rc.STOCKS[stock]), table))
        if not self.cube_path.is_file():
            raise MatrixUnavailable("no print table cube for %s on %s: %s" % (stock, table, self.cube_path.name))
        fitted = rc.default_gamma(paper) if i.get("gamma") is None else i["gamma"]
        gamma = fitted if gamma is None else gamma
        # The greys fit works on densities, so the table a report was made with does not matter.
        paper_setup = table if rc.print_path(stock, table).is_file() else paper
        s = self.s = rc.Setup(stock, i["sensor"], paper_setup, i.get("locus", True), gamma, i.get("gain", 0.0))
        if str(Path(s.pr_path).resolve()) != str(self.cube_path.resolve()):
            s.pcube = sheet_model.cube(str(self.cube_path))
        P = self.report["patches"]
        self.K = np.array([[np.nan if v is None else v for v in p["measured_D"]] for p in P], float) / cc.DMAX if K is None else np.asarray(K, float)
        self.usable = np.array([bool(p["usable"]) for p in P]) & np.isfinite(self.K).all(1)
        if not self.usable[N5]:
            raise MatrixUnavailable("Neutral 5 is not usable in this chart")
        self.greys(float(fitted), float(i.get("target_gamma") or fitted))
        self.idx = COL[self.usable[COL]]
        if len(self.idx) < 12:
            raise MatrixUnavailable("%d usable colour patches; at least 12 needed" % len(self.idx))
        Kf = np.where(np.isfinite(self.K), self.K, 0.5)
        self.a = rc.node2a_k(s, Kf, self.va, "off")

    def greys(self, fitted, target_gamma):
        """The report's own greys fit, made at its Gamma; Gain R/G/B then follow the Gamma of the matrix."""
        s, st = self.s, rc.GREY_STAGE
        gamma, s.gamma, s.target_gamma = s.gamma, fitted, target_gamma
        _, cases, ic, spds = cc.light_set(self.report["inputs"]["light"])
        T0, _, err = cc.build_targets(s.make_model(), [cases[ic]], spds, s.n5_anchor(self.K))[0]
        if T0 is None:
            raise MatrixUnavailable("film model: %s" % err)
        ok = self.usable & np.isfinite(T0).all(1)
        idx = cc.fit_set(st, ok)
        if len(idx) < 4:
            raise MatrixUnavailable("the greys need at least 4 usable patches among 19-23")
        self.va = s.density_fit(self.K, s.target_lab(T0), idx, st)
        self.slope_limit = sorted(set(cc.at_limit_ids(s, st, self.va)) & set(DIAG))
        if gamma != fitted:
            s.gamma, s.target_gamma = gamma, gamma * target_gamma / fitted
            self.va.update(zip(rc.TRIM, rc.gains_at_gamma([self.va[t] for t in rc.TRIM], fitted, gamma)))

    # ---- chain ----
    def k_out(self, p, gain, a=None):
        k = lf.transform(self.a if a is None else a, self.s.curve, self.s.gamma, gain, PIVOT, trims=[self.va[t] for t in rc.TRIM])
        return PIVOT + (k - PIVOT) @ matrix(p).T        # the cube clips its input to [0, 1]

    def lab(self, p, gain):
        return rc.lab_of(self.s, self.k_out(p, gain))

    def gain_for(self, p, ref):
        """Frame exposure: the Gain that puts Neutral 5 on its reference L*."""
        f = lambda g: rc.lab_of(self.s, self.k_out(p, g, self.a[N5:N5 + 1]))[0, 0] - ref[N5, 0]
        lo, hi = -0.25, 0.35
        if f(lo) * f(hi) > 0:
            raise MatrixUnavailable("the chart frame's exposure lies outside the print's range")
        return brentq(f, lo, hi, xtol=1e-6)

    def de(self, p, ref, gain=None):
        return cc.de2000(self.lab(p, self.gain_for(p, ref) if gain is None else gain), ref)

    def round(self, p):
        return np.array([self.s.round_value(n, v) for n, v in zip(OFFD, p)])


def fit(r, ref, idx, start=None):
    """Six sliders fitted to the patches idx of one chart, rounded to the slider step."""
    lo, hi = (np.array([r.s.bound(n)[j] for n in OFFD]) for j in (0, 1))
    p = np.zeros(6) if start is None else np.asarray(start, float)
    for _ in range(3):              # the exposure depends weakly on the matrix, because Hold Neutral keeps the greys
        g = r.gain_for(p, ref)
        q = least_squares(lambda x: r.de(x, ref, g)[idx], np.clip(p, lo + 1e-6, hi - 1e-6), bounds=(lo, hi), diff_step=1e-4, x_scale=0.1).x
        done, p = np.abs(q - p).max() < 2e-4, q
        if done:
            break
    return r.round(p)


def clear_gain(d):
    """(clear, mean, standard error) of the paired left-out difference d = colour matrix - plain."""
    m, se = float(d.mean()), float(d.std(ddof=1) / len(d) ** 0.5)
    return bool(m < -MARGIN and m < -2 * se), m, se


def calibrate(r, strength=1.0, use="own"):
    ref, idx = chart_lab(*TARGETS[0]), r.idx
    zero = np.zeros(6)
    own = fit(r, ref, idx)
    folds = {int(i): fit(r, ref, idx[idx != i]) for i in idx}         # from zero: the full fit has seen the patch
    de = {"plain": r.de(zero, ref)[idx], "matrix": r.de(own, ref)[idx], "matrix_left_out": np.array([r.de(folds[int(i)], ref)[i] for i in idx])}
    clear, m, se = clear_gain(de["matrix_left_out"] - de["plain"])
    F = np.stack(list(folds.values()))
    jack = np.sqrt((len(F) - 1) / len(F) * ((F - F.mean(0)) ** 2).sum(0))
    cases = {"/".join(t): fit(r, chart_lab(*t), idx, own) for t in TARGETS[1:]}
    C = np.stack([own] + list(cases.values()))
    p = r.round((own if use == "own" else zero) * strength)
    gain = r.gain_for(p, ref)
    warn = []
    if r.slope_limit:
        warn.append("SLOPE_LIMIT: " + rc.SLOPE_WARNING + ".")
    if r.report["inputs"]["light"][:1] in "AP":
        warn.append("CHART_LIGHT: The chart was lit by tungsten light (%s) and the colour matrix aims at daylight colours, so it also corrects for that light. "
                    "Use a chart frame in daylight." % r.report["inputs"]["light"])
    if not clear:
        warn.append("NO_CLEAR_GAIN: on left-out patches the colour matrix changes the error by %+.2f dE2000 against the plain cube (standard error %.2f)." % (m, se))
    at = [r.s.ctl[n]["label"] for n, v in zip(OFFD, own) if abs(v) >= r.s.bound(n)[1] - r.s.bound(n)[2]]
    if at:
        warn.append("AT_LIMIT: colour matrix at a slider limit: %s." % ", ".join(at))
    if not r.s.pa["gain"]["min"] <= gain <= r.s.pa["gain"]["max"]:
        warn.append("EXPOSURE: the chart frame needs Gain %.3f, outside the slider." % gain)
    return dict(ref=ref, own=own, use=use, sliders=p, gain=gain, clear=clear, diff=m, diff_se=se, de=de, jack=jack, cases=cases,
                spread=np.ptp(C, axis=0), warnings=warn, strength=strength)


def node_values(r, p):
    s = r.s
    a = {**{n: r.va[n] for n in DIAG + OFFD}, "hold": 0, "basis": 0}
    b = {**{n: 1.0 for n in DIAG}, **dict(zip(OFFD, p)), "hold": 1, "basis": 0}
    c = dict(gamma=s.gamma, gain=s.gain, pivot=PIVOT, **{t: r.va[t] for t in rc.TRIM}, literal=0, stock=s.menu_index("stock", s.stock_id) if s.locus else 0)
    return a, b, c


def compiled_check(r, p, gain):
    """Max |dk| between the three compiled DCTL nodes and this script, on the usable patches."""
    a, b, c = node_values(r, p)
    K = r.K[r.usable]
    with tempfile.TemporaryDirectory() as tmp:
        xt, pa = rc.compiled_pair(tmp)
        k = xt.run(b, pa.run(dict(c, gain=gain), xt.run(a, K)))
    return float(np.abs(k - r.k_out(p, gain)[r.usable]).max())


def result(r, c):
    s, (a, b, n3) = r.s, node_values(r, c["sliders"])
    show = lambda ctl, v: {ctl[n]["label"]: cc.fval(s, n, v[n]) for n in ctl}
    lab = [s.ctl[n]["label"] for n in OFFD]
    named = lambda p: dict(zip(lab, np.round(p, 4).tolist()))
    dk = compiled_check(r, c["sliders"], c["gain"])
    return dict(format="colour-matrix 1", status="EXPERIMENTAL", generated=datetime.now().strftime("%Y-%m-%d %H:%M"),
                chart=r.name, inputs=dict(stock=s.stock, sensor=s.sensor, gamma=s.gamma, strength=c["strength"], print_cube=r.cube_path.name,
                                          target="/".join(TARGETS[0]), light=r.report["inputs"]["light"]),
                settings=dict(node_A_density_crosstalk=show(s.xt, a), print_adjustment=show(s.pa, n3), node_B_density_crosstalk=show(s.xt, b)),
                do_not_enter=bool(r.slope_limit),
                chart_frame_gain=round(c["gain"], 4), matrix_used=c["use"], warnings=c["warnings"],
                comparison=dict(mean_dE2000={k: float(v.mean()) for k, v in c["de"].items()}, left_out_minus_plain=c["diff"],
                                standard_error=c["diff_se"], clear_gain=c["clear"], margin=MARGIN,
                                patches=[cc.NAMES[i] for i in r.idx], per_patch={k: v.round(4).tolist() for k, v in c["de"].items()}),
                matrix_full=named(c["own"]), matrix_standard_error=named(c["jack"]), matrix_target_spread=named(c["spread"]),
                matrix_by_target={k: named(v) for k, v in c["cases"].items()},
                compiled_check=dict(max_dk=dk, passed=bool(dk <= cc.COMPILED_TOL)))


def show(R):
    print("\n%s  %s, Gamma %.2f, strength %.2f" % (R["chart"], R["inputs"]["stock"], R["inputs"]["gamma"], R["inputs"]["strength"]))
    for w in R["warnings"]:
        print("  WARNING " + w)
    for t, k in (("Node A (node 1): Density Crosstalk (roll)", "node_A_density_crosstalk"), ("Print Adjustment (node 2)", "print_adjustment"),
                 ("Node B (node 3), after Print Adjustment: Density Crosstalk (matrix: %s)" % R["matrix_used"], "node_B_density_crosstalk")):
        print("  %s\n    %s" % (t, "  ".join("%s %s" % x for x in R["settings"][k].items())))
    q = R["comparison"]
    m = q["mean_dE2000"]
    print("  colour patches, mean dE2000: plain %.2f, matrix %.2f, matrix on left-out patches %.2f (against plain %+.2f, standard error %.2f)"
          % (m["plain"], m["matrix"], m["matrix_left_out"], q["left_out_minus_plain"], q["standard_error"]))
    print("  %-22s %8s %8s %8s" % ("slider at full", "matrix", "std err", "spread"))
    for n in R["matrix_full"]:
        print("  %-22s %8.3f %8.3f %8.3f" % (n, R["matrix_full"][n], R["matrix_standard_error"][n], R["matrix_target_spread"][n]))
    c = R["compiled_check"]
    print("  chart frame Gain %.3f; compiled DCTL check %s (max |dk| %.1e)" % (R["chart_frame_gain"], "PASS" if c["passed"] else "FAIL", c["max_dk"]))


def sheet(r, c, frames, out, W=460):
    """Real frames of the roll, roll correction on: plain | matrix, at the chosen strength."""
    from PIL import Image, ImageDraw, ImageFont
    roll, cols, rows = Path(r.report["inputs"]["roll_dir"]), [("Plain", np.zeros(6)), ("Matrix", c["own"] * c["strength"])], []
    for f in frames:
        px, _ = cc.read_exr_rgb(roll / ("%s.exr" % f))
        q = max(1, max(px.shape[:2]) // W); h, w = px.shape[0] // q, px.shape[1] // q
        px = np.maximum(px[:h * q, :w * q].reshape(h, q, w, q, 3).mean((1, 3)), 1e-6).reshape(-1, 3)
        a = rc.node2a_k(r.s, rc.tetralerp_unit(r.s.sm, np.clip(-np.log10(px) / cc.DMAX, 0, 1)), r.va, "off")
        rows.append((f, [Image.fromarray(np.round(255 * np.clip(rc.tetralerp_unit(r.s.pcube, r.k_out(p, 0.0, a)), 0, 1)).astype(np.uint8).reshape(h, w, 3)) for _, p in cols]))
    pad, cw = 10, max(i.width for _, x in rows for i in x)
    im = Image.new("RGB", (len(cols) * (cw + pad) + pad, 34 + sum(x[0].height + pad for _, x in rows)), (110, 110, 110))
    d, font, y = ImageDraw.Draw(im), ImageFont.load_default(size=18), 34
    for j, (n, _) in enumerate(cols):
        d.text((pad + j * (cw + pad), 7), n, fill=(255, 255, 255), font=font)
    for f, x in rows:
        for j, i in enumerate(x):
            im.paste(i, (pad + j * (cw + pad), y))
        d.text((pad + 4, y + 4), f, fill=(255, 255, 0), font=font); y += x[0].height + pad
    im.save(out, icc_profile=Path("/System/Library/ColorSync/Profiles/Display P3.icc").read_bytes())


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("report")
    ap.add_argument("--strength", type=float, default=1.0)
    ap.add_argument("--gamma", type=float, default=None,
                    help="Gamma of the fit (default: the report's inputs.gamma, else the paper's default)")
    ap.add_argument("--matrix", choices=("own", "off"), default="own")
    ap.add_argument("--scanner", choices=tuple(OUTPUT), default="own", help="the print table the colour matrix is for")
    ap.add_argument("--out", type=Path, default=None, help="folder for the result (default: the report's own)")
    ap.add_argument("--sheet", default=None, help="frames, comma separated: writes a plain | matrix sheet")
    a = ap.parse_args(argv)
    if not 0 <= a.strength <= 1:
        ap.error("--strength lies between 0 and 1")
    try:
        r = Roll(a.report, a.gamma, scanner=a.scanner)
        c = calibrate(r, a.strength, a.matrix)
        R = result(r, c)
    except MatrixUnavailable as e:
        cc.fail(str(e))
    show(R)
    out = a.out or Path(a.report).resolve().parent
    out.mkdir(parents=True, exist_ok=True)
    stem = OUTPUT[a.scanner]
    (out / (stem + ".json")).write_text(json.dumps(R, indent=1) + "\n")
    print("  wrote %s" % (out / (stem + ".json")))
    if a.sheet:
        sheet(r, c, a.sheet.split(","), out / (stem + ".png"))
        print("  wrote %s" % (out / (stem + ".png")))
    return 0 if R["compiled_check"]["passed"] else 1


if __name__ == "__main__":
    sys.exit(main())
