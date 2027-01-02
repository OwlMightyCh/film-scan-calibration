#!/usr/bin/env python3
"""C-41 print route of the ColorChecker calibration: Density Crosstalk.dctl + Print Adjustment.dctl, Status M cube, print cube.

Holds everything specific to the C-41 route (setup, chain, target model, compiled check, preview
render, settings tables and report fragments). The route-neutral core is colorchecker_calibration.py; the route object is
`Setup` (one interface with route_ecn2.Ecn2Route, documented at the head of colorchecker_calibration.py).

CHAIN (per pixel, all in normalised density k = OD / 3.30):
  k = clip(D / 3.30, 0, 1) -> <Prefix>_StatusM.cube of the camera (tetrahedral)
  -> node 1  Density Crosstalk.dctl:   k = P + M (k - P),  P = 0.22,  M = Sn C Sn^-1  (Layer Basis Off: M = C)
  -> node 2  Print Adjustment.dctl     (Darkroom mode, Pivot 0.22, Gamma and Gain as given, Gain R/G/B fitted,
                                         optional Locus Stock curve of the roll's stock)
  -> optional node 3  Density Crosstalk.dctl (Hold Neutral On, Layer Basis Off: the colour matrix of colour_matrix.py)
  -> print cube (Display P3, sRGB encoded) -> CIELAB with the Display P3 white point.
In Resolve Print Shadows.dctl stands between these nodes and the print cube. It is a display rendering choice, so the fit, the
scores and the previews leave it out (SHADOWS_NOTE).
"""
import copy, html, json, re, shutil, tempfile
from pathlib import Path
import numpy as np
from scipy.optimize import brentq, least_squares

ROOT = Path(__file__).resolve().parents[2]
import sys
sys.path.insert(0, str(ROOT)); sys.path.insert(0, str(ROOT / "engine" / "c41")); sys.path.insert(0, str(Path(__file__).resolve().parent))
import colorchecker_calibration as cc                                             # noqa: E402
import chart_model as cp                                                # noqa: E402
from chart_model import DRAWN_TOL_NM, DRAWN_MIN_REL, BAND_MODES, LAYERS, untraced_bands, fleet_taper, extend_sens   # noqa: E402,F401
import chart_model as ca                                              # noqa: E402
import locus_follow_dctl as lf                                         # noqa: E402
import sheet_model                                                       # noqa: E402
from engine.common.lut import tetralerp_unit                           # noqa: E402
from portra_stocks import STOCKS, cube_prefix                          # noqa: E402

KEYS = tuple(STOCKS)
PIVOT = 0.22
XT_DCTL = ROOT / "dctl" / "output" / "Density Crosstalk.dctl"
PA_DCTL = ROOT / "dctl" / "output" / "Print Adjustment.dctl"
N5 = cp.N5
DIAG = ("cRR", "cGG", "cBB")
OFFD = ("cRG", "cRB", "cGR", "cGB", "cBR", "cBG")
TRIM = ("gainR", "gainG", "gainB")
PARAMS = DIAG + OFFD + TRIM
# ---- C-41 calibration: tone and balance from the greys in density ----
# Black (patch 24) stays out: it sits in the toe, where the sheet model departs from the scanned film.
GREY_STAGE = dict(name="G1", params=DIAG + TRIM, fit="greys", patches=tuple(range(18, 23)), objective="density", basis="off",
                  text="slopes + Gain R/G/B, density of greys 19-23 (white to neutral 3.5)")
STAGES = [
    dict(name="S0", params=(), fit="none", basis="off", text="no correction"),
    GREY_STAGE,
]
# Starting Gamma of the C-41 fit per paper (a viewing choice, judged by eye and measured nowhere); any other paper 1.0
PAPER_GAMMA = {"EnduraPremier": 1.00, "PortraEndura": 1.00, "Minilab": 1.00, "MinilabSP3000": 1.00}
GREYS_RULE = ("G1 is the setting to enter, whatever its dE. It matches the density of greys 19-23 to the model after "
              "node 2 and leaves every off-diagonal slider at 0, so the film keeps its own colour separation and the "
              "colour patches keep their dE")

SLOPE_WARNING = ("These values may be unreliable: a slope is at its limit, so the greys of this frame differ from the film model by more "
                 "than the slider corrects. Glare on the chart (slopes too high) or a shadow on its dark patches (slopes too low) can cause "
                 "this. Use a chart frame in even light")
CONTRAST_TEXT = ("the film has more contrast than the film model in at least one layer, so Gamma carries part of it: %.2f in place of "
                 "%.2f. The print keeps the contrast of Gamma %.2f. Start every frame of the roll from this Gamma. A shadow on the dark "
                 "patches of the chart looks the same: check that the light is even")
SHADOWS_NOTE = ("Place Print Shadows.dctl last, directly before the print table, and set its Paper to the paper of that table. The fit, the "
                "scores and the previews leave it out")


def default_gamma(paper):
    """Node 2 Gamma of a C-41 run without --gamma."""
    return PAPER_GAMMA.get(paper, 1.0)


def gains_at_gamma(gains, fitted, gamma, step=0.001, limit=0.25):
    """Gain R/G/B of a greys fit made at Gamma `fitted`, for a grade at `gamma`. Node 2 adds them after Gamma, so the offset that
    balances the greys grows with it: gain x gamma / fitted, to the slider step. fitted is node 2's Gamma, never the target's."""
    return [round(min(max(round(g * gamma / fitted / step) * step, -limit), limit), 6) + 0.0 for g in gains]


CAVEATS = (
    "The target is the engine's model of the stock, white-balanced on Neutral 5 under the declared spectrum: each layer's "
    "exposure is taken relative to that layer's exposure of Neutral 5, which removes the light's balance at Neutral 5 "
    "exactly, so the solved exposure is the same in every light case. Other patches, the other greys included, keep "
    "light-dependent differences according to their spectra. It is not a film measurement, and no part of the C-41 "
    "chain has a measured check.",
    "The fit cannot tell a processing error from an error in the stock model, the scanner or the anchor. A matrix "
    "can mimic an anchor error: measure the anchor first.",
    "A constant matrix does not correct a toe or shoulder shape change.",
    "The off-diagonal sliders are experimental.",
    "Node 3 (Density Crosstalk.dctl with Hold Neutral On) aims at the published colours of a real chart, seen through "
    "the print table. It is a colour rendering of scene colours, not a correction of a processing error, and an "
    "enlarger has no such step.",
    "The model treats the layers as independent (no interimage effect) and the layer sensitivities as fixed at every exposure.",
    "The chart's spectra are not measured; the two reference sets are scenarios. The model grid runs from 380 nm to "
    "700 nm, so every light case leaves out traced sensitivity outside that range; the report states its share. A sheet "
    "that draws a sensitivity curve only from 400 nm (three of the four Fuji sheets (Fujifilm 200, Fujifilm 400, Superia "
    "Premium 400)) leaves the band below it untraced: the model fills it with the median fall-off of the C-41 stocks "
    "traced there, a chosen prior, the 400 nm cut-off cases remove 380-399 nm of it, and the report gives the effect of "
    "the band at zero, at the references' extremes and held flat. Sensitivity tails beyond a curve's traced ends are zero "
    "in the model, and the report gives the effect of a fleet-capped tail.",
    "Held-out scores are conditional on the Neutral 5 anchor and the model; they do not show that the correction "
    "transfers to other frames.",
)
FOOTNOTE = ("Held-out: each usable patch except Neutral 5 is withheld and G1 refitted on the remaining patches, "
            "starting from the defaults; Neutral 5 anchors the target and is never held out. G1 is fitted on the "
            "greys only (19-23), so a colour patch never refits it: colour patches are out-of-fit and score their "
            "ordinary dE. Scores are conditional on the N5 anchor and the model.")
