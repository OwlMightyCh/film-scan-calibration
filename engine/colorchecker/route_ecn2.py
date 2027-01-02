#!/usr/bin/env python3
"""ECN-2 ADX16 route of the ColorChecker calibration: Vision3 to ADX16.cube then Printer Lights ADX16.dctl.

Holds everything specific to the ECN-2 route. The route-neutral core is colorchecker_calibration.py; the route
object is `Ecn2Route` (one interface with route_c41.Setup, documented at the head of colorchecker_calibration.py).

CHAIN (per pixel, all arrays (n, 3)):
  scanner density D = -log10(EXR value)                    (the EXRs carry the roll anchor, film base = 1.0)
  kin = clip(D / 3.30, 0, 1) -> builds/<sensor>/ecn2/Vision3 to ADX16.cube (tetrahedral) -> ADX16 code value CV
  -> Printer Lights ADX16.dctl: CV += (Exposure and trim along the neutral series + grey trim) * k * 8000/65535 (engine/ecn2 emulation)
  -> Academy ADX16 decode to ACES2065-1 -> CIELAB with a D65 white.
Printer Lights ADX16.dctl has no output clamp; the measurement path clips scanner density to the 3.30 corridor as the preshaper does. Trim R/G/B are fitted; Exposure and Locus Stock are held fixed.

OPTIONAL NODE (--crosstalk, EXPERIMENTAL, unpublished): Vision3 to ADX16.cube -> Density Crosstalk ADX16.dctl -> Printer Lights ADX16.dctl -> ADX (16-bit).
  The node is a 3x3 matrix on the untrimmed APD about the stock's mid-grey pivot P: APD += (M - I)(APD - P), M = Sn C Sn^-1 (Layer Basis on)
  or M = C (off), C the nine sliders; the CV encoding follows ST 2065-3 (k = 1.00, 0.92, 0.95). The measurement passes through the node
  (numpy emulation, vectorised over rows and parameter sets) before Printer Lights; the target path (target_cv, target_lab, target_ref)
  never does. Hold Neutral stays off in every stage. With crosstalk off the route computes exactly what it computed without the option.
"""
import re, shutil, sys, tempfile, types
from pathlib import Path
import numpy as np
import colour
from scipy.optimize import brentq, least_squares

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT)); sys.path.insert(0, str(ROOT / "engine" / "c41")); sys.path.insert(0, str(Path(__file__).resolve().parent))
import colorchecker_calibration as cc                                             # noqa: E402
import chart_model as cp                                                # noqa: E402
from engine.ecn2 import v3_scene_engine as v3, adx_validate as av, printer_lights_dctl as pl   # noqa: E402
from engine.common.lut import read_cube, tetralerp_unit               # noqa: E402
from engine.common.spectral import interp_lin                         # noqa: E402

KEYS = tuple(v3.STOCKS)
PL_DCTL = ROOT / "dctl" / "output" / "Printer Lights ADX16.dctl"
XT_DCTL = ROOT / "dctl" / "experimental" / "Density Crosstalk ADX16.dctl"
CUBE_REL = Path("ecn2") / "Vision3 to ADX16.cube"


def require_crosstalk(path=None):
    """Stop the run unless the experimental crosstalk node's DCTL is present in this checkout."""
    p = Path(XT_DCTL if path is None else path)
    if not p.is_file():
        cc.fail("the experimental crosstalk node needs %s, which this checkout does not carry" % p)
N5 = cp.N5
PARAMS_ECN2 = ("trimR", "trimG", "trimB")
DIAG = ("cRR", "cGG", "cBB")
OFFD = ("cRG", "cRB", "cGR", "cGB", "cBR", "cBG")
PARAMS_XT = PARAMS_ECN2 + DIAG + OFFD
LEGEND_TOL = 6e-5
XT_NODE = "Density Crosstalk ADX16 (EXPERIMENTAL)"
XT_CHAIN = "Vision3 to ADX16.cube -> Density Crosstalk ADX16 -> Printer Lights ADX16 -> ADX (16-bit)"
STAGES_ECN2 = [
    dict(name="S0", params=(), fit="none", basis="off", text="no correction"),
    dict(name="S1", params=PARAMS_ECN2, fit="greys", basis="off", text="Trim R/G/B, greys 19-24 only (grey-patch frame model match)"),
    dict(name="S2", params=PARAMS_ECN2, fit="all", basis="off", text="Trim R/G/B, all usable patches"),
]
STAGES_XT = STAGES_ECN2 + [
    dict(name="S3", params=PARAMS_ECN2 + DIAG, fit="greys", basis="off", text="EXPERIMENTAL: slopes + Trim R/G/B, greys 19-24 only (APD channel slopes)"),
    dict(name="S4", params=PARAMS_ECN2 + DIAG, fit="greys", basis="stock", text="EXPERIMENTAL: slopes + Trim R/G/B, greys 19-24 only (dye-layer slopes)"),
    dict(name="S5", params=PARAMS_ECN2 + DIAG, fit="all", basis="off", text="EXPERIMENTAL: slopes + Trim R/G/B, all usable patches"),
    dict(name="S6", params=PARAMS_ECN2 + DIAG, fit="all", basis="stock", text="EXPERIMENTAL: slopes + Trim R/G/B, all usable patches"),
    dict(name="S7", params=PARAMS_XT, fit="all", basis="off", text="EXPERIMENTAL: nine sliders + Trim R/G/B, all usable patches"),
    dict(name="S8", params=PARAMS_XT, fit="all", basis="stock", text="EXPERIMENTAL: nine sliders + Trim R/G/B, all usable patches"),
]
ECN2_CAVEATS = (
    "The target is the engine's model of the stock, white-balanced on Neutral 5 under the declared spectrum: each layer's exposure is taken relative to that layer's exposure of Neutral 5, which removes the light's balance at Neutral 5 exactly. Other patches, the other greys included, keep light-dependent differences according to their spectra. It is not a film measurement.",
    "No measured check covers the ECN-2 chain end to end. The one comparison against measured negatives (the Academy's Annex C matrices for 5207 and 5219) tests the dye spectra, the mask and the responsivity tables along the neutral series, and no part of the scan side.",
    "The fit cannot tell a processing error from an error in the stock model, the scanner or the anchor. Measure the anchor first: an anchor error moves every patch.",
    "With Locus Stock set, Trim R/G/B are shifts of exposure along the stock's neutral series, worth their density at mid-grey and less in the shadows; with Locus Stock Off they are constant density offsets. A true density error, such as fog or a wrong anchor, is then corrected in part only, and a chart cannot tell it from an exposure error. The trims do not correct a toe or shoulder shape change, or a colour error that differs between patches.",
    "The model treats the layers as independent (no interimage effect) and the layer sensitivities as fixed at every exposure.",
    "The chart's spectra are not measured; the two reference sets are scenarios. They start at 380 nm, so every light case leaves out the traced yellow-layer sensitivity below 380 nm (from 360 nm on 50D, 361 nm on 250D and 370 nm on 500T); the report states that band's share of the layer's exposure, and the alternatives table gives the effect of holding each patch's reflectance below 380 nm at its 380 nm value (lens transmission 1). 200T has no traced sensitivity below 380 nm, so the report states that band as untraced. Sensitivity beyond each curve's traced ends is zero in the model; the alternatives table gives the effect of tails capped by the other three Vision3 stocks.",
    "A taking filter (an 85 on a tungsten stock in daylight) is not modelled. Under a light far from the stock's balance, the trims absorb the light's colour, and one trim per channel cannot remove the change that light makes to each patch's exposure relative to Neutral 5.",
    "The ADX16 cube serves every Vision3 stock with one family dye set and one family mask. The target passes through the same cube, so the fit shares that approximation and does not correct it.",
    "Colour error is scored after the Academy ADX16 decode, in CIELAB with a D65 white. Target and measurement pass through the same decode, so the fit does not correct the decode's reference-film assumption. The decode puts the model's own greys off neutral away from mid-grey.",
    "Held-out scores are conditional on the Neutral 5 anchor and the model; they do not show that the correction transfers to other frames.",
)
XT_CAVEATS = (
    "Density Crosstalk ADX16 is experimental and unpublished. Its slopes and its off-diagonal sliders are checked in the engine's model only.",
    "The model has no interimage effect. On the C-41 Gold 200 frame the full matrix lowered dE2000 mainly by flattening the film's saturation toward the model's; read a matrix stage's gain against the slope and trim stages before using it.",
)
ECN2_FOOTNOTE = ("Held-out: each usable patch except Neutral 5 is withheld and every stage refitted on the remaining patches, starting from the defaults and the same fold's earlier stages only; Neutral 5 anchors the target and is never held out. The stage fitted on the greys only (S1) does not refit for a colour patch: colour patches are out-of-fit and score their ordinary dE. Scores are conditional on the N5 anchor and the model.")
ECN2_SAME_MASTER = ("Target and measurement pass through the same Exposure, Grey Lift and Locus Stock, with the stock's grey trims when Locus Stock is set; the fit then holds only for those settings.")
ECN2_SCOPE = ("Trim R/G/B were estimated on one frame as a frame model match: they make this frame resemble the model through the chain. They hold this frame's light colour, the rig and any constant processing offset, and they are tied to the current Exposure, Grey Lift and Locus Stock. With Locus Stock set they are offsets from its grey trims; with Locus Stock Off they are the whole trim. They serve as the once-per-stock-and-rig trims of Printer Lights ADX16.dctl only when the frame shows the chart under the stock's balance light at normal exposure; check them on a second frame before reusing them across rolls.")
ECN2_N5_NOTE = ("Neutral 5 neutral trims (diagnostic): the Trim R and Trim B that make this frame's Neutral 5 decode with equal AP0 channels, with Trim G at 0, and the a* and b* the entered (rounded) values give. Brightness stays with Exposure; a change of Exposure, Grey Lift or Locus Stock needs a new solve. They answer the Printer Lights instruction to dial the sliders on a known neutral at normal exposure, and serve as stock-and-rig trims only for a frame under the stock's balance light at normal exposure, checked on a second frame. The fit above matches the model. At normal exposure, Exposure 0, Grey Lift Off and Locus Stock set, the model's own Neutral 5 decodes within 0.26 of neutral in a* and b* on the camera builds checked, and within 1.35 with Grey Lift on ACES 2, where the decode itself leaves a small cast.")
ECN2_PREVIEW_NOTE = ("Previews decode ADX16 to ACES and map ACES2065-1 to Display P3 with a plain Reinhard curve. They are not the ACES Output Transform and serve only to check the windows and the direction of the correction.")
ECN2_ROLL_TEXT = ("Illustration only; the tool makes no per-frame decision. "
                  "The after render applies the recommended Trim R/G/B with the run's Exposure, Grey Lift and Locus Stock.")


