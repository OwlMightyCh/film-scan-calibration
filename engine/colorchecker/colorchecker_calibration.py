#!/usr/bin/env python3
"""ColorChecker calibration: fit the controls of a Resolve DCTL chain to one ColorChecker frame of a scanned roll.

Reads a ColorChecker Classic (24 patch) frame from a scanned roll and fits the controls of the DCTLs of one of two routes.
On the C-41 print route the greys fit matches the chart's neutral patches to the engine's model prediction, and an optional
colour matrix (colour_matrix.py) is fitted to the chart's published colours; on the ECN-2 ADX16 route the stages match the
chart to the engine's model prediction. It writes an HTML and a JSON report of the values to enter. The route follows from
the stock key: keys of portra_stocks.STOCKS select the C-41 print route (route_c41.py), keys of v3_scene_engine.STOCKS
("50D", "250D", "200T", "500T") select the ECN-2 ADX16 route (route_ecn2.py). This module is the route-neutral core:
command line, homography and patch extraction, flags, light sets, the fitting machinery (stage fits, leave-one-out, light
scenarios, process pool), the recommendation rule, the compiled-DCTL harness and the report builder.

ROUTE INTERFACE (one object per run, rebuilt in every pool worker by make_route(spec)):
  C-41  route_c41.Setup(stock, sensor, paper, locus, gamma, gain) ECN-2  route_ecn2.Ecn2Route(stock, sensor, exposure, locus, crosstalk, grey_lift)
  attributes: route, stages, params, defaults, ctl, has_basis, extra_keys, CAVEATS, FOOTNOTE, SAME_MASTER, SCOPE,
              ROLL_TEXT, chart_note; bound / round_value / basis_label / bracket_limit (largest light-scenario spread of a
              control in slider units).
  fit:        stage_de, batch_residuals (the vectorised render of the fit), stage_desc, uncorrected() (the route S0 is scored through).
  measure:    measure(D) -> (kin, X, clipped), orientation_check(X), n5_anchor(X), preview_header / preview_row.
  target:     make_model().target(R, S, cut, anchor) -> (T, s), target_flags, target_lab, target_ref, stage_extras,
              target_outside, recommended_flags, compiled_check, cc_fail_text / cc_pass_text.
  alternatives (optional): alternatives(model, case, spds, T0) -> [dict(group, name, tlab) or dict(group, name, error)],
              the central target under each alternative treatment of sensitivity outside the traced span; the core
              refits the recommended stage on each (alternatives_pass).
  render:     render_before(px), render_after(px, vals, basis) -> 8-bit RGB.
  report:     settings, patch_columns, inputs_record, files, extra_json, title_stock, inputs_rows, rec_line,
              settings_html, stage_headers / stage_cells, stage_settings_rows, patch_table, print_settings, print_stages.

C-41 CHAIN (per pixel, all in normalised density k = OD / 3.30):
  scanner density D = -log10(EXR value)         (the EXRs carry the roll anchor, film base = 1.0)
  k = clip(D / 3.30, 0, 1) -> <Prefix>_StatusM.cube of the camera (tetrahedral)
  -> node 1  Density Crosstalk.dctl:   k = P + M (k - P),  P = 0.22,  M = Sn C Sn^-1  (Layer Basis Off: M = C)
  -> node 2  Print Adjustment.dctl     (Darkroom mode, Pivot 0.22, Gamma and Gain as given, Gain R/G/B fitted,
                                         optional Locus Stock curve of the roll's stock)
  -> optional node 3  Density Crosstalk.dctl (Hold Neutral On, Layer Basis Off, the colour matrix of colour_matrix.py)
  -> print cube (Display P3, sRGB encoded) -> CIELAB with the Display P3 white point.
Every control, range, step, label and layer basis is parsed from the two DCTL files.

ECN-2 CHAIN (per pixel): kin = clip(D / 3.30, 0, 1) -> builds/<sensor>/ecn2/Vision3 to ADX16.cube -> ADX16 code value
  -> [EXPERIMENTAL, --crosstalk: Density Crosstalk ADX16.dctl, a 3x3 matrix in APD about the stock's mid-grey pivot]
  -> Printer Lights ADX16.dctl (Trim R/G/B fitted, Exposure, Grey Lift and Locus Stock held) -> Academy ADX16 decode -> CIELAB (D65).
  No clamp stands in this chain; the density residual is in Academy Printing Density (D).

TARGET (the engine's model; nothing measured). For each light case a model of the stock renders the 24 patches from the
reference spectra, the light and the film's layer sensitivities. ONE scalar exposure s is solved so that the model's
green density of Neutral 5 (patch 22; Status M for C-41, APD for ECN-2) equals the measured one; the target is the model at
s + delta(patch). The target is the chart as the stock's model renders it under that light, greys neutral. One common
exposure means that the trims absorb the frame's light colour and any constant offset. A patch outside the model's
support has no target and leaves every fit. Neutral 5 anchors every target: the run aborts when patch 22 is excluded,
CLIPPED, NO_DATA, NONPOSITIVE or WINDOW_OUTSIDE. The target passes through the same master as the measurement before the
decode, so the fit holds only for that master.

STAGES: bounded least-squares fits on the per-patch dE2000 vector; every reported number is evaluated after rounding to the
slider step. S0 is no correction; the other stages are listed by each route (C-41: the single stage G1, always taken; ECN-2:
the recommendation rule below). A leave-one-out refit gives every stage a held-out dE per patch (Neutral 5 is never held
out; patches a stage does not fit count as out-of-fit). The light scenario sensitivity refits every stage for every case of
the light set.

RECOMMENDATION RULE (fixed, ECN-2 route): among the stages take the one with the lowest held-out mean dE (S0 has no
parameters and its held-out dE is its own dE); when a stage with fewer parameters has a held-out mean within 0.25 dE of it,
take the stage with the fewest parameters (ties on parameter count go to the lower held-out mean). A stage is eligible only
when every fold it is refitted in leaves more residuals (one dE2000 per patch) than parameters; the others are shown,
flagged UNDERDETERMINED and never recommended. When S0 wins, the report states that the chart shows no supported
improvement over the defaults.

C-41 METHOD: the run fits one stage, G1, and always gives its values. G1 matches the density of greys 19-23 to the model
after node 2 with the slopes and Gain R/G/B; the off-diagonal sliders stay at 0 and no colour patch enters the fit. Without
--gamma the paper sets the Gamma (route_c41.PAPER_GAMMA: 1.00 on every shipped paper). Where a film with more contrast than
the model takes a slope to its lower limit, Gamma falls below that value and carries the contrast the three layers share
(Setup.shared_contrast; flag CONTRAST_IN_GAMMA); the target keeps the first Gamma. A slope at its upper limit is reported as
unreliable (SLOPE_LIMIT). After the compiled check the
optional colour matrix (colour_matrix.py, node 3: leave it out to keep the greys correction alone) is fitted at strength 1
to the chart's published colours for every print table of route_c41's paper whose cube exists, and written as
matrix.json, matrix_sp3000.json or matrix_premier.json beside report.json; a chart that cannot give one adds a MATRIX_UNAVAILABLE flag and the
run continues.

CHECKS: the route's DCTLs are compiled with cc and the usable measured patches run through them with the recommended
values; the maximum difference to the Python emulation must stay at or below 1e-5 (k for C-41, D for ECN-2; exit code 3
otherwise). A failed compiled check of a colour matrix gives exit code 3 too.

Usage:
  python3 engine/colorchecker/colorchecker_calibration.py --roll-dir DIR --chart 0015 --stock gold200 --sensor Sony_ILCE-7RM3 \\
      --paper PortraEndura --corners X,Y X,Y X,Y X,Y [--light daylight|D:5500|A|P:3200] [--gamma 1] [--gain 0] [--no-locus]
  python3 engine/colorchecker/colorchecker_calibration.py --roll-dir DIR --chart 0007 --stock 250D --sensor Sony_ILCE-7RM3 \\
      --corners X,Y X,Y X,Y X,Y [--light daylight|D:5500|A|P:3200] [--exposure 0] [--grey-lift aces2|aces1|off] [--no-locus] [--crosstalk]
  corners: full-resolution EXR pixel coordinates of the centres of patch 1, 6, 19 and 24, in that order.
"""
import argparse, base64, concurrent.futures, datetime, time, hashlib, html, io, json, math, multiprocessing, os, re, shutil, subprocess, sys, tempfile, warnings
from pathlib import Path
import numpy as np
import colour
from scipy.optimize import least_squares

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT)); sys.path.insert(0, str(ROOT / "engine" / "c41")); sys.path.insert(0, str(Path(__file__).resolve().parent))
if __name__ in ("__main__", "__mp_main__"):
    sys.modules.setdefault("colorchecker_calibration", sys.modules[__name__])      # route modules import this module by name
import chart_model as cp                                                # noqa: E402
import chart_model as cx                                               # noqa: E402
from engine.common.spectral import resample                            # noqa: E402

DMAX = 3.30
N5 = cp.N5
GREYS = list(range(18, 24))
QUADRANT_SPREAD_D = 0.02
LOO_MARGIN = 0.25
LOO_GAP_RATIO = 1.5
BRACKET_SPREAD_MAX = 0.02
COMPILED_TOL = 1e-5
DECIMATE = 10
CHECK_WIDTH = 1400
EMBED_WIDTH = 480
MIN_USABLE = 6
NAMES = ["dark skin", "light skin", "blue sky", "foliage", "blue flower", "bluish green", "orange",
         "purplish blue", "moderate red", "purple", "yellow green", "orange yellow", "blue", "green", "red",
         "yellow", "magenta", "cyan", "white", "neutral 8", "neutral 6.5", "neutral 5", "neutral 3.5", "black"]
WINDOW_HALF_MAX = 0.40
BATCH_JAC = True                         # batched finite-difference Jacobian in fit_one (--no-batch-jac: scipy 2-point)
WORKER_MB = 400
RESERVED_CORES = 2
HELD_OUT = "held-out (conditional on the N5 anchor and the model)"
NO_GAIN = "no supported improvement over the defaults on this chart"
LIGHT_NOTE = ("The range is the spread over these declared scenarios. It does not bound the spectra of the chart on the roll, flare, "
              "scanner error, dye-basis uncertainty or an untested light.")