SAME_MASTER = ("Target and measurement pass through the same Gain and Locus Stock, and through the same Gamma unless Gamma carries "
               "film contrast (CONTRAST_IN_GAMMA); the fit then holds only for that master.")
SCOPE = ("Node 1 and Gain R/G/B were estimated jointly on one frame. Node 1 is a candidate roll correction, conditional "
         "on this chart's light and exposure, the scanner and the stock model: copy it to other clips of the roll as a "
         "hypothesis, and check it on frames under other light and exposure (a second chart frame, or the same chart on "
         "a known-good roll of the stock). Gain R/G/B hold this frame's light and any constant processing offset "
         "within their range of +-0.25 (+-0.825 D); a larger cast, or one away from the 0.22 pivot, passes into node 1 "
         "(the stage table lists the controls at a limit). They are tied to the current Gamma, Gain and Locus Stock: for another "
         "Gamma multiply them by new Gamma / current Gamma, and re-set them per shot. With CONTRAST_IN_GAMMA the current Gamma "
         "holds contrast of the roll, so start every clip from it.")
ROLL_TEXT = ("Illustration only; the tool makes no per-frame decision. "
             "The after render applies the recommended node 1 values and the node 2 master with this frame's Gain R/G/B; "
             "the node 3 colour matrix is not applied.")


# ---------------- DCTL parsing ----------------
_NUM = r"(-?\d+\.\d+(?:e[+-]\d+)?)f"


def parse_bases(path=XT_DCTL):
    """{identifier: (Sn, N)} from the Layer Basis blocks of Density Crosstalk.dctl; asserts |Sn N - I| < 1e-6."""
    text = Path(path).read_text()
    out = {}
    for m in re.finditer(r"(?:else )?if \(basis == (LB_\w+)\)\s*\{(.*?)\n    \}", text, re.S):
        ident, body = m.group(1), m.group(2)
        v = {k: float(x) for k, x in re.findall(r"\b([mn]\d\d) = " + _NUM, body)}
        need = ["m01", "m02", "m10", "m12", "m20", "m21"] + ["n%d%d" % (i, j) for i in range(3) for j in range(3)]
        if any(k not in v for k in need):
            cc.fail("%s: layer basis block %s is incomplete" % (Path(path).name, ident))
        Sn = np.array([[1, v["m01"], v["m02"]], [v["m10"], 1, v["m12"]], [v["m20"], v["m21"], 1]])
        N = np.array([[v["n%d%d" % (i, j)] for j in range(3)] for i in range(3)])
        err = np.abs(Sn @ N - np.eye(3)).max()
        if err >= 1e-6:
            cc.fail("%s: Sn N differs from I by %.3g" % (ident, err))
        out[ident] = (Sn, N)
    if not out:
        cc.fail("no layer basis blocks parsed from %s" % Path(path).name)
    return out


# ---------------- setup: files, controls, chain ----------------
def stock_stem(stock):
    """Datasheet stem of a registry stock (names the DCTL identifiers and the Locus curve key)."""
    return STOCKS[stock]["curves_json"].split("_datasheet_curves")[0]


def statusm_path(stock, sensor):
    return ROOT / "builds" / sensor / "c41" / ("%s_StatusM.cube" % cube_prefix(STOCKS[stock]))


def print_path(stock, paper):
    return ROOT / "builds" / "print" / "DisplayP3" / ("%s_%s_DisplayP3.cube" % (cube_prefix(STOCKS[stock]), paper))