# ---------------- Printer Lights ADX16.dctl parsing ----------------
_LEGEND = re.compile(r"^//\s+(\d+)\s+Vision3 (\S+)\s+"
                     r"grey trims R/G/B ([+-]\d+\.\d+)/([+-]\d+\.\d+)/([+-]\d+\.\d+) D\s*$", re.M)
_NUMF = r"(-?\d+\.\d+(?:e[+-]\d+)?)f"
_GREY = re.compile(r"(?:else )?if \(stock == (LS_VISION3_\w+)\) \{ br = " + _NUMF + "; bg = " + _NUMF + "; bb = " + _NUMF + "; \\}")
_LIFT = re.compile(r"if \(stock == (LS_VISION3_\w+) && greylift == (GL_\w+)\) gl = " + _NUMF + ";")
_TABLES = {}


def parse_printer_lights(path=PL_DCTL):
    """{stock key: dict(grey (3,), series, lift {menu identifier: stops}, id)} from Printer Lights ADX16.dctl.

    Grey trims come from the `br/bg/bb` lines and are cross-checked against the legend comment within 6e-5; the neutral
    series come from the comment lines the generator holds equal to its tables. Raises ValueError on a mismatch or a missing stock."""
    key = str(path)
    if key in _TABLES:
        return _TABLES[key]
    text = Path(path).read_text()
    series = pl.read_series(text)
    lifts = {}
    for ident, which, v in _LIFT.findall(text):
        lifts.setdefault(ident, {})[which] = float(v)
    greys = {m.group(1): np.array([float(m.group(2)), float(m.group(3)), float(m.group(4))]) for m in _GREY.finditer(text)}
    legend = {m.group(2): m.groups() for m in _LEGEND.finditer(text)}
    out = {}
    for k in v3.STOCKS:
        if k not in legend:
            raise ValueError("%s: stock %s absent from the legend comment" % (Path(path).name, k))
        _, _, lr, lg, lb = legend[k]
        ident = "LS_VISION3_" + k.upper()
        if ident not in series or any(q is None or len(q) < 4 for q in series[ident]):
            raise ValueError("%s: no neutral series lines for %s" % (k, ident))
        if sorted(lifts.get(ident, {})) != sorted(q[0] for q in pl.GREY_LIFTS if q[2]):
            raise ValueError("%s: grey lift lines missing for %s" % (k, ident))
        if ident not in greys:
            raise ValueError("%s: no grey trim line for %s" % (k, ident))
        gt = greys[ident]
        if np.abs(gt - np.array([float(lr), float(lg), float(lb)])).max() > LEGEND_TOL:
            raise ValueError("%s: grey trims %s differ from legend %s/%s/%s" % (k, gt.tolist(), lr, lg, lb))
        out[k] = dict(grey=gt, id=ident, series=series[ident], lift=dict(lifts[ident], GL_OFF=0.0))
    _TABLES[key] = out
    return out


# ---------------- Density Crosstalk ADX16.dctl parsing and emulation ----------------
_XT_LEGEND = re.compile(r"^//\s+(\d+)\s+Vision3 (\S+)\s+pivot APD R/G/B (-?\d+\.\d+)/(-?\d+\.\d+)/(-?\d+\.\d+) D; "
                        r"neutral direction R/G/B (-?\d+\.\d+)/1/(-?\d+\.\d+); Sn off-diagonals m01 m02 m10 m12 m20 m21 = "
                        r"((?:-?\d+\.\d+ ){5}-?\d+\.\d+), cond2 (\d+\.\d+)\s*$", re.M)
_XT_BLOCK = re.compile(r"(?:else )?if \(stock == (XS_VISION3_\w+)\)\s*\{(.*?)\n    \}", re.S)
_XT_TABLES = {}