N5_BLOCKERS = ("EXCLUDED", "CLIPPED", "NO_DATA", "NONPOSITIVE", "WINDOW_OUTSIDE")


def rule_text(stages):
    """The recommendation rule, named by the route's first and last stage."""
    return ("lowest held-out mean dE among %s..%s (S0: its own dE); a stage with fewer parameters within %.2f dE of it "
            "wins, fewest parameters first, ties to the lower held-out mean; a stage needs more residuals per fold than "
            "parameters to qualify" % (stages[0]["name"], stages[-1]["name"], LOO_MARGIN))


def progress(k, n, text, step=True):
    """Progress line in the style of the EXR converter: '[k/n] text' for a step, '  (k/n) text' for a counter."""
    return ("[%d/%d] %s" if step else "  (%d/%d) %s") % (k, n, text)


def say(line):
    print(line, flush=True)


def fail(msg):
    raise SystemExit("ABORT: %s" % msg)

# ---------------- DCTL parsing ----------------
_UI = re.compile(r"^DEFINE_UI_PARAMS\(\s*(\w+)\s*,\s*([^,]+?)\s*,\s*(DCTLUI_\w+)\s*,\s*(.*)\)\s*$", re.M)


def parse_controls(path):
    """{name: dict(label, type, default, min, max, step | ids, labels)} in file order, from DEFINE_UI_PARAMS lines."""
    out = {}
    for name, label, typ, rest in _UI.findall(Path(path).read_text()):
        rec = dict(label=label.strip(), type=typ)
        if typ == "DCTLUI_SLIDER_FLOAT":
            v = [float(x) for x in rest.split(",")]
            if len(v) != 4:
                fail("%s: slider %s has %d numbers" % (Path(path).name, name, len(v)))
            rec.update(default=v[0], min=v[1], max=v[2], step=v[3])
        elif typ == "DCTLUI_CHECK_BOX":
            rec.update(default=float(rest.strip()))
        elif typ == "DCTLUI_COMBO_BOX":
            lists = re.findall(r"\{([^}]*)\}", rest)
            if len(lists) != 2:
                fail("%s: combo %s has %d lists" % (Path(path).name, name, len(lists)))
            ids = [s.strip() for s in lists[0].split(",")]
            labels = [s.strip() for s in lists[1].split(",")]
            if len(ids) != len(labels):
                fail("%s: combo %s has %d identifiers and %d labels" % (Path(path).name, name, len(ids), len(labels)))
            rec.update(default=float(rest.split(",")[0]), ids=ids, labels=labels)
        else:
            fail("%s: control %s has unknown type %s" % (Path(path).name, name, typ))
        out[name] = rec
    if not out:
        fail("%s: no DEFINE_UI_PARAMS found" % Path(path).name)
    return out


# ---------------- files ----------------
def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def git_revision():
    try:
        r = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--short", "HEAD"], capture_output=True, text=True)
        return r.stdout.strip() or None
    except OSError:
        return None


# ---------------- routes ----------------
def route_of(stock):
    """'c41' or 'ecn2' from the stock key; any other key fails with both key lists."""
    import route_c41
    if stock in route_c41.KEYS:
        return "c41"
    import route_ecn2
    if stock in route_ecn2.KEYS:
        return "ecn2"
    fail("unknown stock %r. C-41 stocks (portra_stocks.STOCKS): %s. ECN-2 stocks (v3_scene_engine.STOCKS): %s"
         % (stock, ", ".join(route_c41.KEYS), ", ".join(route_ecn2.KEYS)))


def make_route(spec):
    """Route object from a picklable spec tuple whose first item is the stock key.

    C-41 spec: (stock, sensor, paper, locus, gamma, gain[, target gamma]). ECN-2 spec: (stock, sensor, exposure, locus, crosstalk, grey_lift)."""
    if route_of(spec[0]) == "c41":
        import route_c41
        return route_c41.Setup(*spec)
    import route_ecn2
    return route_ecn2.Ecn2Route(*spec)


def de2000(a, b):
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        return colour.delta_E(a, b, method="CIE 2000")


def stage_de(setup, K, tlab, vals, basis, idx=None):
    """Per-patch dE2000 of the rendered chart against the target Lab (rows idx; default all)."""
    return setup.stage_de(K, tlab, vals, basis, idx)


# ---------------- fitting ----------------
def batch_residuals(setup, K, tlab_rows, P, names, basis):
    """dE2000 of m parameter sets in one vectorised render: P (m, len(names)) -> (m, rows)."""
    return setup.batch_residuals(K, tlab_rows, P, names, basis)


def batch_jac(setup, K, tlab_rows, x, names, basis, lo, hi):
    """(J (rows, n), r0 (rows,)): forward differences with scipy's 2-point step, backward step at a bound, one render."""
    x = np.asarray(x, float)
    n = len(x)
    h = np.sqrt(np.finfo(float).eps) * np.where(x >= 0, 1.0, -1.0) * np.maximum(1.0, np.abs(x))
    h = np.where((x + h > hi) | (x + h < lo), -h, h)
    xs = x + h
    P = np.tile(x, (n + 1, 1))
    P[1 + np.arange(n), np.arange(n)] = xs
    R = batch_residuals(setup, K, tlab_rows, P, names, basis)
    return (R[1:] - R[0]).T / (xs - x), R[0]


def fit_one(setup, K, tlab, idx, stage, starts=()):
    """Bounded least squares of one stage on patches idx; values rounded to the slider steps (dict over PARAMS)."""
    vals0 = dict(setup.defaults)
    names = list(stage["params"])
    if not names:
        return vals0
    if stage.get("objective") == "density":
        return setup.density_fit(K, tlab, idx, stage)
    idx = np.asarray(idx)
    lo = np.array([setup.bound(n)[0] for n in names]); hi = np.array([setup.bound(n)[1] for n in names])
    Kf, tf = K[idx], tlab[idx]

    def fun(x):
        return batch_residuals(setup, Kf, tf, x, names, stage["basis"])[0]

    jac = (lambda x: batch_jac(setup, Kf, tf, x, names, stage["basis"], lo, hi)[0]) if BATCH_JAC else "2-point"

    cands = [np.array([vals0[n] for n in names])]
    for s in starts:
        if s is not None:
            cands.append(np.array([s[n] for n in names]))
    best, seen = None, []
    for x0 in cands:
        x0 = np.clip(x0, lo, hi)
        if any(np.array_equal(x0, s) for s in seen):
            continue
        seen.append(x0)
        r = least_squares(fun, x0, jac=jac, bounds=(lo, hi))
        if best is None or r.cost < best.cost:
            best = r
    out = dict(vals0)
    for n, x in zip(names, best.x):
        out[n] = setup.round_value(n, x)
    return out


def fit_set(stage, usable):
    idx = np.flatnonzero(usable)
    if stage["fit"] == "greys":
        idx = np.array([i for i in idx if i in stage.get("patches", GREYS)], int)
    return idx


def fit_stages(setup, K, tlab, usable, warm=None, stages=None, on_stage=None):
    """{stage name: values} for the route's stages on one target; later stages start also from the earlier solutions."""
    out = {"S0": dict(setup.defaults)}
    done = []
    if on_stage:
        on_stage(setup.stages[0], out["S0"])
    for st in [x for x in (setup.stages if stages is None else stages) if x["name"] != "S0"]:
        idx = fit_set(st, usable)
        if len(idx) == 0:
            out[st["name"]] = dict(setup.defaults)
        else:
            starts = list(done) + ([warm[st["name"]]] if warm else [])
            out[st["name"]] = fit_one(setup, K, tlab, idx, st, starts)
        done.append(out[st["name"]])
        if on_stage:
            on_stage(st, out[st["name"]])
    return out


def fold_fit(setup, K, tlab, usable, p, stages=None):
    """Stage values fitted with patch p withheld. Starts are the defaults and the fold's own earlier stages only."""
    us = np.array(usable, bool)
    us[p] = False
    return fit_stages(setup, K, tlab, us, stages=stages)


def stage_route(setup, st):
    """The route a stage is scored through: S0 shows the chart before any correction, so before shared_contrast too."""
    return setup.uncorrected() if st["fit"] == "none" else setup


def needs_fold(st, p):
    return not (st["name"] == "S0" or st["fit"] == "none" or (st["fit"] == "greys" and p not in GREYS))


def loo_all(setup, K, tlab, usable, full, stages=None, patches=None, runner=None, on_fold=None):
    """{stage name: (24,) held-out dE, NaN for N5 and unusable patches}. full = fit_stages result on all usable patches.

    One fold per usable patch except N5 (patches restricts the set). A stage that does not fit patch p (S0, or a
    greys-only stage and a colour patch) scores its full-fit dE there: the value does not depend on p. The folds run
    through runner (default: in-process)."""
    stages = setup.stages if stages is None else stages
    tl = np.nan_to_num(tlab)
    de_full = {st["name"]: stage_de(stage_route(setup, st), K, tl, full[st["name"]], st["basis"]) for st in stages}
    out = {st["name"]: np.full(len(K), np.nan) for st in stages}
    ps = [int(p) for p in np.flatnonzero(usable) if p != N5 and (patches is None or p in patches)]   # N5 anchors the target
    todo = [p for p in ps if any(needs_fold(st, p) for st in stages)]
    runner = runner or Runner(setup, None, 1)
    folds = dict(zip(todo, runner.map(_t_fold, [(K, tlab, usable, p, stages) for p in todo],
                                      (lambda i, k: on_fold(todo[i], k, len(todo))) if on_fold else None)))
    for p in ps:
        for st in stages:
            if needs_fold(st, p):
                out[st["name"]][p] = stage_de(setup, K, tl, folds[p][st["name"]], st["basis"], [p])[0]
            else:
                out[st["name"]][p] = de_full[st["name"]][p]
    return out

def run_folds(spec, K, tlab, usable, full, patches, jobs, stages=None):
    """loo_all over the given patches with jobs workers; spec = route arguments (see make_route)."""
    setup = make_route(spec)
    with Runner(setup, spec, jobs) as runner:
        return loo_all(setup, K, tlab, usable, full, stages, patches, runner)