class Setup:
    """Cubes, parsed controls, the stock's layer basis and Locus curve, and the node 2 master (the C-41 route object)."""
    route = "c41"
    route_label = None
    stages = STAGES
    params = PARAMS
    has_basis = True
    extra_keys = ("rms_density", "rms_density_before", "n_outside")
    CAVEATS, FOOTNOTE, SAME_MASTER, SCOPE, ROLL_TEXT = CAVEATS, FOOTNOTE, SAME_MASTER, SCOPE, ROLL_TEXT
    GREYS_RULE = GREYS_RULE
    chart_note = None

    def __init__(self, stock, sensor, paper, locus=True, gamma=1.0, gain=0.0, target_gamma=None):
        if stock not in STOCKS:
            cc.fail("stock %r is not a key of portra_stocks.STOCKS" % stock)
        self.stock, self.sensor, self.paper = stock, sensor, paper
        self.stem = stock_stem(stock)
        if not (ROOT / "data" / "films" / ("%s_spectral_sensitivity.json" % self.stem)).is_file():
            cc.fail("no spectral sensitivity data for %s: the model cannot predict the chart" % self.stem)
        self.prefix = cube_prefix(STOCKS[stock])
        self.sm_path, self.pr_path = statusm_path(stock, sensor), print_path(stock, paper)
        for p in (self.sm_path, self.pr_path, XT_DCTL, PA_DCTL):
            if not Path(p).is_file():
                cc.fail("file not found: %s" % p)
        self.xt, self.pa = cc.parse_controls(XT_DCTL), cc.parse_controls(PA_DCTL)
        self.ctl = {**self.xt, **self.pa}
        self.bases = parse_bases()
        self.basis_id = "LB_" + self.stem.upper()
        self.stock_id = "LS_" + self.stem.upper()
        if self.basis_id not in self.bases or self.basis_id not in self.xt["basis"]["ids"]:
            cc.fail("layer basis %s absent from %s" % (self.basis_id, XT_DCTL.name))
        if self.stock_id not in self.pa["stock"]["ids"]:
            cc.fail("Locus Stock %s absent from %s" % (self.stock_id, PA_DCTL.name))
        self.sn, self.n = self.bases[self.basis_id]
        self.locus = bool(locus)
        self.curve = None
        if self.locus:
            table = ca.parse_dctl()
            if self.stem not in table:
                cc.fail("no Locus curve for %s in %s" % (self.stem, PA_DCTL.name))
            self.curve = table[self.stem]["curve"]
        self.gamma, self.gain = float(gamma), float(gain)
        # Gamma of the target's print; it differs from node 2's only where shared_contrast moved film contrast into Gamma
        self.target_gamma = self.gamma if target_gamma is None else float(target_gamma)
        for opt, name, v in (("--gamma", "gamma", self.gamma), ("--gain", "gain", self.gain)):
            lo, hi, step = self.pa[name]["min"], self.pa[name]["max"], self.pa[name]["step"]
            if not lo <= v <= hi:
                cc.fail("%s %g lies outside the %s range %g..%g" % (opt, v, self.pa[name]["label"], lo, hi))
            if abs(round(v / step) * step - v) > 1e-9:
                cc.fail("%s %g is not a multiple of the slider step %g" % (opt, v, step))
        self.sm = sheet_model.cube(str(self.sm_path))
        self.pcube = sheet_model.cube(str(self.pr_path))
        self.defaults = {n: self.ctl[n]["default"] for n in PARAMS}
        self.separation = dict(error="not computed")

    def bound(self, n):
        c = self.ctl[n]
        return c["min"], c["max"], c["step"]

    def bracket_limit(self, n):
        """Largest light-scenario spread of control n before BRACKET_SPREAD: 0.02 D, so Gain R/G/B (k units) use 0.02 / DMAX."""
        return cc.BRACKET_SPREAD_MAX / cc.DMAX if n in TRIM else cc.BRACKET_SPREAD_MAX

    def round_value(self, n, v):
        lo, hi, step = self.bound(n)
        return round(float(min(max(round(v / step) * step, lo), hi)), 6)

    def menu_label(self, name, ident):
        c = self.ctl[name]
        return c["labels"][c["ids"].index(ident)]

    def menu_index(self, name, ident):
        return self.ctl[name]["ids"].index(ident)

    def basis_label(self, basis):
        return self.menu_label("basis", self.basis_id) if basis == "stock" else self.ctl["basis"]["labels"][0]

    def basis_for(self, basis):
        return (self.sn, self.n) if basis == "stock" else (np.eye(3), np.eye(3))

    # ---- route interface ----
    def stage_desc(self, st):
        return "%s (%s)" % (st["text"], self.basis_label(st["basis"]))

    def basis_fields(self, st):
        return dict(basis_label=self.basis_label(st["basis"]))

    def stage_de(self, K, tlab, vals, basis, idx=None):
        """Per-patch dE2000 of the rendered chart against the target Lab (rows idx; default all)."""
        idx = np.arange(len(K)) if idx is None else np.asarray(idx)
        return cc.de2000(lab_of(self, chain_k(self, K[idx], vals, basis)), tlab[idx][:, :3])

    def batch_residuals(self, K, tlab_rows, P, names, basis):
        """dE2000 of m parameter sets in one vectorised render: P (m, len(names)) -> (m, rows).

        K and tlab_rows are the patch rows (n, 3) of the fit; parameters not in names stay at their defaults."""
        setup = self
        P = np.atleast_2d(np.asarray(P, float))
        K = np.asarray(K, float)
        m, n = len(P), len(K)
        col = {q: i for i, q in enumerate(PARAMS)}
        V = np.tile([setup.defaults[q] for q in PARAMS], (m, 1))
        for j, nm in enumerate(names):
            V[:, col[nm]] = P[:, j]
        C = np.stack([V[:, [col[x] for x in row]] for row in (("cRR", "cRG", "cRB"), ("cGR", "cGG", "cGB"), ("cBR", "cBG", "cBB"))], 1)
        Sn, N = setup.basis_for(basis)
        M = np.einsum("ij,mjk,kl->mil", Sn, C, N)
        k = (PIVOT + np.einsum("mil,nl->mni", M, K - PIVOT)).reshape(m * n, 3)
        trims = np.repeat(V[:, [col[x] for x in TRIM]], n, axis=0)
        kout = lf.transform(k, setup.curve, setup.gamma, setup.gain, PIVOT, trims=trims)
        return cc.de2000(lab_of(setup, kout), np.tile(np.asarray(tlab_rows, float)[:, :3], (m, 1))).reshape(m, n)

    def density_fit(self, K, target, idx, stage):
        """Bounded least squares of a density stage on patches idx: corrected minus target density after node 2, before its clamp.

        target rows are target_lab's (24, 6) of the C-41 route. Values are rounded to the slider steps."""
        names, idx = list(stage["params"]), np.asarray(idx)
        lo, hi = (np.array([self.bound(n)[j] for n in names]) for j in (0, 1))

        def fun(x):
            k = chain_k(self, K[idx], dict(self.defaults, **dict(zip(names, x))), stage["basis"], clip=False)
            return ((k - target[idx, 3:]) * cc.DMAX).ravel()

        r = least_squares(fun, [self.defaults[n] for n in names], bounds=(lo, hi), xtol=1e-12, ftol=1e-12, gtol=1e-12)
        return dict(self.defaults, **{n: self.round_value(n, x) for n, x in zip(names, r.x)})

    def shared_contrast(self, K, T, usable):
        """Gamma of node 2 that brings slopes below the slider range back inside it, or None.

        A film with more contrast than the model needs slopes below 1. Their shared factor is a Gamma: the largest one below the
        target's, on the slider step, at which the unbounded G1 slopes clear both limits by two steps. The frame gets no such help,
        and stays flagged (SLOPE_LIMIT), where Gamma would take more than one slope may (a factor of the slope's lower limit),
        where Gain R/G/B leave their range (the cast, not the contrast, then pulls the slopes), or where a slope is at the
        upper limit: a lower Gamma raises every slope, and glare on the chart looks like that."""
        st = self.stages[-1]
        ok = np.asarray(usable) & np.isfinite(T).all(1)
        idx, target = cc.fit_set(st, ok), master_k(self, T, clip=False)
        at = self.density_fit(K, self.target_lab(T), idx, st)
        lo, hi, step = self.bound(DIAG[0])
        if min(at[n] for n in DIAG) > lo + step * 1.001:
            return None
        g_lo, _, g_step = self.bound("gamma")
        g_lo = max(g_lo, lo * self.target_gamma)
        names = list(st["params"])
        gamma = round(self.target_gamma - g_step, 6)
        while gamma >= g_lo - 1e-9:
            def fun(x):
                k = chain_k(self, K[idx], dict(self.defaults, **dict(zip(names, x))), st["basis"], master=(self.curve, gamma, self.gain), clip=False)
                return ((k - target[idx]) * cc.DMAX).ravel()
            x = least_squares(fun, [self.defaults[n] for n in names], xtol=1e-12, ftol=1e-12, gtol=1e-12).x
            s = x[:3]
            if s.max() > hi - 2 * step or any(not self.bound(n)[0] <= v <= self.bound(n)[1] for n, v in zip(names[3:], x[3:])):
                return None
            if s.min() >= lo + 2 * step:
                return gamma
            gamma = round(gamma - g_step, 6)
        return None

    def uncorrected(self):
        """The route of stage S0: node 2 at the target's Gamma, before shared_contrast."""
        if self.gamma == self.target_gamma:
            return self
        out = copy.copy(self)
        out.gamma = self.target_gamma
        return out

    def measure(self, D):
        return measured_k(self, D)

    def orientation_check(self, K):
        orientation_check(K)

    def n5_anchor(self, K):
        return float(K[N5, 1] * cc.DMAX)

    def preview_header(self):
        return "patch              scan D (R G B)          Status M D (R G B)      flags"

    def preview_row(self, p, D, K, flags):
        return "%2d %-13s %6.3f %6.3f %6.3f   %6.3f %6.3f %6.3f   %s" % ((p + 1, cc.NAMES[p]) + tuple(D) + tuple(K * cc.DMAX) + (" ".join(flags),))

    def make_model(self):
        return ChartModel(self.stock, self.sensor, self.sm_path)

    def target_flags(self, model, case, spds, T0, s0):
        """[(patch, flag, detail)] for the central case's rows without a target; also records the sensitivity bands."""
        r, light, cut = case
        self._band = sensitivity_bands(self.stem, light, spds[light])
        reasons = model.reasons(cc.ref_spectra(r), spds[light], cut, s0)
        det = dict(OUTSIDE_SUPPORT="a layer's log exposure lies outside the sheet's support in the central case",
                   OUTSIDE_CUBE="the model's scanner density leaves the Status M cube domain [0, %.2f] D in the central case" % cc.DMAX,
                   NEGATIVE_AMOUNT="the model needs a negative dye amount in a layer at this exposure (signed toe amounts); no target")
        return [(p, reasons[p], det[reasons[p]]) for p in range(24) if reasons[p]]

    def alternatives(self, model, case, spds, T0):
        """[dict(group, name, tlab)] (or dict(group, name, error)): the central target under each alternative treatment of
        sensitivity outside the traced span.

        tlab (24, 3) is the target Lab through the chain, NaN where no target. Each alternative re-solves the exposure on
        the same measured Neutral 5 green Status M density (as the central target does). Groups: "untraced band" (zero,
        the references' lowest and highest ratio, flat hold of an untraced band; the prior stays the model value),
        "short-wave tail" (a layer whose traced support starts above 380 nm, other than an untraced-band layer, filled
        below its first sample with the fleet cap), "long-wave tail" (every layer whose support ends below 700 nm,
        filled above its last sample with the fleet cap), "below 380 nm" (see cc.light_below_exposure)."""
        r, light, cut = case
        R, S = cc.ref_spectra(r), spds[light]
        n5 = float(T0[cc.N5, 1] * cc.DMAX)
        specs = []
        if untraced_bands(self.stem):
            names = dict(zero="zero", fleet_min="references' lowest", fleet_max="references' highest", hold="flat hold")
            for mode in BAND_MODES[1:]:
                specs.append(("untraced band", names[mode], extend_sens(model.sens_traced, self.stem, mode)[0], None))
        for layer, (edge, fill, _) in cp.tail_fill(self.stem, "short").items():
            sens = np.array(model.sens, float)
            band = cp.WL < edge
            sens[LAYERS.index(layer), band] = fill[band]
            specs.append(("short-wave tail", "%s below %g nm" % (layer, edge), sens, None))
        long_tail = cp.tail_fill(self.stem, "long")
        if long_tail:
            sens = np.array(model.sens, float)
            for layer, (edge, fill, _) in long_tail.items():
                band = cp.WL > edge
                sens[LAYERS.index(layer), band] = fill[band]
            specs.append(("long-wave tail", "all layers above their last traced sample", sens, None))
        if cut <= cp.WL[0]:
            contrib = cc.light_below_exposure(light, S, [cp.traced_sensitivity(self.stem, l) for l in LAYERS])
            if contrib is not None:
                specs.append(("below 380 nm", "patch reflectance held at 380 nm", np.array(model.sens, float),
                              R[:, :1] * contrib[None, :]))
        out = []
        keep = model.sens
        try:
            for group, name, sens, extra in specs:
                model.sens = sens
                try:
                    Ta, _ = model.target(R, S, cut, n5, extra=extra)
                except ValueError as e:
                    out.append(dict(group=group, name=name, error=str(e)))
                    continue
                out.append(dict(group=group, name=name, tlab=self.target_lab(Ta)))
        finally:
            model.sens = keep
        return out

    def target_lab(self, T):
        """Target rows of the fits: Lab (24, 3) with the target k after node 2, unclamped (24, 6)."""
        return np.hstack([target_lab(self, T), master_k(self, T, clip=False)])

    def target_ref(self, T0):
        self._T0 = np.asarray(T0, float)
        return (master_k(self, T0), master_k(self, T0, clip=False))

    def stage_extras(self, Kfill, v, basis, usable, ref):
        Tm0, Tm0u = ref
        dres = (chain_k(self, Kfill, v, basis) - Tm0)[usable] * cc.DMAX
        ku = chain_k(self, Kfill, v, basis, clip=False)
        dresu = (ku - Tm0u)[usable] * cc.DMAX
        return dict(rms_density=float(np.sqrt((dres ** 2).mean())), rms_density_before=float(np.sqrt((dresu ** 2).mean())),
                    n_outside=int(((ku[usable] < -1e-9) | (ku[usable] > 1 + 1e-9)).sum()))

    def target_outside(self, ref, usable):
        Tm0u = ref[1]
        return int(((Tm0u[usable] < -1e-9) | (Tm0u[usable] > 1 + 1e-9)).sum())

    def recommended_flags(self, Kfill, rec, rec_stage, usable, flag_rows, flags_by_patch):
        if self.gamma != self.target_gamma:
            flag_rows.append(dict(flag="CONTRAST_IN_GAMMA", where=rec["name"], detail=CONTRAST_TEXT % (self.gamma, self.target_gamma, self.target_gamma)))
        if set(rec["at_limit"]) & set(DIAG):
            flag_rows.append(dict(flag="SLOPE_LIMIT", where=rec["name"], detail=SLOPE_WARNING))
        kc = chain_k(self, Kfill, rec["values"], rec_stage["basis"], clip=False)
        for p in np.flatnonzero(usable):
            if (kc[p] < -1e-9).any() or (kc[p] > 1 + 1e-9).any():
                flag_rows.append(dict(flag="INPUT_CLIP", where="%s, patch %d (%s)" % (rec["name"], p + 1, cc.NAMES[p]),
                                      detail="corrected k %s leaves [0, 1]" % np.round(kc[p], 4).tolist()))
                flags_by_patch[p].append("INPUT_CLIP")
        # Locus fallback: with Locus Stock set and a non-identity master, the red/blue departure is held constant outside the
        # curve's support (s_ext clips the green); flag each usable patch whose input or destination green leaves it
        if self.locus and (self.gamma != 1.0 or self.target_gamma != 1.0 or self.gain != 0.0):
            k3 = node2a_k(self, Kfill, rec["values"], rec_stage["basis"])
            for which, X, gamma in (("measurement", k3, self.gamma), ("target", self._T0, self.target_gamma)):
                g = X[:, 1]
                for p in np.flatnonzero(usable):
                    ends = [nm for nm, x in (("input", g[p]), ("destination", float(lf.destination(X[p:p + 1], gamma, self.gain, PIVOT)[0])))
                            if not self.curve.supported(x)]
                    if ends:
                        flag_rows.append(dict(flag="LOCUS_FALLBACK", where="patch %d (%s)" % (p + 1, cc.NAMES[p]),
                                              detail="%s green %s outside the Locus curve support %.4f-%.4f k; the departure is held constant"
                                              % (which, " and ".join(ends), self.curve.g[0], self.curve.g[-1])))
                        if "LOCUS_FALLBACK" not in flags_by_patch[p]:
                            flags_by_patch[p].append("LOCUS_FALLBACK")
        band = getattr(self, "_band", None) or {}
        for layer, b in band.get("unmeasured", {}).items():
            flag_rows.append(dict(flag="UNMEASURED_BAND", where=layer, detail=band_text(b)))

    def compiled_check(self, K, vals, basis):
        return compiled_check(self, K, vals, basis)

    def cc_fail_text(self, dk):
        return "FAIL: max |dk| %.3g exceeds %.0e between the compiled DCTLs and the Python emulation." % (dk, cc.COMPILED_TOL)

    def cc_pass_text(self, dk, n):
        return "PASS: max |dk| %.3g (limit %.0e) over %d usable patches through both compiled DCTLs." % (dk, cc.COMPILED_TOL, n)

    def render_before(self, px):
        return render_rgb8(self, px, self.defaults, "off", (self.curve, self.target_gamma, self.gain))

    def render_after(self, px, vals, basis):
        return render_rgb8(self, px, vals, basis, (self.curve, self.gamma, self.gain))

    def settings(self, rec_stage, rec_vals):
        xt_set, pa_set = settings_tables(self, rec_stage, rec_vals, self.locus)
        return dict(density_crosstalk=xt_set, print_adjustment=pa_set)

    def patch_columns(self, Kfill, K, T0, rec_vals, basis, ref):
        Tm0, Tm0u = ref
        Kc = chain_k(self, Kfill, rec_vals, basis)
        Kcu = chain_k(self, Kfill, rec_vals, basis, clip=False)
        return dict(measured_D=K * cc.DMAX, target_D=T0 * cc.DMAX, corrected_D=Kc * cc.DMAX, target_master_D=Tm0 * cc.DMAX,
                    residual_D=(Kc - Tm0) * cc.DMAX, residual_before_D=(Kcu - Tm0u) * cc.DMAX)

    def inputs_record(self, a, roll, chart, jobs, corners):
        return dict(roll_dir=str(roll), chart_file=str(chart), stock=a.stock, sensor=a.sensor, paper=a.paper,
                    corners=corners, window=a.window, exclude=a.exclude, light=a.light, gamma=self.gamma,
                    gain=a.gain, locus=self.locus, jobs=jobs, batch_jacobian=cc.BATCH_JAC, pivot=PIVOT, literal_pow=False,
                    hold_neutral=False, route="c41", method="greys",
                    **({} if self.gamma == self.target_gamma else dict(target_gamma=self.target_gamma)))

    def files(self):
        return dict(status_m_cube=self.sm_path, print_cube=self.pr_path, density_crosstalk_dctl=XT_DCTL, print_adjustment_dctl=PA_DCTL)

    def extra_json(self, s0, model):
        b = getattr(self, "_band", None) or {}
        return dict(uv_omitted_weight=b.get("below", {}), ir_omitted_weight=b.get("above", {}), unmeasured_band=b.get("unmeasured", {}),
                    colour_separation=self.separation)

    # ---- report fragments ----
    def title_stock(self, i):
        return i["stock"]

    def inputs_rows(self, R):
        i = R["inputs"]
        return [("Roll", i["roll_dir"]), ("Chart frame", i["chart_file"]), ("Stock", i["stock"]), ("Sensor", i["sensor"]),
                ("Paper", i["paper"]), ("Light set", "%s, central %s" % (R["light"]["label"], R["light"]["central"])),
                ("Node 2 master", "Gamma %s, Gain %s, Locus Stock %s" % (cc.f2(i["gamma"]), cc.f2(i["gain"], 3), R["settings"]["print_adjustment"]["Locus Stock"]))] + self.band_rows(R)

    def band_rows(self, R):
        """Inputs rows of the traced-sensitivity bands outside the 380-700 nm grid (central light, flat reflector)."""
        x = R["extra"]
        out = []
        for key, text in (("uv_omitted_weight", "below 380 nm"), ("ir_omitted_weight", "above 700 nm")):
            if x.get(key):
                out.append(("Layer exposure %s left out (central light, flat reflector)" % text,
                            ", ".join("%s %.2f%%" % (k, 100 * v) for k, v in x[key].items())))
        for k, b in (x.get("unmeasured_band") or {}).items():
            out.append(("Untraced band, %s layer (chosen prior)" % k, band_text(b)))
        return out

    def rec_line(self, rec):
        return ("<p>Recommended stage: <b>%s</b> (%s; Layer Basis %s).</p>"
                % (rec["name"], cc.html.escape(rec["text"]), cc.html.escape(rec["basis_label"])))

    def settings_html(self, R):
        h = ["<p class='bad'><b>%s.</b></p>" % html.escape(f["detail"]) for f in R["flags"] if f["flag"] == "SLOPE_LIMIT"]
        h += ["<p>Gamma: %s.</p>" % html.escape(f["detail"]) for f in R["flags"] if f["flag"] == "CONTRAST_IN_GAMMA"]
        for title_, key in (("Density Crosstalk.dctl (node 1)", "density_crosstalk"), ("Print Adjustment.dctl (node 2)", "print_adjustment")):
            h.append("<h3>%s</h3>" % title_ + cc.table(["Control", "Value"], list(R["settings"][key].items())))
        for m in R.get("matrices", []):
            M = m["result"]
            q = M["comparison"]["mean_dE2000"]
            h.append("<h3>Density Crosstalk.dctl (node 3, optional)</h3>")
            h.append("<p>Print table: %s</p>" % html.escape(M["inputs"]["print_cube"]))
            h.append(cc.table(["Control", "Value"], list(M["settings"]["node_B_density_crosstalk"].items())))
            h.append("<p>Colour patches, mean dE2000: plain %s, matrix %s, matrix left-out %s.</p>"
                     % (cc.f2(q["plain"]), cc.f2(q["matrix"]), cc.f2(q["matrix_left_out"])))
            h.append("<p>%s</p>" % ("Warnings: " + html.escape("; ".join(M["warnings"])) if M["warnings"] else "Warnings: none"))
            h.append("<p>Leave this node out to keep the greys correction alone.</p>")
        h.append("<p>%s.</p>" % SHADOWS_NOTE)
        h.append("<p>%s</p>" % html.escape(separation_text(self.separation)))
        return h

    def stage_headers(self):
        return ["Stage", "Layer Basis", "Params", "Fit", "Mean dE", "Colours", "Greys", "Max (patch)", "RMS density residual after node 2's clamp (D)", "RMS density residual before the clamp (D)",
                "Values outside [0, 1] before the clamp",
                "Mean " + cc.HELD_OUT, "Colours " + cc.HELD_OUT, "Greys " + cc.HELD_OUT]

    def stage_cells(self, s):
        a = s["in"]
        return [s["basis_label"], s["n_params"], s["text"],
                cc.f2(a["mean"]), cc.f2(a["colours"]), cc.f2(a["greys"]), "%s (%s)" % (cc.f2(a["max"]), a["max_patch"]), cc.f2(s["rms_density"], 3),
                cc.f2(s["rms_density_before"], 3), s["n_outside"],
                cc.f2(s["loo_mean"]), cc.f2(s["loo_colours"]), cc.f2(s["loo_greys"])]

    def stage_settings_rows(self, R):
        S = self
        return ([["Layer Basis"] + [s["basis_label"] for s in R["stages"]]]
                + [[cc.setup_label(S, n)] + [cc.fval(S, n, s["values"][n]) for s in R["stages"]] for n in PARAMS])

    def patch_table(self, R):
        rec = R["recommended"]
        pr = []
        f3 = lambda v: " ".join(cc.f2(x, 3) for x in v)
        for p in R["patches"]:
            pr.append([p["number"], p["name"], f3(p["measured_D"]), f3(p["target_D"]), f3(p["target_master_D"]), f3(p["corrected_D"]), f3(p["residual_D"]), f3(p["residual_before_D"]),
                       cc.f2(p["de_s0"]), cc.f2(p["de_rec"]), cc.f2(p["de_loo"]), " ".join(p["flags"])])
        return (["#", "Patch", "Measured Status M D (R G B)", "Target Status M D (R G B)",
                 "Target through master D (R G B)", "Corrected D (%s, R G B)" % rec["name"],
                 "Residual D after the clamp (corrected - target through master)", "Residual D before the clamp",
                 "dE before (S0)", "dE after (%s)" % rec["name"], "dE " + cc.HELD_OUT, "Flags"], pr)

    def print_settings(self, R):
        for f in R["flags"]:
            if f["flag"] == "SLOPE_LIMIT":
                print("WARNING: %s.\n" % f["detail"])
            if f["flag"] == "CONTRAST_IN_GAMMA":
                print("Gamma: %s.\n" % f["detail"])
        for title, d in (("Density Crosstalk.dctl (node 1)", R["settings"]["density_crosstalk"]), ("Print Adjustment.dctl (node 2)", R["settings"]["print_adjustment"])):
            print(title)
            for k_, v in d.items():
                print("  %-22s %s" % (k_, v))
        for m in R.get("matrices", []):
            M = m["result"]
            print("Density Crosstalk.dctl (node 3, optional)")
            print("  %-22s %s" % ("Print table", M["inputs"]["print_cube"]))
            for k_, v in M["settings"]["node_B_density_crosstalk"].items():
                print("  %-22s %s" % (k_, v))
            q = M["comparison"]["mean_dE2000"]
            print("  colour patches, mean dE2000: plain %.2f, matrix %.2f, matrix left-out %.2f"
                  % (q["plain"], q["matrix"], q["matrix_left_out"]))
            for w in M["warnings"]:
                print("  WARNING %s" % w)
            if not M["warnings"]:
                print("  Warnings: none")
            print("  Leave this node out to keep the greys correction alone.")
        print("%s." % SHADOWS_NOTE)
        print(separation_text(self.separation))

    def print_stages(self, stages_out, rec):
        print("\nstage  basis       params  mean  colours  greys  max (patch)  rms D(after clamp)  held-out mean (given N5 anchor and model)  at limit")
        for s in stages_out:
            a_ = s["in"]
            print("%-5s %-12s %4d  %5.2f  %6.2f  %5.2f  %5.2f (%s)  %5.3f  %9.2f  %-24s%s" % (s["name"], s["basis_label"], s["n_params"], a_["mean"],
                  a_["colours"], a_["greys"], a_["max"], a_["max_patch"], s["rms_density"], s["loo_mean"], cc.at_limit_text(self, s),
                  cc.stage_mark(s, rec)))