def parse_crosstalk(path=XT_DCTL):
    """{stock key: dict(P (3,), t (3,), Sn (3, 3), N (3, 3), id)} from the stock blocks of Density Crosstalk ADX16.dctl.

    Asserts |Sn N - I| < 1e-6 and checks every stock against the legend comment (pivot, neutral direction, Sn
    off-diagonals) to the legend's printed rounding. Raises ValueError on a mismatch or a missing stock."""
    key = str(path)
    if key in _XT_TABLES:
        return _XT_TABLES[key]
    text = Path(path).read_text()
    legend = {m.group(2): m.groups() for m in _XT_LEGEND.finditer(text)}
    blocks = {m.group(1): m.group(2) for m in _XT_BLOCK.finditer(text)}
    out = {}
    for k in v3.STOCKS:
        ident = "XS_VISION3_" + k.upper()
        if k not in legend:
            raise ValueError("%s: stock %s absent from the legend comment" % (Path(path).name, k))
        if ident not in blocks:
            raise ValueError("%s: no block for %s" % (Path(path).name, ident))
        v = {n: float(x) for n, x in re.findall(r"\b([pmnt]\w+) = " + _NUMF, blocks[ident])}
        need = ["pR", "pG", "pB", "tR", "tB", "m01", "m02", "m10", "m12", "m20", "m21"] + ["n%d%d" % (i, j) for i in range(3) for j in range(3)]
        if any(n not in v for n in need):
            raise ValueError("%s: block %s is incomplete" % (Path(path).name, ident))
        P = np.array([v["pR"], v["pG"], v["pB"]])
        t = np.array([v["tR"], 1.0, v["tB"]])
        Sn = np.array([[1, v["m01"], v["m02"]], [v["m10"], 1, v["m12"]], [v["m20"], v["m21"], 1]])
        N = np.array([[v["n%d%d" % (i, j)] for j in range(3)] for i in range(3)])
        err = np.abs(Sn @ N - np.eye(3)).max()
        if err >= 1e-6:
            raise ValueError("%s: Sn N differs from I by %.3g" % (ident, err))
        g = legend[k]
        lp = np.array([float(x) for x in g[2:5]]); lt = np.array([float(g[5]), 1.0, float(g[6])])
        lm = np.array([float(x) for x in g[7].split()])
        pm = np.array([Sn[0, 1], Sn[0, 2], Sn[1, 0], Sn[1, 2], Sn[2, 0], Sn[2, 1]])
        for nm, a, b in (("pivot", P, lp), ("neutral direction", t, lt), ("Sn off-diagonals", pm, lm)):
            if np.abs(a - b).max() > LEGEND_TOL:
                raise ValueError("%s: %s %s differs from legend %s" % (k, nm, a.tolist(), b.tolist()))
        out[k] = dict(P=P, t=t, Sn=Sn, N=N, id=ident)
    _XT_TABLES[key] = out
    return out


def c_of(v):
    """The nine sliders of a values dict as C (3, 3), row = output, column = input."""
    return np.array([[v["cRR"], v["cRG"], v["cRB"]], [v["cGR"], v["cGG"], v["cGB"]], [v["cBR"], v["cBG"], v["cBB"]]], float)


def xt_transform(cv, C, layer, xp, hold=False):
    """Density Crosstalk ADX16.dctl in numpy: CV (n, 3) -> CV, C (3, 3) or (n, 3, 3), layer True = Layer Basis on.

    APD += (M - I)(APD - P) with M = Sn C Sn^-1 (layer) or C, and with hold the diagonal shifted so that M t = t. Rows with
    all nine sliders at their defaults return the input unchanged, as the DCTL does. The inverse of Sn is taken from the
    parsed Sn in float64 (the DCTL's own literals agree to 1e-7), so that C at the defaults and C one step away agree to
    rounding: the fit's finite-difference Jacobian needs that continuity."""
    cv = np.atleast_2d(np.asarray(cv, float))
    n = len(cv)
    C = np.broadcast_to(np.asarray(C, float), (n, 3, 3))
    ident = np.all(C == np.eye(3), axis=(1, 2))
    M = xp["Sn"] @ C @ np.linalg.inv(xp["Sn"]) if layer else C.copy()
    if hold:
        t = xp["t"]
        d = (t[None, :] - np.einsum("nij,j->ni", M, t)) / t[None, :]
        M = M.copy()
        for i in range(3):
            M[:, i, i] += d[:, i]
    u = pl.unenc(cv) - xp["P"]
    out = cv + (np.einsum("nij,nj->ni", M, u) - u) * pl.SCALE
    out[ident] = cv[ident]
    return out


def uv_weight(stock, light_name, spd_wl):
    """{layer: share of the layer's flat-reflector exposure below cp.WL[0]} under the light (traced sensitivity x SPD),
    or None for a layer with no traced sample below cp.WL[0] (untraced there).

    The SPD below cp.WL[0] comes from the CIE table for a named illuminant, the Planck law for P<CCT> and the CIE daylight
    model for D<CCT>; the in-grid part uses the light as the run uses it."""
    import json
    d = json.load(open(ROOT / "data" / "films" / ("Vision3_%s_spectral_sensitivity.json" % stock)))
    w = np.array(d["wavelength_nm"], float)
    ge = np.arange(300.0, cp.WL[0] + 1)                 # extension through the first in-grid wavelength
    if light_name in colour.SDS_ILLUMINANTS:
        sd = colour.SDS_ILLUMINANTS[light_name]
        ext = np.interp(ge, sd.wavelengths, sd.values, left=0.0)
    elif light_name.startswith("P"):
        cct = float(light_name[1:])
        ext = colour.sd_blackbody(cct, colour.SpectralShape(300, cp.WL[0], 1)).values
    elif light_name.startswith("D"):
        xy = colour.temperature.CCT_to_xy_CIE_D(float(light_name[1:]) * 1.4388 / 1.4380)
        sd = colour.sd_CIE_illuminant_D_series(xy)
        ext = np.interp(ge, sd.wavelengths, sd.values, left=0.0)
    else:
        return {}
    # normalise the extension to the run's SPD at the same wavelength (cp.WL[0]); sum only below it
    g = ge[:-1]
    lo = ext[:-1] * (spd_wl[0] / ext[-1] if ext[-1] > 0 else 1.0)
    out = {}
    for layer in ("cyan", "magenta", "yellow"):
        v = np.array([np.nan if x is None else 10.0 ** x for x in d["log_sensitivity"][layer]])
        m = np.isfinite(v)
        if not (w[m] < cp.WL[0]).any():
            out[layer] = None
            continue
        s_lo = np.interp(g, w[m], v[m], left=0.0, right=0.0) * (g >= w[m].min())
        s_in = np.interp(cp.WL, w[m], v[m], left=0.0, right=0.0)
        a, b = float((s_lo * lo).sum()), float((s_in * spd_wl).sum())
        out[layer] = a / (a + b) if a + b > 0 else 0.0
    return out


def cube_sensor(path):
    """Sensor named by the `# sensor:` header line of an ADX16 cube."""
    for line in open(path):
        if not line.startswith("#"):
            break
        m = re.match(r"#\s*sensor:\s*(.+?)\s*$", line)
        if m:
            return m.group(1)
    cc.fail("%s carries no '# sensor:' header line" % Path(path).name)


def cube_path(sensor):
    return ROOT / "builds" / sensor / CUBE_REL


SENSOR_DIRS = (ROOT / "data" / "cameras", ROOT / "data" / "sensors")


def sensor_arg(value):
    """Path for v3.resolve_sensor: a bare sensor name resolves in data/cameras, then data/sensors; "none" and explicit
    paths pass through."""
    if value == "none" or "/" in value or "\\" in value:
        return value
    name = value if value.endswith(".json") else value + "_ssf.json"
    for d in SENSOR_DIRS:
        p = d / name
        if p.exists():
            return str(p)
    return value