# ---------------- process pool ----------------
_W = None


def _sysctl(name):
    try:
        r = subprocess.run(["sysctl", "-n", name], capture_output=True, text=True)
        return int(r.stdout.strip()) if r.returncode == 0 else None
    except (OSError, ValueError):
        return None


def default_jobs():
    """(jobs, performance cores or None): performance cores minus RESERVED_CORES, capped by 40% of RAM at WORKER_MB each."""
    perf = _sysctl("hw.perflevel0.physicalcpu")
    jobs = perf - RESERVED_CORES if perf else (os.cpu_count() or 2) // 2 - 1
    mem = _sysctl("hw.memsize")
    if mem:
        jobs = min(jobs, int(0.4 * mem / (WORKER_MB * 2 ** 20)))
    return max(1, jobs), perf


def _worker_init(spec, batch):
    global _W, BATCH_JAC
    # nice 10 lowers priority only: measured on an M4 Pro (macOS 15.8), 8 niced CPU-bound workers ran at
    # performance-core speed. Never use background QoS (taskpolicy -b, PRIO_DARWIN_BG): it confines the
    # process to the efficiency cores (measured 13x slower).
    try:
        os.nice(10)
    except OSError:
        pass
    BATCH_JAC = batch
    _W = make_route(spec)


def _run_task(fn, a):
    return fn(_W, a)


def _t_fold(setup, a):
    K, tlab, usable, p, stages = a
    return fold_fit(setup, K, tlab, usable, p, stages)


def _t_case(setup, a):
    K, tl, us, warm = a
    return fit_stages(setup, K, tl, us, warm=warm)


class Runner:
    """Maps a module-level task function over tasks: in-process for jobs == 1, else a spawn process pool."""

    def __init__(self, setup, spec, jobs):
        self.setup, self.spec, self.jobs, self.pool = setup, spec, max(1, int(jobs)), None

    def __enter__(self):
        if self.jobs > 1:
            for v in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "VECLIB_MAXIMUM_THREADS", "NUMEXPR_NUM_THREADS"):
                os.environ[v] = "1"
            self.pool = concurrent.futures.ProcessPoolExecutor(
                max_workers=self.jobs, mp_context=multiprocessing.get_context("spawn"),
                initializer=_worker_init, initargs=(self.spec, BATCH_JAC))
        return self

    def __exit__(self, *exc):
        if self.pool is not None:
            self.pool.shutdown()
        return False

    def map(self, fn, tasks, on_done=None):
        """Results by task index. on_done(index, completed count) is called as each task finishes."""
        tasks = list(tasks)
        out = [None] * len(tasks)
        if self.pool is None or not tasks:
            for i, a in enumerate(tasks):
                out[i] = fn(self.setup, a)
                if on_done:
                    on_done(i, i + 1)
            return out
        futs = {self.pool.submit(_run_task, fn, a): i for i, a in enumerate(tasks)}
        for k, f in enumerate(concurrent.futures.as_completed(futs), 1):
            out[futs[f]] = f.result()
            if on_done:
                on_done(futs[f], k)
        return out


def common_eval_set(usable, targets):
    """Usable patches with a finite target in every solved case (targets: list of (24, 3) arrays or None)."""
    c = np.array(usable, bool)
    for T in targets:
        if T is not None:
            c &= np.isfinite(T).all(1)
    return c


def block(de, usable):
    u = usable & np.isfinite(de)
    col = u & (np.arange(len(de)) < 18)
    gry = u & (np.arange(len(de)) >= 18)
    if not u.any():
        return dict(mean=math.nan, colours=math.nan, greys=math.nan, max=math.nan, max_patch=None)
    j = int(np.argmax(np.where(u, de, -1)))
    return dict(mean=float(de[u].mean()), colours=float(de[col].mean()) if col.any() else math.nan,
                greys=float(de[gry].mean()) if gry.any() else math.nan, max=float(de[j]), max_patch=j + 1)


def stage_dof(st, usable):
    """(residuals per fold, parameters) of a stage: one dE2000 residual (a density stage: three)
    per usable patch of its fit set, less the patch a fold withholds.

    N5 is never withheld, so a fit set holding only N5 loses nothing."""
    fs = fit_set(st, usable)
    per_patch = 3 if st.get("objective") == "density" else 1
    return per_patch * (len(fs) - (1 if any(p != N5 for p in fs) else 0)), len(st["params"])


def stage_eligible(st, usable):
    """True when every fold of the stage leaves strictly more residuals than parameters (S0 always)."""
    n_res, n_par = stage_dof(st, usable)
    return n_par == 0 or n_res > n_par


def at_limit_ids(setup, st, v):
    """Fitted controls of stage st whose value v[n] lies within one step of a bound."""
    out = []
    for n in st["params"]:
        lo, hi, step = setup.bound(n)
        if min(v[n] - lo, hi - v[n]) <= step * 1.001:
            out.append(n)
    return out


def at_limit_text(setup, s):
    """Slider labels of a stage row's at_limit controls, comma separated (empty when none)."""
    return ", ".join(setup.ctl[n]["label"] for n in s["at_limit"])


def stage_mark(s, rec):
    """Trailing marker of a stage in the Terminal table."""
    return ("   <- recommended" if s["name"] == rec["name"] else "") + ("" if s.get("eligible", True) else "   not eligible (underdetermined)")


def recommend(rows):
    """rows: dicts of the stages S0.. with n_params, loo_mean and eligible (default True). The fixed rule of the module docstring;
    only eligible rows compete."""
    rows = [r for r in rows if r.get("eligible", True)]
    best = min(r["loo_mean"] for r in rows)
    ok = [r for r in rows if r["loo_mean"] <= best + LOO_MARGIN]
    return min(ok, key=lambda r: (r["n_params"], r["loo_mean"]))


# ---------------- homography and patch extraction ----------------
GRID_PTS = [(0, 0), (5, 0), (0, 3), (5, 3)]          # patches 1, 6, 19, 24 as (column, row)


def grid_homography(corners):
    """Homography grid (column, row) -> EXR pixel (x, y) from the corners of patches 1, 6, 19 and 24."""
    c = np.asarray(corners, float)
    if c.shape != (4, 2):
        fail("--corners needs four X,Y pairs")
    return cx.dlt_homography(GRID_PTS, c)