def node2a_k(setup, K, p, basis):
    """Status M k (n, 3) -> node 1 -> k (n, 3), the input of node 2."""
    C = np.array([[p["cRR"], p["cRG"], p["cRB"]], [p["cGR"], p["cGG"], p["cGB"]], [p["cBR"], p["cBG"], p["cBB"]]])
    Sn, N = setup.basis_for(basis)
    return PIVOT + (np.atleast_2d(K) - PIVOT) @ (Sn @ C @ N).T


def chain_k(setup, K, p, basis, master=None, clip=True):
    """Status M k (n, 3) -> node 1 -> node 2 -> k (n, 3). master = (curve, gamma, gain); default the setup's."""
    curve, gamma, gain = master if master is not None else (setup.curve, setup.gamma, setup.gain)
    k = node2a_k(setup, K, p, basis)
    return lf.transform(k, curve, gamma, gain, PIVOT, trims=(p["gainR"], p["gainG"], p["gainB"]), clip=clip)


def lab_of(setup, k):
    return lf.lab(setup.pcube, k)


def master_k(setup, T, clip=True):
    """Target k through the target's master (target Gamma, Gain, Locus Stock; no trims); NaN rows stay NaN."""
    T = np.atleast_2d(np.asarray(T, float))
    out = np.full(T.shape, np.nan)
    ok = np.isfinite(T).all(1)
    if ok.any():
        out[ok] = lf.transform(T[ok], setup.curve, setup.target_gamma, setup.gain, PIVOT, clip=clip)
    return out