def load_cube(path):
    n = int([l for l in open(path) if l.startswith("LUT_3D_SIZE")][0].split()[1])
    return read_cube(path, n)


# ---------------- route object ----------------
class Ecn2Route:
    """Cube, parsed controls, the stock's neutral series and grey trims, and the Printer Lights Exposure (the ECN-2 route object).

    crosstalk=True adds the EXPERIMENTAL Density Crosstalk ADX16 node between the cube and Printer Lights: stages S3..S8,
    nine more fitted controls and Layer Basis (see the module docstring). With crosstalk False nothing below differs from the
    route without the option."""
    route = "ecn2"
    route_label = "ECN-2 ADX16"
    stages = STAGES_ECN2
    params = PARAMS_ECN2
    has_basis = False
    extra_keys = ("rms_density",)
    CAVEATS, FOOTNOTE, SAME_MASTER, SCOPE, ROLL_TEXT = ECN2_CAVEATS, ECN2_FOOTNOTE, ECN2_SAME_MASTER, ECN2_SCOPE, ECN2_ROLL_TEXT
    chart_note = ECN2_PREVIEW_NOTE

    def __init__(self, stock, sensor, exposure=None, locus=True, crosstalk=False, grey_lift=None):
        if stock not in v3.STOCKS:
            cc.fail("stock %r is not a key of v3_scene_engine.STOCKS" % stock)
        self.stock, self.sensor = stock, sensor
        self.crosstalk = bool(crosstalk)
        self.display_name = v3.STOCKS[stock]["display_name"]
        self.cube_path = cube_path(sensor)
        for p in (self.cube_path, PL_DCTL):
            if not Path(p).is_file():
                cc.fail("file not found: %s" % p)
        self.ctl = cc.parse_controls(PL_DCTL)
        self.pl_names = tuple(self.ctl)
        self.stock_id = "LS_VISION3_" + stock.upper()
        if self.stock_id not in self.ctl["stock"]["ids"]:
            cc.fail("Locus Stock %s absent from %s" % (self.stock_id, PL_DCTL.name))
        self.exposure = float(self.ctl["exposure"]["default"] if exposure is None else exposure)   # None: the node's default
        lo, hi = self.ctl["exposure"]["min"], self.ctl["exposure"]["max"]
        if not lo <= self.exposure <= hi:
            cc.fail("--exposure %g lies outside the Exposure range %g..%g stops" % (self.exposure, lo, hi))
        step = self.ctl["exposure"]["step"]
        if abs(round(self.exposure / step) * step - self.exposure) > 1e-9:
            cc.fail("--exposure %g is not a multiple of the slider step %g" % (self.exposure, step))
        self.locus = bool(locus)
        ids = self.ctl["greylift"]["ids"]
        self.grey_lift = ids[int(self.ctl["greylift"]["default"])] if grey_lift is None else grey_lift      # None: the node's default
        if self.grey_lift not in ids:
            cc.fail("Grey Lift %s absent from %s" % (self.grey_lift, PL_DCTL.name))
        try:
            tab = parse_printer_lights()[stock]
        except ValueError as e:
            cc.fail("Printer Lights ADX16.dctl: %s" % e)
        self.grey = np.array(tab["grey"], float) if self.locus else np.zeros(3)
        self.lift = tab["lift"][self.grey_lift] if self.locus else 0.0
        self.stock_tab = dict(grey=self.grey, series=tab["series"]) if self.locus else None
        self.sensor_value = cube_sensor(self.cube_path)
        self.sensor_path, self.sensor_label = v3.resolve_sensor(sensor_arg(
            "none" if self.sensor_value.startswith("none") else self.sensor_value))
        self.cube = load_cube(self.cube_path)
        if self.crosstalk:
            require_crosstalk()
            self.xt = cc.parse_controls(XT_DCTL)
            for n in DIAG + OFFD + ("hold", "layer", "stock"):
                if n not in self.xt:
                    cc.fail("control %s absent from %s" % (n, XT_DCTL.name))
            self.xt_id = "XS_VISION3_" + stock.upper()
            if self.xt_id not in self.xt["stock"]["ids"]:
                cc.fail("Stock %s absent from %s" % (self.xt_id, XT_DCTL.name))
            try:
                self.xp = parse_crosstalk()[stock]
            except ValueError as e:
                cc.fail("Density Crosstalk ADX16.dctl: %s" % e)
            # the nine sliders join the Printer Lights controls; the node's hold, layer and stock stay in self.xt
            self.ctl = {**self.ctl, **{n: self.xt[n] for n in DIAG + OFFD}}
            self.stages, self.params, self.has_basis = STAGES_XT, PARAMS_XT, True
            self.CAVEATS = ECN2_CAVEATS + XT_CAVEATS
        self.defaults = {n: self.ctl[n]["default"] for n in self.params}

    # ---- controls ----
    def bound(self, n):
        c = self.ctl[n]
        return c["min"], c["max"], c["step"]

    def bracket_limit(self, n):
        """Largest light-scenario spread of control n before BRACKET_SPREAD: 0.02, in D for the trims and in slider units for the crosstalk sliders (as on the C-41 route)."""
        return cc.BRACKET_SPREAD_MAX

    def round_value(self, n, v):
        lo, hi, step = self.bound(n)
        return round(float(min(max(round(v / step) * step, lo), hi)), 6)

    def menu_label(self, name, ident):
        c = self.ctl[name]
        return c["labels"][c["ids"].index(ident)]

    def menu_index(self, name, ident):
        return self.ctl[name]["ids"].index(ident)

    def locus_label(self):
        return self.menu_label("stock", self.stock_id) if self.locus else self.ctl["stock"]["labels"][0]

    def basis_label(self, basis):
        if not self.crosstalk:
            return "-"
        return "Layer Basis on" if basis == "stock" else "Layer Basis off"

    def basis_fields(self, st):
        return dict(basis_label=self.basis_label(st["basis"])) if self.crosstalk else {}

    def xt_label(self, n):
        return self.xt[n]["label"]

    def xt_fval(self, n, v):
        return cc.fval(types.SimpleNamespace(ctl=self.xt), n, v)

    # ---- chain ----
    def chain_cv(self, cv, trims, xt=None):
        """CV (n, 3) through Printer Lights ADX16.dctl at the run's Exposure, Grey Lift and Locus Stock; trims (3,) or (n, 3) are the user's.

        xt = (C, basis) puts Density Crosstalk ADX16 (Hold Neutral off) in front: C (3, 3) or (n, 3, 3), basis "off" or
        "stock". None leaves the crosstalk at its defaults, a no-op."""
        cv = np.atleast_2d(np.asarray(cv, float))
        if self.crosstalk and xt is not None:
            cv = xt_transform(cv, xt[0], xt[1] == "stock", self.xp)
        return pl.node(cv, self.stock_tab, trims, 0.0, self.exposure + self.lift)

    def xt_arg(self, vals, basis):
        """The xt argument of chain_cv for a values dict and a stage basis; None without crosstalk."""
        return (c_of(vals), basis) if self.crosstalk else None

    @staticmethod
    def trims_of(v):
        return np.array([v["trimR"], v["trimG"], v["trimB"]], float)

    @staticmethod
    def lab_of(cv):
        return pl.lab(cv)

    def target_cv(self, T):
        """Target CV through the node (user trims zero); NaN rows stay NaN."""
        T = np.atleast_2d(np.asarray(T, float))
        out = np.full(T.shape, np.nan)
        ok = np.isfinite(T).all(1)
        if ok.any():
            out[ok] = self.chain_cv(T[ok], np.zeros(3))
        return out

    # ---- route interface ----
    def uncorrected(self):
        return self

    def stage_desc(self, st):
        return st["text"]

    def stage_de(self, K, tlab, vals, basis, idx=None):
        idx = np.arange(len(K)) if idx is None else np.asarray(idx)
        return cc.de2000(pl.lab(self.chain_cv(K[idx], self.trims_of(vals), self.xt_arg(vals, basis))), tlab[idx])

    def batch_residuals(self, K, tlab_rows, P, names, basis):
        """dE2000 of m trim sets in one vectorised render: P (m, len(names)) -> (m, rows)."""
        P = np.atleast_2d(np.asarray(P, float))
        K = np.asarray(K, float)
        m, n = len(P), len(K)
        col = {q: i for i, q in enumerate(self.params)}
        V = np.tile([self.defaults[q] for q in self.params], (m, 1))
        for j, nm in enumerate(names):
            V[:, col[nm]] = P[:, j]
        trims = np.repeat(V[:, [col[q] for q in PARAMS_ECN2]], n, axis=0)
        xt = None
        if self.crosstalk:
            C = np.stack([V[:, [col[x] for x in row]] for row in (("cRR", "cRG", "cRB"), ("cGR", "cGG", "cGB"), ("cBR", "cBG", "cBB"))], 1)
            xt = (np.repeat(C, n, axis=0), basis)
        out = self.chain_cv(np.tile(K, (m, 1)), trims, xt)
        return cc.de2000(pl.lab(out), np.tile(np.asarray(tlab_rows, float), (m, 1))).reshape(m, n)

    def measure(self, D):
        """(input kin clipped (24, 3), CV (24, 3), clipped flag (24,)); NaN rows stay NaN."""
        kin = np.clip(D / cc.DMAX, 0.0, 1.0)
        ok = np.isfinite(kin).all(1)
        X = np.full((24, 3), np.nan)
        if ok.any():
            X[ok] = tetralerp_unit(self.cube, kin[ok])
        raw = D / cc.DMAX
        clipped = ok & ((raw <= 0) | (raw >= 1)).any(1)
        return kin, X, clipped

    def orientation_check(self, X):
        g = pl.unenc(np.asarray(X)[18:24])[:, 1]
        if not np.isfinite(g).all() or not np.all(np.diff(g) < 0):
            cc.fail("corners in the wrong order: green APD of patches 19..24 is %s, not strictly decreasing"
                    % np.round(g, 3).tolist())

    def n5_anchor(self, X):
        return float(pl.unenc(X[N5])[1])

    def preview_header(self):
        return "patch              scan D (R G B)          APD (R G B)             flags"

    def preview_row(self, p, D, X, flags):
        return "%2d %-13s %6.3f %6.3f %6.3f   %6.3f %6.3f %6.3f   %s" % ((p + 1, cc.NAMES[p]) + tuple(D) + tuple(pl.unenc(X)) + (" ".join(flags),))

    def make_model(self):
        return Ecn2Model(self)

    def target_flags(self, model, case, spds, T0, s0):
        r, light, cut = case
        self._uv = uv_weight(self.stock, light, spds[light])
        reasons = model.reasons(cc.ref_spectra(r), spds[light], cut, s0)
        det = dict(OUTSIDE_SUPPORT="a layer's log exposure lies outside the sheet's support in the central case",
                   OUTSIDE_CUBE="the model's scanner density leaves the cube domain in the central case",
                   NEGATIVE_AMOUNT="the model needs a negative dye amount in a layer at this exposure (signed toe amounts); no target")
        return [(p, reasons[p], det[reasons[p]]) for p in range(24) if reasons[p]]

    def alternatives(self, model, case, spds, T0):
        """[dict(group, name, tlab)] (or dict(group, name, error)): the central target under each alternative treatment of
        sensitivity below the traced support or outside the grid.

        Groups: "short-wave tail" (a layer whose traced support starts above 380 nm, filled below its first sample with
        the fleet cap of the other three Vision3 stocks), "long-wave tail" (every layer whose support ends below 700 nm,
        filled above its last sample with the same cap), then "below 380 nm" (when cut <= 380 nm: each patch's
        reflectance below 380 nm is held at its own 380 nm value, the light below 380 nm follows cc.light_below_exposure
        as uv_weight does and the traced Vision3 sensitivity below 380 nm applies; with no traced sensitivity below 380 nm
        on any layer the group carries an error entry). Each alternative re-solves the exposure on the same measured
        Neutral 5 green APD."""
        r, light, cut = case
        R, S = cc.ref_spectra(r), spds[light]
        stem = "Vision3_" + self.stock
        refs = ["Vision3_%s" % k for k in v3.STOCKS if k != self.stock]
        specs, below_err = [], None
        for layer, (edge, fill, _) in cp.tail_fill(stem, "short", refs).items():
            sens = np.array(model.sens, float)
            band = cp.WL < edge
            sens[cp.LAYERS.index(layer), band] = fill[band]
            specs.append(("short-wave tail", "%s below %g nm" % (layer, edge), sens, None))
        long_tail = cp.tail_fill(stem, "long", refs)
        if long_tail:
            sens = np.array(model.sens, float)
            for layer, (edge, fill, _) in long_tail.items():
                band = cp.WL > edge
                sens[cp.LAYERS.index(layer), band] = fill[band]
            specs.append(("long-wave tail", "all layers above their last traced sample", sens, None))
        if cut <= cp.WL[0]:
            contrib = cc.light_below_exposure(light, S, [cp.traced_sensitivity(stem, l) for l in cp.LAYERS])
            group, name = "below 380 nm", "patch reflectance held at 380 nm"
            if contrib is None:
                below_err = dict(group=group, name=name, error="no traced sensitivity below 380 nm on this stock")
            else:
                specs.append((group, name, np.array(model.sens, float), R[:, :1] * contrib[None, :]))
        n5 = self.n5_anchor(T0)
        out, keep = [], model.sens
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
        if below_err is not None:
            out.append(below_err)
        return out

    def target_lab(self, T):
        lab = np.full((24, 3), np.nan)
        ok = np.isfinite(T).all(1)
        if ok.any():
            lab[ok] = pl.lab(self.target_cv(T[ok]))
        return lab

    def target_ref(self, T0):
        self._T0 = np.asarray(T0, float)
        return self.target_cv(T0)

    def stage_extras(self, Kfill, v, basis, usable, ref):
        d = (pl.unenc(self.chain_cv(Kfill, self.trims_of(v), self.xt_arg(v, basis))) - pl.unenc(ref))[usable]
        return dict(rms_density=float(np.sqrt((d ** 2).mean())))

    def target_outside(self, ref, usable):
        return None

    def recommended_flags(self, Kfill, rec, rec_stage, usable, flag_rows, flags_by_patch):
        # Locus fallback: with Locus Stock set and a move by Exposure and Grey Lift, the neutral series goes on straight beyond its end
        # knots (the DCTL's declared fallback); flag each usable patch with a channel whose input or destination leaves them
        if self.locus and self.exposure + self.lift != 0.0:
            Xm = Kfill
            if self.crosstalk:          # what enters Printer Lights is the crosstalk node's output
                Xm = xt_transform(np.asarray(Kfill, float), c_of(rec["values"]), rec_stage["basis"] == "stock", self.xp)
            ser = self.stock_tab["series"]
            lo, hi = np.array([k[0, 0] for k in ser]), np.array([k[-1, 0] for k in ser])
            for which, X in (("measurement", Xm), ("target", self._T0)):
                h = np.stack([pl.chords(v, k[:, 1], k[:, 0]) for v, k in zip(pl.unenc(X).T, ser)], -1)
                for p in np.flatnonzero(usable):
                    ends = [nm for nm, x in (("input", h[p]), ("destination", h[p] + self.exposure + self.lift)) if np.any((x < lo) | (x > hi))]
                    if ends:
                        flag_rows.append(dict(flag="LOCUS_FALLBACK", where="patch %d (%s)" % (p + 1, cc.NAMES[p]),
                                              detail="%s %s outside the neutral series, %g to %g stops from mid-grey; the series goes on straight"
                                              % (which, " and ".join(ends), lo.max(), hi.min())))
                        if "LOCUS_FALLBACK" not in flags_by_patch[p]:
                            flags_by_patch[p].append("LOCUS_FALLBACK")
        # Neutral 5 diagnostics: decoded a*, b* of the measured N5 before and after the recommended trims, and the R/B
        # trims (G at 0) that make it decode with equal AP0 channels
        x = np.asarray(Kfill[N5:N5 + 1], float)
        xt = self.xt_arg(rec["values"], rec_stage["basis"])       # the N5 trims solve holds the recommended crosstalk fixed
        lab0 = pl.lab(self.chain_cv(x, np.zeros(3)))[0]
        labr = pl.lab(self.chain_cv(x, self.trims_of(rec["values"]), xt))[0]

        def resid(tb):
            a = av.adx16_to_aces(self.chain_cv(x, np.array([tb[0], 0.0, tb[1]]), xt))[0]
            return [a[0] - a[1], a[2] - a[1]]
        # start at the densities that give the three channels equal code values: from 0, a large error can end on a false root
        c0 = self.chain_cv(x, np.zeros(3), xt)[0]
        sol = least_squares(resid, [(c0[1] - c0[0]) / pl.SCALE[0], (c0[1] - c0[2]) / pl.SCALE[2]], xtol=1e-14, ftol=1e-14, gtol=1e-14)
        nt = np.array([sol.x[0], 0.0, sol.x[1]])
        lo, hi = self.ctl["trimR"]["min"], self.ctl["trimR"]["max"]
        ent = dict(trimR=self.round_value("trimR", nt[0]), trimG=0.0, trimB=self.round_value("trimB", nt[2]))
        labn = pl.lab(self.chain_cv(x, self.trims_of(ent), xt))[0]      # what the enterable (rounded, clipped) values give
        self._diag = dict(n5_lab_ab_s0=lab0[1:], n5_lab_ab_recommended=labr[1:], n5_neutral_trims=ent,
                          n5_neutral_trims_continuous=nt[[0, 2]], n5_neutral_solve_converged=bool(sol.success and np.max(np.abs(sol.fun)) < 1e-9),
                          n5_neutral_trims_in_range=bool(np.all((nt >= lo) & (nt <= hi))), n5_lab_ab_neutral_trims=labn[1:])

    def compiled_check(self, X, vals, basis):
        """Max |dAPD| (D) between the compiled DCTL and the Python emulation on X (CV); None when cc is missing."""
        if shutil.which("cc") is None:
            return None
        Xin = X
        with tempfile.TemporaryDirectory() as tmp:
            dc = cc.CompiledDctl(PL_DCTL, cc.parse_controls(PL_DCTL), tmp)
            vv = dict(trimR=vals["trimR"], trimG=vals["trimG"], trimB=vals["trimB"], exposure=self.exposure,
                      stock=self.menu_index("stock", self.stock_id) if self.locus else 0, shadows=0.0,
                      greylift=self.menu_index("greylift", self.grey_lift))
            if self.crosstalk:
                xc = cc.CompiledDctl(XT_DCTL, self.xt, tmp)
                X = xc.run(self.xt_values(vals, basis), X)
            got = dc.run(vv, X)
        return float(np.abs(pl.unenc(got) - pl.unenc(self.chain_cv(Xin, self.trims_of(vals), self.xt_arg(vals, basis)))).max())

    def xt_values(self, vals, basis):
        """Control name -> value of Density Crosstalk ADX16.dctl for the compiled harness (Hold Neutral off)."""
        v = {n: vals[n] for n in DIAG + OFFD}
        v.update(hold=0, layer=1 if basis == "stock" else 0, stock=self.xt["stock"]["ids"].index(self.xt_id))
        return v

    def cc_fail_text(self, dk):
        both = "Density Crosstalk ADX16.dctl and Printer Lights ADX16.dctl" if self.crosstalk else "DCTL"
        return "FAIL: max |dD| %.3g D exceeds %.0e D between the compiled %s and the Python emulation." % (dk, cc.COMPILED_TOL, both)

    def cc_pass_text(self, dk, n):
        if self.crosstalk:
            return ("PASS: max |dD| %.3g D (limit %.0e D) over %d usable patches through the compiled Density Crosstalk ADX16.dctl "
                    "and Printer Lights ADX16.dctl." % (dk, cc.COMPILED_TOL, n))
        return "PASS: max |dD| %.3g D (limit %.0e D) over %d usable patches through the compiled Printer Lights ADX16.dctl." % (dk, cc.COMPILED_TOL, n)

    def preview_rgb(self, cv):
        """CV (n, 3) -> 8-bit sRGB-encoded Display P3: ADX16 decode, Reinhard, no tone mapping beyond it."""
        xyz = av.aces_to_xyz_d65(av.adx16_to_aces(cv))
        x = np.maximum(xyz @ colour.RGB_COLOURSPACES["Display P3"].matrix_XYZ_to_RGB.T, 0.0)
        y = np.clip(x * (1.0 + x / 16.0) / (1.0 + x), 0.0, 1.0)
        e = np.where(y <= 0.0031308, 12.92 * y, 1.055 * np.power(y, 1 / 2.4) - 0.055)
        return np.round(np.clip(e, 0.0, 1.0) * 255).astype(np.uint8)

    def render(self, px, trims, xt=None):
        h, w = px.shape[:2]
        flat = np.asarray(px, np.float64).reshape(-1, 3)
        out = np.empty(flat.shape, np.uint8)
        for a in range(0, len(flat), 200000):
            v = np.maximum(flat[a:a + 200000], 1e-6)
            kin = np.clip(-np.log10(v) / cc.DMAX, 0.0, 1.0)
            out[a:a + 200000] = self.preview_rgb(self.chain_cv(tetralerp_unit(self.cube, kin), trims, xt))
        return out.reshape(h, w, 3)

    def render_before(self, px):
        return self.render(px, np.zeros(3))

    def render_after(self, px, vals, basis):
        return self.render(px, self.trims_of(vals), self.xt_arg(vals, basis))

    def settings(self, rec_stage, rec_vals):
        vals = dict(trimR=rec_vals["trimR"], trimG=rec_vals["trimG"], trimB=rec_vals["trimB"], exposure=self.exposure,
                    stock=self.menu_index("stock", self.stock_id) if self.locus else 0, shadows=0.0,
                      greylift=self.menu_index("greylift", self.grey_lift))
        out = dict(printer_lights={self.ctl[n]["label"]: cc.fval(self, n, vals[n]) for n in self.pl_names})
        if self.crosstalk:
            xv = self.xt_values(rec_vals, rec_stage["basis"])
            out["density_crosstalk"] = {self.xt_label(n): self.xt_fval(n, xv[n]) for n in self.xt}
        return out

    def patch_columns(self, Kfill, K, T0, rec_vals, basis, Tm0):
        Kc = self.chain_cv(Kfill, self.trims_of(rec_vals), self.xt_arg(rec_vals, basis))
        meas, tgt, tm, cor = pl.unenc(K), pl.unenc(T0), pl.unenc(Tm0), pl.unenc(Kc)
        return dict(measured_APD=meas, target_APD=tgt, target_node_APD=tm, corrected_APD=cor, residual_D=cor - tm)

    def inputs_record(self, a, roll, chart, jobs, corners):
        d = dict(roll_dir=str(roll), chart_file=str(chart), route="ecn2", stock=a.stock, stock_name=self.display_name,
                 sensor=a.sensor, corners=corners, window=a.window, exclude=a.exclude, light=a.light,
                 exposure=self.exposure, grey_lift=self.menu_label("greylift", self.grey_lift), locus=self.locus, jobs=jobs, batch_jacobian=cc.BATCH_JAC)
        if self.crosstalk:
            d.update(crosstalk=True, crosstalk_node=XT_NODE, crosstalk_chain=XT_CHAIN,
                     crosstalk_stock=self.menu_label_xt(), hold_neutral=False,
                     crosstalk_pivot_apd=self.xp["P"].tolist(), crosstalk_neutral_direction=self.xp["t"].tolist(),
                     crosstalk_sn=self.xp["Sn"].tolist(), layer_basis="per stage: on for S4, S6, S8; off otherwise")
        return d

    def menu_label_xt(self):
        c = self.xt["stock"]
        return c["labels"][c["ids"].index(self.xt_id)]

    def files(self):
        d = dict(adx16_cube=self.cube_path, printer_lights_dctl=PL_DCTL)
        if self.crosstalk:
            d["density_crosstalk_adx16_dctl"] = XT_DCTL
        return d

    def extra_json(self, s0, model):
        d = dict(n5_exposure_stops=float((s0 - model.e.logH_mid) / np.log10(2.0)), uv_omitted_weight=self._uv)
        d.update(getattr(self, "_diag", {}))
        return d

    # ---- report fragments ----
    def title_stock(self, i):
        return self.display_name

    def inputs_rows(self, R):
        i = R["inputs"]
        return [("Route", self.route_label), ("Roll", i["roll_dir"]), ("Chart frame", i["chart_file"]), ("Stock", self.display_name),
                ("Sensor", i["sensor"]), ("Light set", "%s, central %s" % (R["light"]["label"], R["light"]["central"])),
                ("Printer Lights settings held", "Exposure %s, Grey Lift %s, Locus Stock %s" % (cc.f2(i["exposure"], 2), i["grey_lift"], self.locus_label())),
                ] + ([(XT_NODE, "Stock %s, Hold Neutral Off, Layer Basis per stage; chain %s" % (i["crosstalk_stock"], XT_CHAIN))]
                     if i.get("crosstalk") else []) + [
                ("N5 exposure relative to the model's mid-grey (stops)", cc.f2(R["extra"]["n5_exposure_stops"], 2)),
                ("Layer exposure below 380 nm left out (central light, flat reflector)",
                 ", ".join("%s %s" % (k, "untraced" if v is None else "%.2f%%" % (100 * v))
                           for k, v in R["extra"]["uv_omitted_weight"].items()))]

    def rec_line(self, rec):
        if self.crosstalk:
            return ("<p>Recommended stage: <b>%s</b> (%s; %s).</p>"
                    % (rec["name"], cc.html.escape(rec["text"]), cc.html.escape(rec["basis_label"])))
        return "<p>Recommended stage: <b>%s</b> (%s).</p>" % (rec["name"], cc.html.escape(rec["text"]))

    def settings_html(self, R):
        x = R["extra"]
        nt = x.get("n5_neutral_trims")
        xt = R["settings"].get("density_crosstalk")
        out = []
        if xt:
            out.append("<h3>%s: Density Crosstalk ADX16.dctl</h3>" % cc.html.escape(XT_NODE) + cc.table(["Control", "Value"], list(xt.items())))
        out.append("<h3>Printer Lights ADX16.dctl</h3>" + cc.table(["Control", "Value"], list(R["settings"]["printer_lights"].items())))
        if xt:
            out.append("<p>Resolve chain from the anchored EXR: Preshaper 3.3.dctl (linear to density over the 3.30 corridor), then "
                       "builds/%s/ecn2/Vision3 to ADX16.cube with tetrahedral interpolation, then Density Crosstalk ADX16.dctl "
                       "(experimental), then Printer Lights ADX16.dctl, then the ADX (16-bit) input transform into ACES (%s).</p>"
                       % (cc.html.escape(R["inputs"]["sensor"]), cc.html.escape(XT_CHAIN)))
        else:
            out.append("<p>Resolve chain from the anchored EXR: Preshaper 3.3.dctl (linear to density over the 3.30 corridor), then "
                       "builds/%s/ecn2/Vision3 to ADX16.cube with tetrahedral interpolation, then Printer Lights ADX16.dctl, then the "
                       "ADX (16-bit) input transform into ACES.</p>" % cc.html.escape(R["inputs"]["sensor"]))
        if nt:
            out.append("<h3>Neutral 5 neutral trims (diagnostic)</h3>" + cc.table(["Item", "Value"], [
                ("Trim R / G / B density", "%s / %s / %s%s" % (cc.f2(nt["trimR"], 3), cc.f2(nt["trimG"], 3), cc.f2(nt["trimB"], 3),
                                                             "" if x["n5_neutral_trims_in_range"] else " (outside the slider range)")),
                ("Neutral 5 a*, b* at S0", "%s, %s" % (cc.f2(x["n5_lab_ab_s0"][0]), cc.f2(x["n5_lab_ab_s0"][1]))),
                ("Neutral 5 a*, b* after the recommended trims", "%s, %s" % (cc.f2(x["n5_lab_ab_recommended"][0]), cc.f2(x["n5_lab_ab_recommended"][1]))),
                ("Neutral 5 a*, b* at these trims as entered", "%s, %s%s" % (cc.f2(x["n5_lab_ab_neutral_trims"][0]), cc.f2(x["n5_lab_ab_neutral_trims"][1]),
                                                                   "" if x["n5_neutral_solve_converged"] else " (solve did not converge)")),
                ("Conditions", "this frame's camera exposure, Exposure %s, Grey Lift %s, Locus Stock %s" % (cc.f2(R["inputs"]["exposure"], 2), R["inputs"]["grey_lift"], self.locus_label()))]))
            out.append("<p>%s</p>" % cc.html.escape(ECN2_N5_NOTE))
        return out

    def stage_headers(self):
        if self.crosstalk:
            return ["Stage", "Layer Basis", "Params", "Fit", "Mean dE", "Colours", "Greys", "Max (patch)", "RMS printing-density residual (D)",
                    "Mean " + cc.HELD_OUT, "Colours " + cc.HELD_OUT, "Greys " + cc.HELD_OUT]
        return ["Stage", "Params", "Fit", "Mean dE", "Colours", "Greys", "Max (patch)", "RMS printing-density residual (D)",
                "Mean " + cc.HELD_OUT, "Colours " + cc.HELD_OUT, "Greys " + cc.HELD_OUT]

    def stage_cells(self, s):
        a = s["in"]
        return ([s["basis_label"]] if self.crosstalk else []) + [s["n_params"], s["text"], cc.f2(a["mean"]), cc.f2(a["colours"]), cc.f2(a["greys"]),
                "%s (%s)" % (cc.f2(a["max"]), a["max_patch"]), cc.f2(s["rms_density"], 3),
                cc.f2(s["loo_mean"]), cc.f2(s["loo_colours"]), cc.f2(s["loo_greys"])]

    def stage_settings_rows(self, R):
        rows = [[cc.setup_label(self, n)] + [cc.fval(self, n, s["values"][n]) for s in R["stages"]] for n in self.params]
        if self.crosstalk:
            rows = [["Layer Basis"] + [s["basis_label"] for s in R["stages"]]] + rows
        return rows

    def patch_table(self, R):
        rec = R["recommended"]
        pr = []
        f3 = lambda v: " ".join(cc.f2(x, 3) for x in v)
        for p in R["patches"]:
            pr.append([p["number"], p["name"], f3(p["measured_APD"]), f3(p["target_APD"]), f3(p["target_node_APD"]), f3(p["corrected_APD"]),
                       f3(p["residual_D"]), cc.f2(p["de_s0"]), cc.f2(p["de_rec"]), cc.f2(p["de_loo"]), " ".join(p["flags"])])
        return (["#", "Patch", "Measured APD (R G B)", "Target APD (R G B)", "Target through the node APD (R G B)",
                 "Corrected APD (%s, R G B)" % rec["name"], "Residual D (corrected - target through the node)",
                 "dE before (S0)", "dE after (%s)" % rec["name"], "dE " + cc.HELD_OUT, "Flags"], pr)

    def print_settings(self, R):
        if R["settings"].get("density_crosstalk"):
            print("%s: Density Crosstalk ADX16.dctl" % XT_NODE)
            for k_, v in R["settings"]["density_crosstalk"].items():
                print("  %-22s %s" % (k_, v))
            print("Chain: %s" % XT_CHAIN)
        print("Printer Lights ADX16.dctl")
        for k_, v in R["settings"]["printer_lights"].items():
            print("  %-22s %s" % (k_, v))
        nt = R["extra"].get("n5_neutral_trims")
        if nt:
            ab = R["extra"]["n5_lab_ab_neutral_trims"]
            print("\nNeutral 5 neutral trims (diagnostic): Trim R %.3f, Trim G %.3f, Trim B %.3f -> N5 a* %.2f, b* %.2f%s"
                  % (nt["trimR"], nt["trimG"], nt["trimB"], ab[0], ab[1],
                     "" if R["extra"]["n5_neutral_trims_in_range"] else " (outside the slider range: nearest settings)"))

    def print_stages(self, stages_out, rec):
        if self.crosstalk:
            print("\nstage  basis           params  mean  colours  greys  max (patch)  rms D  held-out mean (given N5 anchor and model)  at limit")
            for s in stages_out:
                a_ = s["in"]
                print("%-5s %-14s %4d  %5.2f  %6.2f  %5.2f  %5.2f (%s)  %5.3f  %9.2f  %-16s%s" % (s["name"], s["basis_label"], s["n_params"], a_["mean"],
                      a_["colours"], a_["greys"], a_["max"], a_["max_patch"], s["rms_density"], s["loo_mean"], cc.at_limit_text(self, s),
                      cc.stage_mark(s, rec)))
            return
        print("\nstage  params  mean  colours  greys  max (patch)  rms D  held-out mean (given N5 anchor and model)  at limit")
        for s in stages_out:
            a_ = s["in"]
            print("%-5s %4d  %5.2f  %6.2f  %5.2f  %5.2f (%s)  %5.3f  %9.2f  %-16s%s" % (s["name"], s["n_params"], a_["mean"],
                  a_["colours"], a_["greys"], a_["max"], a_["max_patch"], s["rms_density"], s["loo_mean"], cc.at_limit_text(self, s),
                  cc.stage_mark(s, rec)))