def patch_centres(H):
    pts = [((p - 1) % 6, (p - 1) // 6) for p in range(1, 25)]
    return cx.apply_h(H, pts)


def patch_pitch(H, c, r):
    ctr = cx.apply_h(H, [(c, r)])[0]
    nb = [(c + dc, r + dr) for dc, dr in ((1, 0), (-1, 0), (0, 1), (0, -1)) if 0 <= c + dc < 6 and 0 <= r + dr < 4]
    return float(np.linalg.norm(cx.apply_h(H, nb) - ctr, axis=1).mean())


def window_rect(H, c, r, window):
    """Pixel window (x0, y0, x1, y1) of patch (column c, row r): a square of side window x local pitch."""
    ctr = cx.apply_h(H, [(c, r)])[0]
    half = 0.5 * window * patch_pitch(H, c, r)
    return (int(round(ctr[0] - half)), int(round(ctr[1] - half)), int(round(ctr[0] + half)), int(round(ctr[1] + half)))


def window_inside(H, c, r, rect):
    """True when all four corners of the pixel window map back within WINDOW_HALF_MAX grid units of the patch centre."""
    x0, y0, x1, y1 = rect
    g = cx.apply_h(np.linalg.inv(np.asarray(H, float)), [(x0, y0), (x1, y0), (x0, y1), (x1, y1)])
    return bool(np.all(np.abs(g[:, 0] - c) <= WINDOW_HALF_MAX) and np.all(np.abs(g[:, 1] - r) <= WINDOW_HALF_MAX))


def n5_admissible(flags):
    """(ok, reason): Neutral 5 anchors every target, so it must carry none of N5_BLOCKERS."""
    bad = [f for f in flags if f in N5_BLOCKERS]
    if bad:
        return False, ("Neutral 5 (patch 22) is the required anchor of every target and is flagged %s; "
                       "re-mark the corners or re-shoot the chart" % ", ".join(bad))
    return True, ""


def _med_density(w):
    """Per-channel median of -log10 over the samples > 0; (median (3,), count of samples <= 0)."""
    med, bad = np.full(3, np.nan), 0
    for ch in range(3):
        v = w[..., ch].ravel()
        pos = v > 0
        bad += int((~pos).sum())
        if pos.any():
            med[ch] = np.median(-np.log10(v[pos]))
    return med, bad


def extract_patches(img, H, window):
    """Per patch: median scanner density (24, 3), quadrant spread (24, 3), non-positive count, window rectangles."""
    h, w = img.shape[:2]
    D, Q = np.full((24, 3), np.nan), np.full((24, 3), np.nan)
    nonpos, rects, outside = np.zeros(24, int), [], np.zeros(24, bool)
    for p in range(24):
        c, r = p % 6, p // 6
        x0, y0, x1, y1 = window_rect(H, c, r, window)
        outside[p] = not window_inside(H, c, r, (x0, y0, x1, y1))
        if x0 < 0 or y0 < 0 or x1 > w or y1 > h or x1 - x0 < 2 or y1 - y0 < 2:
            fail("window of patch %d lies outside the image (x %d-%d, y %d-%d)" % (p + 1, x0, x1, y0, y1))
        win = np.asarray(img[y0:y1, x0:x1], np.float64)
        D[p], nonpos[p] = _med_density(win)
        ym, xm = (y1 - y0) // 2, (x1 - x0) // 2
        qs = np.array([_med_density(win[a:b, c0:c1])[0] for a, b in ((0, ym), (ym, None)) for c0, c1 in ((0, xm), (xm, None))])
        Q[p] = qs.max(0) - qs.min(0)
        rects.append((x0, y0, x1, y1))
    return dict(D=D, Q=Q, nonpos=nonpos, rects=rects, outside=outside)


_REFS = {}


def ref_spectra(name):
    if name not in _REFS:
        _REFS[name] = cp.chart_spectra(name)[1]
    return _REFS[name]


def d_series(cct):
    xy = colour.temperature.CCT_to_xy_CIE_D(cct * 1.4388 / 1.4380)
    sd = colour.sd_CIE_illuminant_D_series(xy)
    return resample(sd.wavelengths, sd.values, cp.WL)


def planck_series(cct):
    """Planckian radiator of the given CCT on the chart wavelength grid."""
    sd = colour.sd_blackbody(cct, colour.SpectralShape(380, 700, 1))
    return resample(sd.wavelengths, sd.values, cp.WL)


def light_on(light_name, wl):
    """The named light's SPD on the wavelengths wl (1 nm steps, ascending).

    The CIE table for a named illuminant, the Planck law for P<CCT> and the CIE daylight model for D<CCT>; None for any
    other name. Outside the table the value is 0 below it and the last value above it."""
    wl = np.asarray(wl, float)
    if light_name in colour.SDS_ILLUMINANTS:
        sd = colour.SDS_ILLUMINANTS[light_name]
        return np.interp(wl, sd.wavelengths, sd.values, left=0.0)
    if light_name.startswith("P"):
        return colour.sd_blackbody(float(light_name[1:]), colour.SpectralShape(wl[0], wl[-1], 1)).values
    if light_name.startswith("D"):
        xy = colour.temperature.CCT_to_xy_CIE_D(float(light_name[1:]) * 1.4388 / 1.4380)
        sd = colour.sd_CIE_illuminant_D_series(xy)
        return np.interp(wl, sd.wavelengths, sd.values, left=0.0)
    return None


def light_below_exposure(light_name, spd_wl, curves):
    """Per-layer exposure (3,) of a flat unit reflector from the light below the cp.WL grid, or None.

    curves: [(wavelengths, linear sensitivity)] per layer from the traced sensitivity. The light below cp.WL[0] comes from
    light_on, normalised to the run's SPD at cp.WL[0] (as route_ecn2.uv_weight does); the sum runs over 1 nm steps from
    300 nm to cp.WL[0] - 1 nm. None when light_on cannot extend the light or no layer is traced below cp.WL[0]."""
    if not any(w[0] < cp.WL[0] for w, _ in curves):
        return None
    ge = np.arange(300.0, cp.WL[0] + 1)
    ext = light_on(light_name, ge)
    if ext is None:
        return None
    lo = ext[:-1] * (spd_wl[0] / ext[-1] if ext[-1] > 0 else 1.0)
    g = ge[:-1]
    return np.array([float((np.interp(g, w, v, left=0.0, right=0.0) * lo).sum()) for w, v in curves])


def light_set(spec):
    """(label, cases [(reference, light name, cut)], central index, {light name: spd})."""
    if spec == "daylight":
        return ("daylight", list(cp.CASES), cp.IC, {i: cp.illum(i) for i in cp.ILLUMS})
    if spec == "A":
        name, spd = "A", cp.illum("A")
    elif spec.startswith("D:"):
        try:
            cct = float(spec[2:])
        except ValueError:
            fail("--light %r: D:<CCT> needs a number" % spec)
        name, spd = "D%g" % cct, d_series(cct)
    elif spec.startswith("P:"):
        try:
            cct = float(spec[2:])
        except ValueError:
            fail("--light %r: P:<CCT> needs a number" % spec)
        name, spd = "P%g" % cct, planck_series(cct)
    else:
        fail("--light must be daylight, D:<CCT>, A or P:<CCT>")
    cases = [(r, name, c) for r in cp.REFS for c in cp.CUTS]
    return (spec, cases, cases.index(("babel_average", name, 380.0)), {name: spd})


def case_label(case):
    return "%s / %s / %g nm" % case


def build_targets(model, cases, spds, n5_g_density):
    """[(target k or None, exposure s or None, error text or None)] per case."""
    out = []
    for r, light, cut in cases:
        try:
            T, s = model.target(ref_spectra(r), spds[light], cut, n5_g_density)
            out.append((T, s, None))
        except ValueError as e:
            out.append((None, None, str(e)))
    return out


# ---------------- alternatives through the fit ----------------
def alternatives_pass(setup, model, case, spds, T0, Kfill, tlab0, usable, rec, rec_stage):
    """(rows, flag rows): the recommended stage refitted on each alternative target of the route.

    Per alternative: group, name, the largest dE2000 between its target Lab and the central one (and the patch), and per
    fitted control the refitted value and its shift from a BASELINE: the central target refitted by the same procedure
    on the same patches (starting at the recommended values on the usable patches with a target in both). The baseline
    removes the refit's own offset from the recommendation (fit_one keeps the lower-cost start, which can land a step or
    more away from the recommended values on an unchanged target). A control whose spread (max - min over the baseline
    and the group's alternatives) exceeds the route's bracket_limit gives a BRACKET_SPREAD flag row for the group."""
    if not hasattr(setup, "alternatives"):
        return [], []
    names = list(rec_stage["params"])
    rows, by_group, base = [], {}, {}
    tl0 = np.nan_to_num(tlab0)
    for a in setup.alternatives(model, case, spds, T0):
        row = dict(group=a["group"], name=a["name"])
        tl = a.get("tlab")
        if tl is None:
            row["error"] = a.get("error") or "no target"
            rows.append(row); continue
        tl = np.asarray(tl, float)
        ok = np.isfinite(tl).all(1) & np.isfinite(tlab0).all(1)
        if not ok.any():
            row["error"] = "no patch has a target in both"
            rows.append(row); continue
        de = de2000(tl[ok][:, :3], tlab0[ok][:, :3])
        j = int(np.argmax(de))
        row.update(target_max_de2000=float(de[j]), target_patch=int(np.flatnonzero(ok)[j]) + 1)
        if names:
            idx = fit_set(rec_stage, usable & ok)
            if len(idx) == 0:
                row["error"] = "no usable patch of the recommended stage has a target in both"
                rows.append(row); continue
            key = tuple(int(i) for i in idx)
            if key not in base:
                base[key] = fit_one(setup, Kfill, tl0, idx, rec_stage, starts=[rec["values"]])
            b0 = base[key]
            vals = fit_one(setup, Kfill, tl, idx, rec_stage, starts=[rec["values"]])
            row["n_patches"] = int(len(idx))
            row["values"] = {n: vals[n] for n in names}
            row["baseline"] = {n: b0[n] for n in names}
            row["shift"] = {n: round(vals[n] - b0[n], 9) for n in names}
            by_group.setdefault(a["group"], []).append(row)
        rows.append(row)
    flag_rows = []
    for group, grows in by_group.items():
        for n in names:
            v = [r["baseline"][n] for r in grows] + [r["values"][n] for r in grows]
            spread, lim = max(v) - min(v), setup.bracket_limit(n)
            if spread > lim:
                flag_rows.append(dict(flag="BRACKET_SPREAD", where="%s (%s), %s" % (setup.ctl[n]["label"], n, group),
                                      detail="spread %.3f over the %s alternatives (limit %.4g)" % (spread, group, lim)))
    return rows, flag_rows


def largest_shift(setup, row):
    """(label, signed shift) of the control with the largest shift in units of its bracket limit, or None."""
    sh = row.get("shift")
    if not sh:
        return None
    n = max(sh, key=lambda q: abs(sh[q]) / setup.bracket_limit(q))
    return setup.ctl[n]["label"], sh[n]


def alternatives_cells(setup, row):
    """[group, name, target dE (patch), largest control shift] as text."""
    if "error" in row:
        return [row["group"], row["name"], "no target: %s" % row["error"], "-"]
    ls = largest_shift(setup, row)
    return [row["group"], row["name"], "%s (%d)" % (f2(row["target_max_de2000"]), row["target_patch"]),
            "%s %+.3f" % ls if ls else "-"]


def print_alternatives(setup, rows, rec):
    if not rows:
        return
    print("\nalternatives (central target under each alternative; %s refitted, shifts against the same refit of the "
          "central target)" % rec["name"])
    print("  %-16s %-42s %-24s %s" % ("group", "alternative", "target max dE2000 (patch)", "largest control shift"))
    for r in rows:
        c = alternatives_cells(setup, r)
        print("  %-16s %-42s %-24s %s" % tuple(c))


# ---------------- compiled check ----------------
SHIM = r"""#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef struct { float x, y, z; } float3;
static float3 make_float3(float a, float b, float c){ float3 v={a,b,c}; return v; }
#define __DEVICE__ static
#define __CONSTANT__ static const
static float _powf(float a, float b){ return powf(a,b); }
static float _fmaxf(float a, float b){ return fmaxf(a,b); }
static float _fminf(float a, float b){ return fminf(a,b); }
static float _fabs(float a){ return fabsf(a); }
static float _log10f(float a){ return log10f(a); }
static float _exp10f(float a){ return powf(10.0f,a); }
static float _clampf(float a,float l,float h){ return fminf(fmaxf(a,l),h); }
#define DEFINE_UI_PARAMS(name, label, type, ...) float name = 0;
#define DCTLUI_SLIDER_FLOAT 0
#define DCTLUI_CHECK_BOX 0
#define DCTLUI_COMBO_BOX 0
"""


class CompiledDctl:
    """One DCTL compiled to a stdin/stdout harness; controls are set by name on the command line."""

    def __init__(self, dctl, controls, tmp):
        self.names = list(controls)
        enums = "".join("enum { %s };\n" % ", ".join(c["ids"]) for c in controls.values() if "ids" in c)
        sets = "".join('    if (!strcmp(argv[i], "%s")) %s = v;\n' % (n, n) for n in self.names)
        main = ("int main(int argc, char **argv){\n  for (int i = 1; i + 1 < argc; i += 2){ float v = (float)atof(argv[i+1]);\n"
                + sets + "  }\n  float r, g, b;\n  while (scanf(\"%f %f %f\", &r, &g, &b) == 3){\n"
                "    float3 o = transform(0, 0, 0, 0, r, g, b); printf(\"%.9g %.9g %.9g\\n\", o.x, o.y, o.z);\n  }\n  return 0;\n}\n")
        stem = re.sub(r"\W", "_", Path(dctl).stem)
        src, self.exe = Path(tmp) / (stem + ".c"), Path(tmp) / stem
        src.write_text(SHIM + enums + '#include "%s"\n' % str(dctl) + main)
        r = subprocess.run(["cc", "-w", "-O1", "-o", str(self.exe), str(src), "-lm"], capture_output=True, text=True)
        if r.returncode:
            raise RuntimeError("cc failed on %s: %s" % (Path(dctl).name, r.stderr[:500]))

    def run(self, values, k):
        args = [str(self.exe)]
        for n, v in values.items():
            args += [n, repr(float(v))]
        text = "\n".join("%.9g %.9g %.9g" % tuple(r) for r in np.atleast_2d(k))
        r = subprocess.run(args, input=text + "\n", capture_output=True, text=True)
        if r.returncode:
            raise RuntimeError("harness failed: %s" % r.stderr[:300])
        return np.array([[float(x) for x in l.split()] for l in r.stdout.strip().splitlines()])


# ---------------- images ----------------
def read_exr_rgb(path):
    import OpenEXR
    f = OpenEXR.File(str(path))
    px = np.asarray(f.channels()["RGB"].pixels, dtype=np.float32)
    meta = f.header().get("capture_metadata")
    if isinstance(meta, bytes):
        meta = meta.decode()
    return px, (json.loads(meta) if meta else None)


def write_chart_check(path, setup, img, H, rects):
    from PIL import Image, ImageDraw, ImageFont
    pts = cx.apply_h(H, [(-0.5, -0.5), (5.5, -0.5), (-0.5, 3.5), (5.5, 3.5)])
    h, w = img.shape[:2]
    x0, x1 = max(0, int(pts[:, 0].min())), min(w, int(pts[:, 0].max()) + 1)
    y0, y1 = max(0, int(pts[:, 1].min())), min(h, int(pts[:, 1].max()) + 1)
    step = max(1, int(math.ceil((x1 - x0) / CHECK_WIDTH)))
    sub = img[y0:y1:step, x0:x1:step]
    im = Image.fromarray(setup.render_before(sub))
    dr = ImageDraw.Draw(im)
    try:
        font = ImageFont.load_default(size=16)
    except TypeError:
        font = ImageFont.load_default()
    for p, (a, b, c, d) in enumerate(rects):
        box = [((a - x0) / step, (b - y0) / step), ((c - x0) / step, (d - y0) / step)]
        dr.rectangle(box, outline=(0, 0, 0), width=3)
        dr.rectangle(box, outline=(255, 255, 0), width=1)
        dr.text((box[0][0] + 3, box[0][1] + 2), str(p + 1), fill=(255, 255, 255), font=font, stroke_width=1,
                stroke_fill=(0, 0, 0))
    im.save(path)
    return step, (x0, y0, x1, y1)



ROLL_SKIP_ROLES = ("dmin", "dmax", "plain")
ROLL_META_KEYS = ("roll_anchor", "exposure_s", "iso")


def meta_same(a, b):
    """Equality of capture-metadata values; numbers compare to a relative 1e-9."""
    if isinstance(a, dict) and isinstance(b, dict):
        return a.keys() == b.keys() and all(meta_same(a[k], b[k]) for k in a)
    if isinstance(a, (list, tuple)) and isinstance(b, (list, tuple)):
        return len(a) == len(b) and all(meta_same(x, y) for x, y in zip(a, b))
    if isinstance(a, (int, float)) and isinstance(b, (int, float)) and not isinstance(a, bool) and not isinstance(b, bool):
        return math.isclose(a, b, rel_tol=1e-9, abs_tol=0.0)
    return a == b


def roll_skip(roll_dir):
    """EXR file names the roll pass skips: plain.exr and the D-min and D-max frames named in the roll's anchor JSON."""
    roll = Path(roll_dir)
    skip = {"plain.exr"}
    jp = roll / (roll.name + ".json")
    if not jp.is_file() and len(list(roll.glob("*.json"))) == 1:
        jp = next(roll.glob("*.json"))
    try:
        with open(jp) as fh:
            j = json.load(fh)
    except (OSError, TypeError, ValueError):
        return skip
    frames = j.get("frames") if isinstance(j, dict) else None
    if not isinstance(frames, dict):
        return skip
    for role in ("dmin", "dmax"):
        try:
            f = frames[role]["R"]["file"]
        except (KeyError, TypeError, ValueError):
            continue
        if isinstance(f, str) and f:
            skip.add(f)
    return skip


def roll_pass(setup, roll_dir, out_dir, skip, vals, basis, on_frame=None, chart_meta=None, mismatch=None):
    """Defaults and recommended chain on every other EXR of the roll; PNGs in out_dir/frames.

    Frames whose capture_metadata role is dmin, dmax or plain are skipped. With chart_meta, every frame carrying metadata is
    compared on ROLL_META_KEYS; a difference still renders the frame and appends dict(frame, keys) to the list mismatch.
    Frames without metadata are not checked."""
    from PIL import Image
    fr = Path(out_dir) / "frames"
    fr.mkdir(parents=True, exist_ok=True)
    rows = []
    files = [f for f in sorted(Path(roll_dir).glob("*.exr")) if f.name not in skip]
    for k, f in enumerate(files, 1):
        px, meta = read_exr_rgb(f)
        if meta and meta.get("role") in ROLL_SKIP_ROLES:
            del px
            continue
        if meta and chart_meta and mismatch is not None:
            diff = [key for key in ROLL_META_KEYS if not meta_same(meta.get(key), chart_meta.get(key))]
            if diff:
                mismatch.append(dict(frame=f.name, keys=diff))
        sub = px[::DECIMATE, ::DECIMATE]
        del px
        pair = []
        for tag, arr in (("before", setup.render_before(sub)), ("after", setup.render_after(sub, vals, basis))):
            im = Image.fromarray(arr)
            pn = fr / ("%s_%s.png" % (f.stem, tag))
            im.save(pn)
            pair.append(pn)
        rows.append((f.name, pair[0], pair[1]))
        if on_frame:
            on_frame(k, len(files), f.name)
    return rows


# ---------------- report ----------------
def jsonable(o):
    if isinstance(o, dict):
        return {str(k): jsonable(v) for k, v in o.items()}
    if isinstance(o, (list, tuple)):
        return [jsonable(v) for v in o]
    if isinstance(o, np.ndarray):
        return jsonable(o.tolist())
    if isinstance(o, (np.floating, float)):
        return None if not math.isfinite(float(o)) else float(o)
    if isinstance(o, np.integer):
        return int(o)
    if isinstance(o, np.bool_):
        return bool(o)
    if isinstance(o, Path):
        return str(o)
    return o


class Raw(str):
    pass


def esc(x):
    return str(x) if isinstance(x, Raw) else html.escape(str(x))


def table(headers, rows, cls=""):
    head = "".join("<th>%s</th>" % esc(h) for h in headers)
    body = "".join("<tr>%s</tr>" % "".join("<td>%s</td>" % esc(c) for c in r) for r in rows)
    return '<table class="%s"><thead><tr>%s</tr></thead><tbody>%s</tbody></table>' % (cls, head, body)


def f2(x, n=2):
    return "-" if x is None or not np.isfinite(x) else ("%%.%df" % n) % x


def fval(setup, name, v):
    c = setup.ctl[name]
    if "ids" in c:
        return c["labels"][int(v)]
    if c["type"] == "DCTLUI_CHECK_BOX":
        return "On" if v else "Off"
    return ("%%.%df" % max(0, int(round(-math.log10(c["step"]))))) % v


def png_b64(src, width=None):
    from PIL import Image
    im = Image.open(src) if not isinstance(src, Image.Image) else src
    if width and im.width > width:
        im = im.resize((width, max(1, round(im.height * width / im.width))), Image.LANCZOS)
    buf = io.BytesIO()
    im.save(buf, "PNG")
    return "data:image/png;base64," + base64.b64encode(buf.getvalue()).decode()


CSS = """
:root{--bg:#fff;--fg:#1c1c1e;--mut:#5c5c63;--line:#d4d4d9;--hi:#eef3fb;--bad:#a1260d}
@media (prefers-color-scheme: dark){:root{--bg:#18181b;--fg:#e6e6ea;--mut:#9a9aa3;--line:#3a3a42;--hi:#1f2a3a;--bad:#ff8a70}}
body{background:var(--bg);color:var(--fg);font:15px/1.5 system-ui,sans-serif;max-width:1100px;margin:0 auto;padding:16px}
h1{font-size:1.5em}h2{font-size:1.15em;margin-top:2em;border-bottom:1px solid var(--line)}
table{border-collapse:collapse;margin:.6em 0;font-size:.9em}th,td{border:1px solid var(--line);padding:3px 8px;text-align:right}
th:first-child,td:first-child{text-align:left}tr.rec td{background:var(--hi);font-weight:600}.mut{color:var(--mut)}.bad{color:var(--bad)}
img{max-width:100%;height:auto}.pair{display:flex;gap:6px;flex-wrap:wrap;margin-bottom:10px}.pair img{width:48%;min-width:260px}
"""


def build_html(R):
    S = R["setup"]; rec = R["recommended"]; i = R["inputs"]
    title = "ColorChecker calibration (experimental model matching): %s" % S.title_stock(i)
    h = ["<!doctype html><html lang='en'><head><meta charset='utf-8'><meta name='viewport' content='width=device-width,initial-scale=1'>",
         "<title>%s</title><style>%s</style></head><body>" % (html.escape(title), CSS),
         "<h1>%s</h1>" % html.escape(title)]
    h.append(table(["Item", "Value"], S.inputs_rows(R) + [
        ("Jobs", i["jobs"]), ("Roll anchor", R["roll_anchor"]), ("Generated", R["generated"]), ("Git revision", R["git_revision"] or "unavailable")]))
    h.append("<h2>Settings to enter</h2>" + S.rec_line(rec))
    if rec["name"] == "S0":
        h.append("<p><b>%s.</b> The tables show the defaults.</p>" % NO_GAIN)
    h.extend(S.settings_html(R))
    h.append("<p>%s</p>" % html.escape(S.SCOPE))
    h.append("<p>%s</p>" % html.escape(S.SAME_MASTER))
    h.append("<h2>Stage comparison</h2>")
    rows = []
    for s in R["stages"]:
        first = Raw("<b>%s</b>" % s["name"]) if s["name"] == rec["name"] else (s["name"] if s["eligible"] else "%s (not eligible: underdetermined)" % s["name"])
        rows.append(([first] + S.stage_cells(s) + [at_limit_text(S, s)], s["name"] == rec["name"]))
    t = table(S.stage_headers() + ["At limit"], [r for r, _ in rows])
    for r, is_rec in rows:
        if is_rec:
            t = t.replace("<tr><td>%s</td>" % esc(r[0]), "<tr class='rec'><td>%s</td>" % esc(r[0]), 1)
    h.append(t)
    h.append("<p class='mut'>%s</p>" % html.escape(S.FOOTNOTE))
    h.append("<p>Rule: %s. Means run over the usable patches.</p>" % html.escape(R["rule"]))
    h.append("<h2>Settings of every stage</h2>")
    h.append(table(["Control"] + [s["name"] for s in R["stages"]], S.stage_settings_rows(R)))
    h.append("<h2>Per patch</h2>")
    heads, pr = S.patch_table(R)
    h.append(table(heads, pr))
    h.append("<p class='mut'>%s</p>" % html.escape(S.SAME_MASTER))
    h.append("<h2>Light scenario sensitivity</h2><p>Refits of every stage for each case of the light set (%d cases, central %s).</p>"
             % (len(R["bracket"]["cases"]), html.escape(R["light"]["central"])))
    h.append(table(["Case", "Exposure solved (log10)", "Usable patches", "Error"],
                   [[c["case"], f2(c.get("exposure"), 3), c.get("usable", "-"), c.get("error") or ""] for c in R["bracket"]["cases"]]))
    h.append(table(["Slider (%s)" % rec["name"], "Central", "Min", "Max", "Spread"],
                   [[setup_label(S, n), fval(S, n, v["central"]), fval(S, n, v["min"]), fval(S, n, v["max"]), f2(v["spread"], 3)]
                    for n, v in R["bracket"]["recommended_sliders"].items()]))
    br = R["bracket"]
    h.append("<p>Common evaluation set (usable with a finite target in every solved case): %d patches.</p>" % br["common_set_size"])
    if br["in_sample_mean_range"] is None:
        h.append("<p><b>range suppressed: common patch set too small</b></p>")
    else:
        h.append(table(["Stage", "In-sample mean dE on the common set, min", "max"],
                       [[s, f2(v["min"]), f2(v["max"])] for s, v in br["in_sample_mean_range"].items()]))
    if br.get("target_outside") is not None:
        h.append("<p>Target values outside [0, 1] after the master, before the clamp (usable patch-channels): %d.</p>" % br["target_outside"])
    h.append("<p>%s</p>" % html.escape(LIGHT_NOTE))
    if R.get("alternatives"):
        h.append("<h2>Alternatives to the sensitivity model</h2><p>The central target is solved again on the same Neutral 5 "
                 "under each alternative treatment of sensitivity outside the traced span, and %s is refitted from its "
                 "recommended values on the usable patches with a target in both. Shifts are taken against the same refit of the "
                 "central target, which removes the refit's own offset. The largest control shift is chosen in units of "
                 "its bracket limit.</p>" % html.escape(rec["name"]))
        h.append(table(["Group", "Alternative", "Target max dE2000 (patch)", "Largest control shift", "Control shifts"],
                       [alternatives_cells(S, a) + [", ".join("%s %+.3f" % (setup_label(S, n), v) for n, v in a["shift"].items()) if a.get("shift") else "-"]
                        for a in R["alternatives"]]))
    h.append("<h2>Flags</h2>")
    h.append(table(["Flag", "Where", "Detail"], [[f["flag"], f["where"], f["detail"]] for f in R["flags"]]) if R["flags"] else "<p>none</p>")
    cc = R["compiled_check"]
    h.append("<h2>Compiled check</h2><p>%s</p>" % html.escape(cc["text"]))
    h.append("<h2>Caveats</h2><ul>%s</ul>" % "".join("<li>%s</li>" % html.escape(c) for c in S.CAVEATS))
    h.append("<h2>Chart check</h2>")
    if S.chart_note:
        h.append("<p class='mut'>%s</p>" % html.escape(S.chart_note))
    h.append("<img alt='chart check' src='%s'>" % R["chart_check_b64"])
    if R["roll_frames"]:
        h.append("<h2>Roll frames (before | after)</h2><p class='mut'>%s</p>" % S.ROLL_TEXT)
        mm = {m["frame"]: m["keys"] for m in R["roll_mismatch"]}
        if mm:
            h.append("<p class='bad'>%d frame(s) carry capture metadata that differs from the chart frame (rendered anyway): %s.</p>"
                     % (len(mm), html.escape("; ".join("%s (%s)" % (n, ", ".join(k)) for n, k in mm.items()))))
        for name, b, a in R["roll_frames"]:
            h.append("<h3>%s</h3>%s<div class='pair'><img alt='before' src='%s'><img alt='after' src='%s'></div>"
                     % (html.escape(name), ("<p class='bad'>metadata differs from the chart frame: %s</p>" % html.escape(", ".join(mm[name]))) if name in mm else "", b, a))
    h.append("</body></html>")
    return "\n".join(h)


def setup_label(S, n):
    return "%s (%s)" % (S.ctl[n]["label"], n)


# ---------------- main ----------------
def parse_corners(items):
    out = []
    for s in items:
        try:
            x, y = (float(v) for v in s.split(","))
        except ValueError:
            fail("corner %r is not X,Y" % s)
        out.append((x, y))
    return out


def main(argv=None):
    raw = sys.argv[1:] if argv is None else list(argv)
    flags = {x for x in raw if x.startswith("--")}
    if "--crosstalk" in flags:
        import route_ecn2
        route_ecn2.require_crosstalk()
    if not raw or "--gui" in raw or ("--crosstalk" in flags and flags <= {"--roll-dir", "--crosstalk"}):
        g = argparse.ArgumentParser(description="ColorChecker calibration windows: run from a scan roll folder.")
        g.add_argument("--gui", action="store_true")
        g.add_argument("--roll-dir", default=None)
        g.add_argument("--crosstalk", action="store_true", help="ECN-2 only: add the EXPERIMENTAL Density Crosstalk ADX16 stages")
        ga = g.parse_args(raw)
        import colorchecker_calibration_gui
        return colorchecker_calibration_gui.run(Path(ga.roll_dir) if ga.roll_dir else Path.cwd(), crosstalk=ga.crosstalk)
    return analysis_main(raw)




def analysis_main(argv):
    ap = argparse.ArgumentParser(description="Fit DCTL controls to a ColorChecker frame (C-41 print route or ECN-2 ADX16 route).")
    ap.add_argument("--roll-dir", required=True)
    ap.add_argument("--chart", required=True, help="frame stem (e.g. 0015) or a path to the EXR")
    ap.add_argument("--stock", required=True, help="key of portra_stocks.STOCKS (C-41) or of v3_scene_engine.STOCKS (ECN-2: 50D, 250D, 200T, 500T)")
    ap.add_argument("--sensor", required=True, help="folder name under builds/")
    ap.add_argument("--paper", default=None, help="print cube token, e.g. PortraEndura (C-41 stocks only, required there)")
    ap.add_argument("--corners", nargs=4, required=True, metavar="X,Y",
                    help="EXR pixel centres of patch 1, 6, 19 and 24, in that order")
    ap.add_argument("--window", type=float, default=0.45, help="window side as a fraction of the patch pitch")
    ap.add_argument("--exclude", type=int, nargs="*", default=[], help="1-based patch numbers left out of every fit")
    ap.add_argument("--light", default="daylight", help="daylight, D:<CCT>, A or P:<CCT> (Planckian)")
    ap.add_argument("--gamma", type=float, default=None, help="C-41 stocks only (default: the paper's, 1.00 on every shipped paper)")
    ap.add_argument("--gain", type=float, default=0.0, help="C-41 stocks only")
    ap.add_argument("--exposure", type=float, default=None, help="Printer Lights Exposure in stops (ECN-2 stocks only, default: the node's own)")
    ap.add_argument("--grey-lift", choices=("aces2", "aces1", "off"), default=None, help="Printer Lights Grey Lift (ECN-2 stocks only, default: the node's own)")
    ap.add_argument("--no-locus", action="store_true", help="Locus Stock Off (default: the roll's stock)")
    ap.add_argument("--crosstalk", action="store_true", help="ECN-2 only: add the EXPERIMENTAL Density Crosstalk ADX16 stages")
    ap.add_argument("--out", default=None)
    ap.add_argument("--no-roll-pass", action="store_true")
    ap.add_argument("--jobs", type=int, default=None, help="worker processes (default: performance cores - 2, memory capped)")
    ap.add_argument("--no-batch-jac", action="store_true", help="scipy's internal 2-point Jacobian instead of the batched one")
    ap.add_argument("--preview-only", action="store_true", help="write chart_check.png and print the patch table")
    a = ap.parse_args(argv)
    if a.crosstalk:
        import route_ecn2
        route_ecn2.require_crosstalk()
    warnings.simplefilter("ignore")
    t_start = time.time()
    global BATCH_JAC
    BATCH_JAC = not a.no_batch_jac
    route = route_of(a.stock)
    if route == "c41":
        if a.paper is None:
            fail("--paper is required for a C-41 stock")
        if a.exposure is not None:
            fail("--exposure applies to ECN-2 stocks only")
        if a.grey_lift is not None:
            fail("--grey-lift applies to ECN-2 stocks only")
        if a.crosstalk:
            fail("--crosstalk applies to ECN-2 stocks only; C-41 stock %s has its own Density Crosstalk node" % a.stock)
        import route_c41
        if a.gamma is None:
            a.gamma = route_c41.default_gamma(a.paper)
        spec = (a.stock, a.sensor, a.paper, not a.no_locus, a.gamma, a.gain)
    else:
        if a.paper is not None:
            fail("--paper applies to C-41 stocks only; ECN-2 stock %s has no print paper" % a.stock)
        if a.gamma not in (None, 1.0) or a.gain != 0.0:
            fail("--gamma and --gain apply to C-41 stocks only")
        spec = (a.stock, a.sensor, a.exposure, not a.no_locus, a.crosstalk, None if a.grey_lift is None else "GL_" + a.grey_lift.upper())
    if a.jobs is None:
        jobs, perf = default_jobs()
        say("jobs: %d (performance cores %s, reserving %d; efficiency cores left free)" % (jobs, perf if perf else "unknown", RESERVED_CORES))
    else:
        jobs = max(1, a.jobs)
        say("jobs: %d (--jobs override)" % jobs)

    roll = Path(a.roll_dir)
    if not roll.is_dir():
        fail("roll directory %s not found" % roll)
    chart = Path(a.chart) if Path(a.chart).is_file() else roll / (a.chart if a.chart.endswith(".exr") else a.chart + ".exr")
    if not chart.is_file():
        fail("chart frame %s not found" % chart)
    setup = make_route(spec)
    out = Path(a.out) if a.out else roll / "colorchecker_calibration"
    out.mkdir(parents=True, exist_ok=True)

    # 1-3. read, extract, orient
    say(progress(1, 7, "Reading the chart frame %s" % chart.name))
    img, meta = read_exr_rgb(chart)
    say("  %d x %d px" % (img.shape[1], img.shape[0]))
    if not meta or not meta.get("roll_anchor"):
        fail("%s carries no roll_anchor in its capture_metadata (anchor not baked in)" % chart.name)
    anchor = meta["roll_anchor"]
    H = grid_homography(parse_corners(a.corners))
    say(progress(2, 7, "Extracting the 24 patches (window %g of the pitch)" % a.window))
    ex = extract_patches(img, H, a.window)
    kin, K, clipped = setup.measure(ex["D"])
    setup.orientation_check(K)
    flags_by_patch = {p: [] for p in range(24)}
    flag_rows = []

    def flag(p, name, detail):
        flags_by_patch[p].append(name)
        flag_rows.append(dict(flag=name, where="patch %d (%s)" % (p + 1, NAMES[p]), detail=detail))

    nodata = ~np.isfinite(ex["D"]).all(1)
    excluded = np.zeros(24, bool)
    for p in a.exclude:
        if not 1 <= p <= 24:
            fail("--exclude %d is not a patch number" % p)
        excluded[p - 1] = True
    for p in range(24):
        if nodata[p]:
            flag(p, "NO_DATA", "no positive sample in the window")
        if ex["nonpos"][p]:
            flag(p, "NONPOSITIVE", "%d samples <= 0 left out of the medians; patch excluded from every fit" % ex["nonpos"][p])
        if ex["outside"][p]:
            flag(p, "WINDOW_OUTSIDE", "a window corner lies more than %.2f grid units from the patch centre" % WINDOW_HALF_MAX)
        if np.nanmax(ex["Q"][p]) > QUADRANT_SPREAD_D:
            flag(p, "QUADRANT_SPREAD", "quadrant medians span %s D (R G B)" % np.round(ex["Q"][p], 3).tolist())
        if clipped[p]:
            flag(p, "CLIPPED", "input k %s at 0 or 1" % np.round(kin[p], 4).tolist())
        if excluded[p]:
            flag(p, "EXCLUDED", "--exclude")
    if "QUADRANT_SPREAD" in flags_by_patch[N5]:
        flag_rows.append(dict(flag="N5_SPREAD", where="patch %d (%s)" % (N5 + 1, NAMES[N5]),
                              detail="quadrant medians span %s D (R G B), above %.2f D; Neutral 5 anchors every target and sets the exposure"
                              % (np.round(ex["Q"][N5], 3).tolist(), QUADRANT_SPREAD_D)))
    step, box = write_chart_check(out / "chart_check.png", setup, img, H, ex["rects"])
    if a.preview_only:
        print(setup.preview_header())
        for p in range(24):
            print(setup.preview_row(p, ex["D"][p], K[p], flags_by_patch[p]))
        print("wrote %s" % (out / "chart_check.png"))
        return 0
    del img

    ok5, why5 = n5_admissible(flags_by_patch[N5])
    if not ok5:
        fail(why5)

    say("  flags so far: %d" % len(flag_rows))

    # 5. targets
    say(progress(3, 7, "Building the model targets (light %s)" % a.light))
    model = setup.make_model()
    label, cases, ic, spds = light_set(a.light)
    n5_g = setup.n5_anchor(K)
    tgts = build_targets(model, cases, spds, n5_g)
    if tgts[ic][0] is None:
        fail("central case: %s" % tgts[ic][2])
    T0, s0, _ = tgts[ic]
    usable = ~nodata & ~clipped & ~excluded & (ex["nonpos"] == 0) & ~ex["outside"] & np.isfinite(T0).all(1)
    for p, name_, detail in setup.target_flags(model, cases[ic], spds, T0, s0):
        flag(p, name_, detail)
    usable &= np.isfinite(T0).all(1)
    if usable.sum() < MIN_USABLE or usable[GREYS].sum() < 3:
        fail("%d usable patches (%d greys); at least %d and 3 needed" % (usable.sum(), usable[GREYS].sum(), MIN_USABLE))
    is_c41 = route == "c41"
    if is_c41:
        setup.separation = route_c41.colour_separation(model, cases[ic], spds, s0, ex["D"], usable)
    if is_c41 and not stage_eligible(setup.stages[-1], usable):
        fail("the C-41 fit needs at least 4 usable patches among 19-23; usable: %s"
             % ([int(p) + 1 for p in fit_set(setup.stages[-1], usable)] or "none"))
    say("  %d light cases, central %s, exposure %.3f log10; %d of 24 patches usable, %d flags"
        % (len(cases), case_label(cases[ic]), s0, usable.sum(), len(flag_rows)))
    Kfill = np.where(np.isfinite(K), K, 0.5)
    if is_c41:
        gamma = setup.shared_contrast(Kfill, T0, usable)
        if gamma is not None:
            say("  Gamma %.2f in place of %.2f: it carries the film's extra contrast" % (gamma, setup.target_gamma))
            setup.gamma = gamma
            spec = spec[:4] + (gamma, a.gain, setup.target_gamma)
    tlab0 = setup.target_lab(T0)

    # 7. fits
    ref = setup.target_ref(T0)
    runner = Runner(setup, spec, jobs).__enter__()
    say(progress(4, 7, "Fitting the stages"))

    def stage_line(st, v):
        d = stage_de(stage_route(setup, st), Kfill, np.nan_to_num(tlab0), v, st["basis"])[usable]
        say("  %s %s: mean dE %.2f" % (st["name"], setup.stage_desc(st), d.mean()))

    sols = fit_stages(setup, Kfill, tlab0, usable, on_stage=stage_line)
    say(progress(5, 7, "Leave-one-out refits"))
    loos = loo_all(setup, Kfill, tlab0, usable, sols, runner=runner,   # 8
                   on_fold=lambda p, k, n: say(progress(k, n, "patch %d %s" % (p + 1, NAMES[p]), step=False)))
    res = []
    for st in setup.stages:
        v = sols[st["name"]]
        with np.errstate(all="ignore"):
            de = np.where(np.isfinite(tlab0).all(1) & np.isfinite(K).all(1), stage_de(stage_route(setup, st), Kfill, np.nan_to_num(tlab0), v, st["basis"]), np.nan)
        loo = loos[st["name"]]
        extras = stage_route(setup, st).stage_extras(Kfill, v, st["basis"], usable, ref)
        res.append(dict(name=st["name"], text=st["text"], n_params=len(st["params"]), basis=st["basis"],
                        eligible=stage_eligible(st, usable), at_limit=at_limit_ids(setup, st, v),
                        **setup.basis_fields(st), values=v, de=de, loo=loo, **extras,
                        **{"in": block(de, usable)}))
        lb = block(loo, usable)
        res[-1].update(loo_mean=lb["mean"], loo_colours=lb["colours"], loo_greys=lb["greys"], loo_max=lb["max"])
    target_outside = setup.target_outside(ref, usable)
    for st, r_ in zip(setup.stages, res):
        if not r_["eligible"]:
            n_res, n_par = stage_dof(st, usable)
            flag_rows.append(dict(flag="UNDERDETERMINED", where=st["name"],
                                  detail="%d residuals per fold <= %d parameters; shown, not eligible for the recommendation" % (n_res, n_par)))
    # 10. recommendation
    rec = res[-1] if is_c41 else recommend(res)
    rule = setup.GREYS_RULE if is_c41 else rule_text(setup.stages)
    rec_stage = next(s for s in setup.stages if s["name"] == rec["name"])
    alt_rows, alt_flags = alternatives_pass(setup, model, cases[ic], spds, T0, Kfill, tlab0, usable, rec, rec_stage)

    # 9. bracket
    bracket_vals = {}
    common = common_eval_set(usable, [t[0] for t in tgts])
    common_ok = bool(common.sum() >= MIN_USABLE and common[GREYS].sum() >= 3)
    in_means = {s["name"]: [] for s in setup.stages[1:]}
    case_notes, incomplete = [], []
    todo = [c for c, (T, _, _) in enumerate(tgts) if T is not None and c != ic]
    pre = {c: (usable & np.isfinite(tgts[c][0]).all(1), setup.target_lab(tgts[c][0])) for c in todo}
    say(progress(6, 7, "Light scenarios (%d refits besides the central case)" % len(todo)))
    fits = dict(zip(todo, runner.map(_t_case, [(Kfill, pre[c][1], pre[c][0], sols) for c in todo],
                                     lambda i, k: say(progress(k, len(todo), case_label(cases[todo[i]]), step=False)))))
    runner.__exit__(None, None, None)
    for c, (T, s, err) in enumerate(tgts):
        if T is None:
            case_notes.append(dict(case=case_label(cases[c]), error=err))
            incomplete.append("%s: %s" % (case_label(cases[c]), err)); continue
        if c == ic:
            vals_c = {s_["name"]: s_["values"] for s_ in res}; us = usable; tl = tlab0
        else:
            us, tl = pre[c]
            vals_c = fits[c]
        bracket_vals[c] = vals_c
        for st in setup.stages[1:]:
            d = stage_de(setup, Kfill, np.nan_to_num(tl), vals_c[st["name"]], st["basis"])
            in_means[st["name"]].append(float(d[common].mean()) if common_ok else math.nan)
        case_notes.append(dict(case=case_label(cases[c]), exposure=s, usable=int(us.sum())))
        if int(us.sum()) != int(usable.sum()):
            incomplete.append("%s: %d usable patches against %d in the central case" % (case_label(cases[c]), us.sum(), usable.sum()))
    if not common_ok:
        incomplete.append("common patch set too small: %d patches, %d greys" % (common.sum(), common[GREYS].sum()))
    if incomplete:
        flag_rows.append(dict(flag="SCENARIO_INCOMPLETE", where="light set", detail="; ".join(incomplete)))
    brk = {}
    for n in setup.params:
        arr = [bracket_vals[c][rec["name"]][n] for c in bracket_vals]
        brk[n] = dict(central=rec["values"][n], min=min(arr), max=max(arr), spread=max(arr) - min(arr))
    # 11. flags on the recommended stage
    for n in rec_stage["params"]:
        lo, hi, st_ = setup.bound(n)
        v = rec["values"][n]
        if min(v - lo, hi - v) <= st_ * 1.001:
            flag_rows.append(dict(flag="AT_LIMIT", where="%s (%s)" % (setup.ctl[n]["label"], n),
                                  detail="value %s within one step (%s) of a bound [%s, %s]" % (v, st_, lo, hi)))
        lim = setup.bracket_limit(n)
        if brk[n]["spread"] > lim:
            flag_rows.append(dict(flag="BRACKET_SPREAD", where="%s (%s)" % (setup.ctl[n]["label"], n),
                                  detail="spread %.3f over %d light cases (limit %.4g)" % (brk[n]["spread"], len(bracket_vals), lim)))
    flag_rows.extend(alt_flags)
    setup.recommended_flags(Kfill, rec, rec_stage, usable, flag_rows, flags_by_patch)
    if rec["name"] == "S0":
        flag_rows.append(dict(flag="NO_SUPPORTED_IMPROVEMENT", where="S0", detail=NO_GAIN))
    if rec["loo_mean"] > LOO_GAP_RATIO * rec["in"]["mean"]:
        flag_rows.append(dict(flag="LOO_GAP", where=rec["name"], detail="held-out mean %.2f > %.1f x in-sample mean %.2f"
                              % (rec["loo_mean"], LOO_GAP_RATIO, rec["in"]["mean"])))

    # 12. compiled check
    say(progress(7, 7, "Compiled check, roll frames and report"))
    usable_idx = np.flatnonzero(usable)
    dk = setup.compiled_check(Kfill[usable_idx], rec["values"], rec_stage["basis"])
    exit_code = 0
    if dk is None:
        flag_rows.append(dict(flag="COMPILED_CHECK_SKIPPED", where="-", detail="cc not found on PATH"))
        cc = dict(max_dk=None, text="COMPILED_CHECK_SKIPPED: cc not found on PATH.")
    elif dk > COMPILED_TOL:
        exit_code = 3
        cc = dict(max_dk=dk, text=setup.cc_fail_text(dk))
    else:
        cc = dict(max_dk=dk, text=setup.cc_pass_text(dk, len(usable_idx)))

    # report values (the matrix fit reads the same JSON-able dict that report.json holds)
    settings = setup.settings(rec_stage, rec["values"])
    cols = setup.patch_columns(Kfill, K, T0, rec["values"], rec_stage["basis"], ref)
    ckeys = list(cols)
    miss = ~np.isfinite(K).all(1)            # no measurement: the filled placeholder must not reach the report
    for k_ in ckeys:
        if k_.startswith(("corrected", "residual")):
            cols[k_] = np.where(miss[:, None], np.nan, np.asarray(cols[k_], float))
    patches = []
    for p in range(24):
        d = dict(number=p + 1, name=NAMES[p])
        d.update({k_: cols[k_][p] for k_ in ckeys[:2]})
        d.update(scan_D=ex["D"][p], quadrant_spread=ex["Q"][p], nonpositive=int(ex["nonpos"][p]), usable=bool(usable[p]))
        d.update({k_: cols[k_][p] for k_ in ckeys[2:]})
        d.update(de_s0=math.nan if miss[p] else res[0]["de"][p], de_rec=math.nan if miss[p] else rec["de"][p], de_loo=rec["loo"][p],
                 flags=flags_by_patch[p], window=ex["rects"][p])
        patches.append(d)
    stages_out = []
    for s in res:
        so = dict(name=s["name"], text=s["text"])
        if "basis_label" in s:
            so["basis_label"] = s["basis_label"]
        so.update({k_: s[k_] for k_ in setup.extra_keys})
        so.update(n_params=s["n_params"], eligible=s["eligible"], at_limit=s["at_limit"], values=s["values"], **{"in": s["in"]},
                  loo_mean=s["loo_mean"], loo_colours=s["loo_colours"], loo_greys=s["loo_greys"], loo_max=s["loo_max"],
                  loo=s["loo"], de=s["de"])
        stages_out.append(so)
    rng = {n: dict(min=min(v) if v else math.nan, max=max(v) if v else math.nan) for n, v in in_means.items()} if common_ok else None
    recommended = dict(name=rec["name"], text=rec["text"])
    if "basis_label" in rec:
        recommended["basis_label"] = rec["basis_label"]
    bracket = dict(cases=case_notes, recommended_sliders=brk, in_sample_mean_range=rng, common_set_size=int(common.sum()),
                   common_set=[int(i) + 1 for i in np.flatnonzero(common)])
    if target_outside is not None:
        bracket["target_outside"] = target_outside
    R = dict(
        setup=setup, recommended=recommended, stages=stages_out, patches=patches,
        inputs=setup.inputs_record(a, roll, chart, jobs, parse_corners(a.corners)),
        light=dict(label=label, central=case_label(cases[ic]), cases=[case_label(c) for c in cases]),
        roll_anchor=str(anchor), generated=datetime.datetime.now().strftime("%Y-%m-%d %H:%M"), git_revision=git_revision(),
        settings=settings, bracket=bracket, alternatives=alt_rows,
        flags=flag_rows, compiled_check=cc, rule=rule,
        chart_check_b64=png_b64(out / "chart_check.png"),
        roll_frames=[], roll_mismatch=[],
        extra=setup.extra_json(s0, model))
    rj = jsonable({k: v for k, v in R.items() if k not in ("setup", "chart_check_b64", "roll_frames", "extra", "matrices")})

    # 13. colour matrix (C-41, optional node 3): after the compiled check and before the outputs are written
    matrices, matrix_files = [], []
    if is_c41:
        import colour_matrix as cm
        import route_c41 as r41
        rep = json.loads(json.dumps(rj))
        for key, table in cm.tables_for(a.stock, a.paper):
            cube = r41.print_path(a.stock, table)
            if not cube.is_file():
                reason = "no print table cube %s" % cube.name
                flag_rows.append(dict(flag="MATRIX_UNAVAILABLE", where=table, detail=reason))
                say("  colour matrix %s: unavailable: %s" % (table, reason))
                continue
            try:
                mr = cm.Roll(rep, cubes=cube.parent, scanner=key)
                cfit = cm.calibrate(mr, 1.0)
                M = cm.result(mr, cfit)
            except cm.MatrixUnavailable as e:
                flag_rows.append(dict(flag="MATRIX_UNAVAILABLE", where=table, detail=str(e)))
                say("  colour matrix %s: unavailable: %s" % (table, e))
                continue
            fname = cm.OUTPUT[key] + ".json"
            (out / fname).write_text(json.dumps(M, indent=1) + "\n")
            matrix_files.append(fname)
            matrices.append(dict(table=table, file=fname, result=M))
            say("  colour matrix %s: wrote %s" % (table, out / fname))
            if not M["compiled_check"]["passed"]:
                exit_code = 3
        for key in cm.OUTPUT:
            stale = cm.OUTPUT[key] + ".json"
            if stale not in matrix_files and (out / stale).is_file():
                (out / stale).unlink()
        R["matrices"] = matrices
        rj["flags"] = jsonable(flag_rows)

    # 14. roll pass
    frames, roll_mismatch = [], []
    if not a.no_roll_pass:
        skip = roll_skip(roll)
        frames = roll_pass(setup, roll, out, skip, rec["values"], rec_stage["basis"],
                           on_frame=lambda k, n, name: say(progress(k, n, name, step=False)),
                           chart_meta=meta, mismatch=roll_mismatch)
    R["roll_frames"] = [(n, png_b64(b, EMBED_WIDTH), png_b64(af, EMBED_WIDTH)) for n, b, af in frames]
    R["roll_mismatch"] = roll_mismatch
    rj["roll_mismatch"] = jsonable(roll_mismatch)

    # 15. outputs
    say("  writing report.json and report.html")
    rj["files"] = {k: dict(path=str(v), sha256=sha256(v)) for k, v in setup.files().items()}
    rj["exposure_central"] = s0
    rj["same_master_statement"] = setup.SAME_MASTER
    rj["scope"] = setup.SCOPE
    rj["held_out_note"] = setup.FOOTNOTE
    rj["light_note"] = LIGHT_NOTE
    rj["roll_frame_files"] = [str(p) for _, b, af in frames for p in (b, af)]
    rj.update(jsonable(R["extra"]))
    if is_c41:
        rj["matrix_files"] = matrix_files
    (out / "report.json").write_text(json.dumps(rj, indent=1))
    (out / "report.html").write_text(build_html(R), encoding="utf-8")

    # stdout summary
    print("Recommended stage: %s (%s)\n" % (rec["name"], rec["text"]))
    setup.print_settings(R)
    if rec["name"] == "S0":
        print("\n%s" % NO_GAIN)
    setup.print_stages(stages_out, rec)
    print_alternatives(setup, alt_rows, rec)
    print("\nflags: %s" % (", ".join(sorted({f["flag"] for f in flag_rows})) or "none"))
    print(cc["text"])
    dt = int(round(time.time() - t_start))
    say("report: %s" % (out / "report.html"))
    say("done in %d min %d s" % (dt // 60, dt % 60))
    return exit_code


if __name__ == "__main__":
    sys.exit(main())