def measured_k(setup, D):
    """(input k clipped (24, 3), Status M K (24, 3), clipped flag (24,)); NaN rows stay NaN."""
    kin = np.clip(D / cc.DMAX, 0.0, 1.0)
    ok = np.isfinite(kin).all(1)
    K = np.full((24, 3), np.nan)
    if ok.any():
        K[ok] = tetralerp_unit(setup.sm, kin[ok])
    raw = D / cc.DMAX
    clipped = ok & ((raw <= 0) | (raw >= 1)).any(1)
    return kin, K, clipped


def orientation_check(K):
    """Status M G of patches 19..24 must strictly decrease (white densest on the negative)."""
    g = np.asarray(K)[18:24, 1]
    if not np.isfinite(g).all() or not np.all(np.diff(g) < 0):
        cc.fail("corners in the wrong order: Status M G of patches 19..24 is %s, not strictly decreasing"
                % np.round(g * cc.DMAX, 3).tolist())


# ---------------- sensitivity bands outside the chart grid ----------------
def band_text(b):
    """One line on an untraced band: the prior and its shares; the alternatives table carries the effect of the others."""
    r = b["ratio_at_380"]
    t = ("380-%g nm untraced; filled with the median fall-off of %d C-41 stocks traced there (at 380 nm %.3f of the "
         "first traced value; references %.3f-%.3f); the band carries %.2f%% of the layer's exposure (flat hold %.2f%%)"
         % (b["first_traced_nm"], len(b["references"]), r["median"], r["min"], r["max"], 100 * b["prior_share"],
            100 * b["held_share"]))
    if "Fujicolor100" in b["references"]:
        t += "; Fujicolor 100 is traced from 381 nm (its 380 nm value is its 381 nm value held 1 nm)"
    return t + "; the alternatives table gives the effect of the other fills on the target and the fitted controls"