# ---------------- model target ----------------
class Ecn2Model:
    """The Vision3 stock's scene engine with the cube's sensor: ADX16 code value of per-layer log exposure."""

    def __init__(self, route):
        self.route = route
        self.e = v3.V3SceneEngine(route.stock, route.sensor_path, route.sensor_label)
        self.sens = cp.layer_sens("Vision3_" + route.stock)
        tab = self.e.neutral_tab
        self.lo_l = np.array([float(tab[l][1][0]) for l in range(3)])
        self.hi_l = np.array([float(tab[l][1][-1]) for l in range(3)])
        self.lo, self.hi = float(self.lo_l.max()), float(self.hi_l.min())

    def scan(self, logH):
        """Per-layer log exposure (n, 3) -> normalised scanner density (n, 3)."""
        return self.e.L_to_scan_norm(10.0 ** (np.atleast_2d(logH) - self.e.logH_mid))

    def cv(self, scan):
        return tetralerp_unit(self.route.cube, np.clip(scan, 0.0, 1.0))

    def amounts(self, logH):
        """Per-layer dye amounts (n, 3) of the forward model at per-layer log exposure logH (DIR identity)."""
        logH = np.atleast_2d(logH)
        return np.stack([interp_lin(logH[:, l], self.e.neutral_tab[l][1], self.e.neutral_tab[l][0]) for l in range(3)], 1)

    def masks(self, L):
        """(inside the layer supports (n,), inside the cube domain (n,), scan (n, 3), non-negative amounts (n,))."""
        L = np.atleast_2d(L)
        sup = np.all((L >= self.lo_l) & (L <= self.hi_l), -1)
        sc = self.scan(L)
        return sup, np.all((sc >= 0.0) & (sc <= 1.0), -1), sc, np.all(self.amounts(L) >= 0.0, -1)

    def target(self, R, S, cut, n5_apd_g, extra=None):
        """(target CV (24, 3) with NaN outside support or cube, exposure s) for one case, or raise ValueError.

        extra (24, 3), optional: exposure added before the logarithm (light below the grid), see cp.deltas."""
        D = cp.deltas(R, self.sens, S, cut, extra=extra)
        f = lambda s: pl.unenc(self.cv(self.scan(np.full(3, s) + D[N5])))[0, 1] - n5_apd_g
        a, b = self.lo + 0.01, self.hi - 0.01
        if f(a) * f(b) > 0:
            raise ValueError("measured Neutral 5 green APD %.3f D lies outside the model's range %.3f..%.3f"
                             % (n5_apd_g, f(a) + n5_apd_g, f(b) + n5_apd_g))
        s = brentq(f, a, b)
        L = s + D
        sup, cub, sc, pos = self.masks(L)
        if not (sup[N5] and cub[N5] and pos[N5]):
            raise ValueError("the model's Neutral 5 at the solved exposure %.3f log10 is not admissible "
                             "(support %s, cube domain %s, non-negative amounts %s)" % (s, sup[N5], cub[N5], pos[N5]))
        T = self.cv(sc)
        T[~(sup & cub & pos)] = np.nan
        return T, float(s)

    def reasons(self, R, S, cut, s, extra=None):
        """Per patch: '' (target exists), 'OUTSIDE_SUPPORT' or 'OUTSIDE_CUBE' at exposure s."""
        L = s + cp.deltas(R, self.sens, S, cut, extra=extra)
        sup, cub, _, pos = self.masks(L)
        return ["" if sup[p] and cub[p] and pos[p] else
                ("OUTSIDE_SUPPORT" if not sup[p] else "OUTSIDE_CUBE" if not cub[p] else "NEGATIVE_AMOUNT") for p in range(24)]