def sensitivity_bands(stem, light_name, spd_wl):
    """Traced-sensitivity exposure outside the cp.WL grid under the light, per layer (flat reflector).

    Returns dict(below={layer: share below cp.WL[0]}, above={layer: share above cp.WL[-1]}, unmeasured={layer: dict(
    first_traced_nm, held_share, prior_share, references, ratio_at_380)}). The shares are those of the layer's exposure
    over all wavelengths the traced sensitivity covers (in-grid plus below plus above), the light beyond the grid from
    cc.light_on normalised to the run's SPD at the grid edge (as route_ecn2.uv_weight does). For an untraced band
    (untraced_bands), held_share and prior_share are the shares the band carries under a flat hold and under the prior
    (same normalisation, band added to the total). A light name the tool cannot extend leaves below and above empty."""
    g_lo, g_hi = np.arange(300.0, cp.WL[0]), np.arange(cp.WL[-1] + 1.0, 831.0)
    e_lo, e_hi = cc.light_on(light_name, np.arange(300.0, cp.WL[0] + 1.0)), cc.light_on(light_name, np.arange(cp.WL[-1], 831.0))
    lo = hi = None
    if e_lo is not None:
        lo = e_lo[:-1] * (spd_wl[0] / e_lo[-1] if e_lo[-1] > 0 else 1.0)
        hi = e_hi[1:] * (spd_wl[-1] / e_hi[0] if e_hi[0] > 0 else 1.0)
    traced = cp.layer_sens(stem)
    filled = {m: extend_sens(traced, stem, m) for m in ("prior", "hold")}
    below, above, unmeasured = {}, {}, {}
    for layer in LAYERS:
        wm, vm = cp.traced_sensitivity(stem, layer)
        b = float((np.interp(cp.WL, wm, vm, left=0.0, right=0.0) * spd_wl).sum())
        a = c = 0.0
        if lo is not None:
            a = float((np.interp(g_lo, wm, vm, left=0.0, right=0.0) * lo).sum())
            c = float((np.interp(g_hi, wm, vm, left=0.0, right=0.0) * hi).sum())
        tot = a + b + c
        if lo is not None:
            below[layer] = a / tot if tot > 0 else 0.0
            above[layer] = c / tot if tot > 0 else 0.0
        if layer in filled["prior"][1]:
            i, first = LAYERS.index(layer), filled["prior"][1][layer]["first_traced_nm"]
            band = cp.WL < first
            sh = {}
            for m in ("hold", "prior"):
                h = float((filled[m][0][i, band] * spd_wl[band]).sum())
                sh[m] = h / (tot + h) if tot + h > 0 else 0.0
            unmeasured[layer] = dict(first_traced_nm=first, held_share=sh["hold"], prior_share=sh["prior"],
                                     references=filled["prior"][1][layer]["references"],
                                     ratio_at_380=filled["prior"][1][layer]["ratio_at_380"])
    return dict(below=below, above=above, unmeasured=unmeasured)


# ---------------- model target ----------------
class ChartModel:
    """The stock's sheet model with the given sensor: balanced Status M density of per-layer log exposure."""

    def __init__(self, stock, sensor, sm_path, band="prior"):
        self.sheet = sheet_model.Sheet(stock, sensor)
        self.sm_path = str(sm_path)
        self.sens_traced = cp.layer_sens(self.sheet.stem)
        self.band = band
        self.sens, self.band_info = extend_sens(self.sens_traced, self.sheet.stem, band)
        self.lo, self.hi = float(self.sheet.lh[0]), float(self.sheet.lh[-1])

    def M(self, logE3):
        return sheet_model.statusm(self.sheet.scan(np.atleast_2d(logE3)), self.sm_path)

    def inside(self, logE):
        return np.all((logE >= self.lo) & (logE <= self.hi), -1)

    def amounts(self, logE):
        """Per-layer dye amounts (n, 3) of the sheet at per-layer log exposure logE."""
        logE = np.atleast_2d(logE)
        return np.stack([np.interp(logE[:, c], self.sheet.lh, self.sheet.amounts[:, c]) for c in range(3)], 1)

    def masks(self, L):
        """(inside the sheet's support (n,), scan inside the Status M cube domain (n,), scan D (n, 3), non-negative amounts (n,)).

        The scan test runs on the scanner density before sheet_model.statusm clips it to the cube domain [0, DMAX]."""
        L = np.atleast_2d(L)
        sc = self.sheet.scan(L)
        return self.inside(L), np.all((sc >= 0.0) & (sc <= cc.DMAX), -1), sc, np.all(self.amounts(L) >= 0.0, -1)

    def target(self, R, S, cut, n5_g_density, extra=None):
        """(target k (24, 3) with NaN outside support, cube domain or non-negative amounts, exposure s) for one case, or raise ValueError.

        extra (24, 3), optional: exposure added before the logarithm (light below the grid), see cp.deltas."""
        D = cp.deltas(R, self.sens, S, cut, extra=extra)
        f = lambda s: self.M(np.full(3, s) + D[N5])[0, 1] - n5_g_density
        a, b = self.lo + 0.01, self.hi - 0.01
        if f(a) * f(b) > 0:
            raise ValueError("measured Neutral 5 green Status M D %.3f lies outside the model's range %.3f..%.3f"
                             % (n5_g_density, f(a) + n5_g_density, f(b) + n5_g_density))
        s = brentq(f, a, b)
        L = s + D
        sup, cub, sc, pos = self.masks(L)
        if not (sup[N5] and cub[N5] and pos[N5]):
            raise ValueError("the model's Neutral 5 at the solved exposure %.3f log10 is not admissible "
                             "(support %s, cube domain %s, non-negative amounts %s)" % (s, sup[N5], cub[N5], pos[N5]))
        T = sheet_model.statusm(sc, self.sm_path) / cc.DMAX
        T[~(sup & cub & pos)] = np.nan
        return T, float(s)

    def reasons(self, R, S, cut, s, extra=None):
        """Per patch: '' (target exists), 'OUTSIDE_SUPPORT', 'OUTSIDE_CUBE' or 'NEGATIVE_AMOUNT' at exposure s."""
        L = s + cp.deltas(R, self.sens, S, cut, extra=extra)
        sup, cub, _, pos = self.masks(L)
        return ["" if sup[p] and cub[p] and pos[p] else
                ("OUTSIDE_SUPPORT" if not sup[p] else "OUTSIDE_CUBE" if not cub[p] else "NEGATIVE_AMOUNT") for p in range(24)]


# ---------------- colour separation (report only) ----------------
SEP_MIN_SPREAD = 0.1        # log10 exposure: a patch whose layers the model spreads less says nothing about separation
SEP_MIN_PATCHES = 8


def neutral_exposure(D, x):
    """(18, 3) equivalent-neutral log exposure of the colour patches: each channel's density read through that frame's own greys.

    D (24, 3) densities, x (n,) log exposure of greys 19 to 18 + n, white first. NaN outside the greys' density range."""
    n = len(x)
    E = np.full((18, 3), np.nan)
    for c in range(3):
        y = D[18:18 + n, c][::-1]
        ok = (D[:18, c] >= y[0]) & (D[:18, c] <= y[-1])
        E[ok, c] = np.interp(D[:18, c][ok], y, x[::-1])
    return E


def colour_separation(model, case, spds, s0, D, usable):
    """How far the film spreads its three channels on the colour patches, against the model; or dict(error=...).

    Measurement and model are both read in scanner density, each through its own grey scale, which removes cast and contrast.
    spread(patch) = largest minus smallest equivalent-neutral log exposure. Two references: the model, and the layer
    exposures themselves (a film whose dyes do not overlap). Nothing in the fit reads the result."""
    r, light, cut = case
    d = cp.deltas(cc.ref_spectra(r), model.sens, spds[light], cut)
    M = model.sheet.scan(s0 + d)
    n = 0
    while n < 6 and usable[18 + n]:
        n += 1
    if n < 5:
        return dict(error="greys 19 to 23 are not all usable")
    if not (np.all(np.diff(D[18:18 + n], axis=0) < 0) and np.all(np.diff(M[18:18 + n], axis=0) < 0)):
        return dict(error="a channel of the grey scale does not fall from white to black")
    x = d[18:18 + n].mean(1)
    spread = lambda E: E.max(1) - E.min(1)
    film, mod, clean = spread(neutral_exposure(D, x)), spread(neutral_exposure(M, x)), spread(d[:18])
    ok = np.isfinite(film) & np.isfinite(mod) & np.asarray(usable)[:18] & (np.nan_to_num(mod) > SEP_MIN_SPREAD)
    if ok.sum() < SEP_MIN_PATCHES:
        return dict(error="%d colour patches inside the grey scale's density range, %d needed" % (ok.sum(), SEP_MIN_PATCHES))
    a, b = film[ok] / mod[ok], film[ok] / clean[ok]
    return dict(film_over_model=float(np.median(a)), film_over_no_overlap=float(np.median(b)), n_patches=int(ok.sum()),
                n_above_no_overlap=int((b > 1).sum()), greys=n,
                patches=[dict(number=int(p) + 1, film_over_model=float(u), film_over_no_overlap=float(v))
                         for p, u, v in zip(np.flatnonzero(ok), a, b)])


def separation_text(q):
    if "error" in q:
        return "Colour separation: not available, %s." % q["error"]
    return ("Colour separation (information only): the film separates colours %.2f times as much as the model, and %.2f times as much "
            "as a film whose dyes do not overlap (medians of %d colour patches, %d of them above 1 on the second figure). "
            "Causes stay open: interimage, the orange mask, the process, the light, the input data. No setting depends on it."
            % (q["film_over_model"], q["film_over_no_overlap"], q["n_patches"], q["n_above_no_overlap"]))


def target_lab(setup, T):
    lab = np.full((24, 3), np.nan)
    ok = np.isfinite(T).all(1)
    if ok.any():
        lab[ok] = lab_of(setup, master_k(setup, T[ok]))
    return lab


# ---------------- compiled check ----------------
def compiled_pair(tmp):
    return cc.CompiledDctl(XT_DCTL, cc.parse_controls(XT_DCTL), tmp), cc.CompiledDctl(PA_DCTL, cc.parse_controls(PA_DCTL), tmp)


def control_values(setup, vals, basis, locus, gamma, gain):
    """Control name -> value of both DCTLs for the compiled harnesses."""
    xt = {n: vals[n] for n in DIAG + OFFD}
    xt["hold"] = 0
    xt["basis"] = setup.menu_index("basis", setup.basis_id) if basis == "stock" else 0
    pa = dict(gamma=gamma, gain=gain, pivot=PIVOT, gainR=vals["gainR"], gainG=vals["gainG"], gainB=vals["gainB"],
              literal=0, stock=setup.menu_index("stock", setup.stock_id) if locus else 0)
    return xt, pa


def compiled_check(setup, K, vals, basis):
    """Max |dk| between the compiled chain and the Python emulation on K; None when cc is missing."""
    if shutil.which("cc") is None:
        return None
    with tempfile.TemporaryDirectory() as tmp:
        xt, pa = compiled_pair(tmp)
        xv, pv = control_values(setup, vals, basis, setup.locus, setup.gamma, setup.gain)
        k2 = pa.run(pv, xt.run(xv, K))
    return float(np.abs(k2 - chain_k(setup, K, vals, basis)).max())


# ---------------- images ----------------
def render_rgb8(setup, px, vals, basis, master):
    """Linear EXR pixels (h, w, 3) -> 8-bit sRGB-encoded Display P3 through the chain."""
    h, w = px.shape[:2]
    flat = np.asarray(px, np.float64).reshape(-1, 3)
    out = np.empty_like(flat)
    for a in range(0, len(flat), 200000):
        v = np.maximum(flat[a:a + 200000], 1e-6)
        k = np.clip(-np.log10(v) / cc.DMAX, 0.0, 1.0)
        k = chain_k(setup, tetralerp_unit(setup.sm, k), vals, basis, master)
        out[a:a + 200000] = np.clip(tetralerp_unit(setup.pcube, np.clip(k, 0.0, 1.0)), 0.0, 1.0)
    return np.round(out * 255).astype(np.uint8).reshape(h, w, 3)


def settings_tables(setup, rec_stage, rec_vals, locus):
    xt_vals = dict(rec_vals); xt_vals["hold"] = 0
    xt_vals["basis"] = setup.menu_index("basis", setup.basis_id) if rec_stage["basis"] == "stock" else 0
    pa_vals = dict(gamma=setup.gamma, gain=setup.gain, pivot=PIVOT, gainR=rec_vals["gainR"], gainG=rec_vals["gainG"],
                   gainB=rec_vals["gainB"], literal=0, stock=setup.menu_index("stock", setup.stock_id) if locus else 0)
    return ({setup.xt[n]["label"]: cc.fval(setup, n, xt_vals[n]) for n in setup.xt},
            {setup.pa[n]["label"]: cc.fval(setup, n, pa_vals[n]) for n in setup.pa})
