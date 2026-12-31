#!/usr/bin/env python3
"""C-41 -> RA-4 print emulation engine on two Kodak papers (Endura Premier,
Portra Endura).

Two Kodak papers, selected by --paper (KODAK_PAPERS), each vector-digitized
from its datasheet (Status A characteristic curves, spectral sensitivity,
spectral dye density):
  * endura_premier (default): ENDURA Premier, E-4070 (March 2013),
    data/papers/EnduraPremier_paper.json; cubes <Stock>_EnduraPremier_*.
  * portra_endura: PORTRA ENDURA, E-4021 (September 2008), the lower-contrast
    paper, data/papers/PortraEndura_paper.json; cubes <Stock>_PortraEndura_*.

This is the C-41 PRINT-EMULATION route, the sole C-41 delivery route. Its
input domain is the output of <Stock>_StatusM.cube -- normalized ISO Status M
density [0,1]^3 = OD/3.30 per channel, D-MIN EXCLUDED.  Instead of recovering a
scene, it prints the negative onto a Kodak paper by tricolor exposure (a
tungsten lamp through red, green and blue filters) and renders the reflected
print colorimetrically to a display space.

Per-node pipeline (input Dnorm in [0,1]^3, normalized Status M density, D-min
excluded):
  1. D_od = Dnorm * DMAX                              (base-relative image-dye Status M density)
  2. dye_neg = invert_statusm(D_od)                   (negative image-dye amounts >= 0)
  3. N(l) = dmin_spec(l) + sum_layer dye_neg * DYE_neg(l) ;  T_neg = 10^-N     (on CGRID)
  4. E_l = sum_l SENS_P_l(l) * L_enl(l) * T_neg(l) ;  logE_l = gray_axis_lock(log10(E_l))
  5. a_l = neutral-scale amount table_l(logE_l)     (per-LAYER dye amount, terminal-slope ext)
       The paper's three characteristic curves are Status A INTEGRAL densities of
       one neutral series, so the red curve carries magenta's and yellow's red
       absorption at their neutral-series amounts. They are converted once, on that
       series, into per-layer amount-versus-logE tables by the Status A inversion;
       each layer is then looked up on its own exposure. Reading each channel's
       curve at its layer's exposure and inverting the mismatched triplet would
       mis-attribute the cross absorption (SA off-diagonals 0.01-0.13) and cost up
       to 15 dE2000 at saturated colours while agreeing exactly on the neutral.
  6. R(l) = 10^-(base(l) + sum a * DYE_P(l))  (paper reflectance); D_P = statusA(a) + Dbase
       base(l) = medium spectral base density (config.medium_base_spd or the print
       medium JSON's "base" block; ZEROS for Endura, whose JSON has none)
  7. XYZ = (CMF @ (R*V)) / (CMF_Y @ V)              (medium white R=1 -> Y=1)
       V = the D50 viewing illuminant of every medium.  CMF is restricted to the
       print dyes' measured support (print_support_mode "truncate"), so the
       colorimetry is normalized to that support's white; then CAT02 adapts the
       viewing white to the D65 display white.
  8. XYZ(D65) -> linear Display-P3 (D65)
  9. Display-P3 cube : clip[0,1], sRGB encode

Gray balance is a full per-channel GRAY-AXIS LOCK (see solve_gray_axis_lock),
replacing the former two-point affine.  All three channels are pulled onto a
COMMON master neutral tone curve at EVERY density.  The neutral is
chromaticity-exact wherever a neutral dye mix is reachable inside the amount
tables; where it is not, the equal-density master takes over and the ramp keeps
a residual cast (validate the shipped ramp, do not assume it neutral).  The
master IS the negative's own averaged tonality (mean of the three balanced
per-channel density curves); the optional black roll-off (cfg.black_rolloff,
OFF on every shipped preset) is the only reshaping of it.  The calibration is stored per channel as a monotone 1-D map
logE_raw_l -> logE_req_l and applied globally in the pipeline.

The NEGATIVE stock is selectable with --stock (portra400 default; every Kodak stock
in the registry); the PAPER is selected by --paper and never changes with the stock.

Run:  python3 engine/c41/endura_print_engine.py    (from repo root; self-reports metrics)
"""
import argparse
import json
import sys
import numpy as np
from pathlib import Path
from dataclasses import dataclass, field
from typing import Optional
import colour

ROOT = Path(__file__).resolve().parents[2]
DATA = ROOT / "data"
BUILDS = ROOT / "builds"

# ----- integration grids / normalization -----
DGRID = np.arange(400, 701, 1.0)          # dye / Status M-A density grid
CGRID = np.arange(380, 731, 1.0)          # colorimetric grid
DMAX = 3.30                                # input normalization (matches <Stock>_StatusM.cube)

# ----- tunable module constants -----
ENLARGER_K = 3200.0                        # enlarger blackbody colour temperature (K)
# Laser lines (B, G, R nm) for a paper whose datasheet records laser exposure.
# 473 and 532 are the Frontier's built-in SHG lasers (US 7,598,026 B2, Tables 3
# and 10); the Frontier's red diode wavelength is unpublished, and 685 is the
# red diode that patent pairs with the two built-in lines (Table 10, oscillator
# I).  Fujifilm's test diodes span 650-688 nm; error_budget.py carries that
# bracket.  See knowledge/frontier-laser-exposure.md.
FRONTIER_LINES_NM = (473, 532, 685)
LASER_BALANCE_TOL = 1e-11                  # line-power balancing: stop when the lock offsets' spread (logE) is at or below this
LASER_BALANCE_MAX_ITERS = 30              # ... and raise if it is not reached in this many passes (see _balance_laser_powers)
# Tricolor printing (E-4070 "Optical Printing"; E-4021 names the same three
# filters): three exposures of the enlarger_K
# lamp through KODAK WRATTEN No. 47B, 99 and 25.  The WRATTEN 2 traces are in
# data/equipment/; 47B has no sheet (see PrintConfig.tricolor_blue).
WRATTEN2 = DATA / "equipment" / "Wratten2_No%s_density.json"
WRATTEN_CENSOR_T = 10.0 ** -3.0     # transmission at the charts' 3.0 D ceiling
DW_NITS = 203.0                            # diffuse/paper white nit anchor (BT.2408 HDR ref white)

# ----- gray-axis lock (per-channel full neutral-tone-curve calibration) -----
# Polarity: input is normalized Status M NEGATIVE density; LOW k = thin neg =
# shadow scene = DARK print (HIGH print density); HIGH k = dense neg = highlight
# = LIGHT print (LOW print density).  Instead of anchoring neutrality at two
# densities (the former two-point affine), ALL three channels are pulled onto a
# common master neutral tone curve at EVERY density; the master IS the negative's
# own averaged tonality, so no contrast is invented and highlights are not blown.
N_CAL = 256                                # neutral ramp samples
D_MID = 0.74                               # mid-gray anchor (historical density mode): paper reflection density

# ----- data files -----
sys.path.insert(0, str(ROOT))
from engine.common.lut import trilerp_unit, tetralerp_unit
from engine.common.spectral import (cube_credit, dye_stamp, header_dye_stamp, interp_lin, pq_encode, resample,
                                    resample_dye, signed_dye)   # noqa: E402
sys.path.insert(0, str(Path(__file__).resolve().parent))   # sibling module import
from neutral_locus import K_LO, K_HI, K_MID, MID_BAND, sheet_neutral_locus, header_offset  # noqa: E402  (single source, shared with c41_statusm_engine)
from portra_stocks import STOCKS as NEG_STOCKS, DEFAULT_STOCK as NEG_STOCK, cube_prefix  # noqa: E402


def stocks_for_paper(paper):
    """The negative stocks this repo pairs with a given RA-4 paper."""
    return sorted(k for k, v in NEG_STOCKS.items() if v["print_paper"] == paper)


ENDURA_STOCKS = stocks_for_paper("endura")


def neg_paths(stock):
    """(dye_density, characteristic_curves) data paths for a negative stock."""
    s = NEG_STOCKS[stock]
    return (DATA / "films" / s["dye_density_json"],
            DATA / "films" / s["curves_json"])


# Module-level defaults stay the portra400 paths: callers reassign them
# (compare.py imports them), and EnduraPrintEngine reads them
# for the default stock so that reassignment keeps working.
NEG_DYE, NEG_CURVES = neg_paths(NEG_STOCK)
STATUSM = DATA / "standards" / "StatusM_ISO5-3.json"
STATUSA = DATA / "standards" / "StatusA_ISO5-3.json"
CMFS = DATA / "standards" / "CIE1931_2deg_CMFs.json"
D50_SPD = DATA / "standards" / "D50_illuminant.json"
# Kodak RA-4 papers: --paper key -> (data file, cube-name token, display name,
# datasheet).  Every Kodak stock pairs with every Kodak paper.
KODAK_PAPERS = {
    "endura_premier": (DATA / "papers" / "EnduraPremier_paper.json", "EnduraPremier",
                       "Endura Premier", "Kodak ENDURA Premier datasheet E-4070"),
    "portra_endura": (DATA / "papers" / "PortraEndura_paper.json", "PortraEndura",
                      "Portra Endura", "Kodak PORTRA ENDURA datasheet E-4021"),
}
# Per-paper rendering, defaults for a reflective paper: medium, the luminance
# mid-grey (K_MID) renders at relative to the medium's white (y_mid), and the
# cubes built.  Reflective papers ship SDR (Display P3) only.  Every paper is
# viewed under D50, the ~5000 K evaluation illuminant its sheet names (E-4070,
# E-4021: 5000 K and ANSI PH2.30-1989), with the observer adapted to that
# white (CAT02 to the D65 display white).
PAPER_RENDER_DEFAULT = {"medium_mode": "reflective", "y_mid": 0.18, "outputs": ("p3",),
                        "black_rolloff": False, "view_illuminant": "D50"}
PAPER_RENDER = {}


def view_illuminant_spd(name):
    """Viewing-illuminant SPD on CGRID for a named illuminant; None = the
    engine's own D65 (no adaptation needed)."""
    if name == "D65":
        return None
    if name != "D50":
        raise ValueError("unknown viewing illuminant %r" % name)
    j = json.load(open(D50_SPD))
    return np.interp(CGRID, np.array(j["wavelength_nm"], float), np.array(j["spd"], float))


def paper_render(paper):
    """Rendering fields for a KODAK_PAPERS key, defaults filled in."""
    return dict(PAPER_RENDER_DEFAULT, **PAPER_RENDER.get(paper, {}))


def base_green_density(paper_path):
    """Status A green density of the paper base: the floor of the G (magenta
    layer) characteristic curve."""
    d = json.load(open(paper_path))["layers"]["magenta"]["hd"]["statusA_density"]
    return float(min(v for v in d if v is not None))
DEFAULT_PAPER = "endura_premier"
PAPER = KODAK_PAPERS[DEFAULT_PAPER][0]
PRINT_OUT = BUILDS / "print"               # print-cube root; one folder per output below it

LAYERS = ["cyan", "magenta", "yellow"]     # dye/exposure triplet ordering throughout


# ----- sentinel: negative D-min should be read from neg_curves_path -----
_DMIN_FROM_CURVES = object()


@dataclass
class PrintConfig:
    """Configuration for PrintEmulationEngine.

    Defaults reproduce the Kodak Endura Premier RA-4 reflective preset exactly
    (the historical hard-coded behaviour), so an engine built with the default
    config emits byte-identical output.  Override fields to drive a different
    medium -- e.g. a transmissive print film (medium_mode="transmissive").
    """
    medium_mode: str = "reflective"                 # "reflective" | "transmissive"

    # ----- data files -----
    neg_dye_path: Path = NEG_DYE
    neg_curves_path: Optional[Path] = NEG_CURVES
    # neg_dmin: sentinel -> read D-min from neg_curves_path (Endura default);
    #           None -> model negative base as FLAT ZERO spectral offset;
    #           ndarray (on cgrid) -> use directly.
    neg_dmin: object = _DMIN_FROM_CURVES
    statusm_path: Path = STATUSM
    statusa_path: Path = STATUSA
    cmfs_path: Path = CMFS
    print_medium_path: Path = PAPER                 # paper (reflective) or print film (transmissive)
    # medium_base_spd: the print medium's own SPECTRAL base density (D-min of the
    # paper/film support + any non-image density), sampled on cgrid.  It is added
    # to the image-dye density when the medium spectrum is formed:
    #   R/T = 10^-(base(l) + sum_i a_i * Dye_i(l)).
    # Precedence: this field > a top-level "base" block in print_medium_path's
    # JSON ({"wavelength_nm": [...], "density": [...]}) > ZEROS.  Zeros reproduce
    # the historical (base-omitted) behaviour exactly, so the Endura path -- whose
    # paper JSON has no "base" block -- stays bit-identical.
    medium_base_spd: Optional[np.ndarray] = None
    # hd_above_base: read each H&D curve above its own D-min, i.e. relative to the
    # paper's white, which is where the model's colorimetry has its zero.  False
    # compares the curves as printed, base included: where the base is not neutral
    # in Status A the density lock then stops at the densest channel's D-min and
    # leaves a veil of the other dyes in the white (0.037 D on Crystal Archive DP II).
    hd_above_base: bool = False

    # ----- negative spectral support (see validate B1/B2/B5) -----
    # The negative's dye and D-min data cover a finite band (400-700 nm for Portra) while
    # cgrid is wider (380-730).  resample()'s left=0/right=0 zero-fill means ZERO DENSITY
    # there, i.e. a PERFECTLY TRANSPARENT negative, which turns the uncovered bands into a
    # density-dependent light leak: with the shipped data they carried 41/75/97% of the
    # paper CYAN layer's exposure at Dnorm 0.05/0.22/0.55 and 12/33/85% of YELLOW's,
    # cutting those layers' effective contrast to -0.75 and -1.67 dlogE/dk against
    # magenta's -3.41 (magenta alone has its sensitivity band inside the data).
    #   "truncate"  (default) -> integrate the paper exposure ONLY where the negative has
    #                data; the uncovered bands count as fully blocked.  Fabricates no
    #                density, and matches the truncation already applied to the Status M
    #                red responsivity upstream.  Contrast becomes [-3.46, -3.41, -3.20].
    #   "flat_hold" -> hold the negative's edge density outward.  [-3.59, -3.41, -3.13].
    #   "zero_fill" -> historical pre-2026-07-25 behaviour; kept for A/B comparison only.
    neg_support_mode: str = "truncate"

    # ----- print-viewing spectral support (the same question, on the viewing side) -----
    # Every paper's dye data cover 400-700 nm while cgrid is 380-730.  Outside that
    # support the print's transmission is unknown.
    #   "truncate"  (default) -> colorimetry restricted to the measured support and
    #                normalized to that support's white: the CMFs are zeroed outside
    #                the dyes' common support in the image AND the white integral, and
    #                the result is adapted to the full-CMF D65 display white.  Invents
    #                no absorption spectrum; it is NOT a measured full-spectrum
    #                transmission or an opaque extension of the material.
    #   "zero_fill" -> zero density outside the support (unmeasured bands pass all
    #                light at any dye load).  Sensitivity scenario.
    #   "flat_hold" -> hold each dye's edge density outward.  Sensitivity scenario.
    # Each mode re-solves the lock, so the three renders are a sensitivity envelope,
    # not a bound (the support-scenario diagnostic reports it).
    print_support_mode: str = "truncate"

    # ----- integration grids -----
    dgrid: np.ndarray = field(default_factory=lambda: DGRID.copy())
    cgrid: np.ndarray = field(default_factory=lambda: CGRID.copy())

    # ----- normalization / illuminants -----
    dmax_input: float = DMAX
    enlarger_K: float = ENLARGER_K
    # exposure_lines_nm: the paper-exposure kernel.
    #   "paper" (default) -> laser lines FRONTIER_LINES_NM when the paper's
    #             provenance records laser exposure (Crystal Archive DP II), else the
    #             enlarger_K blackbody (white light).  EnduraPrintEngine sets
    #             tricolor=True, which replaces the blackbody (see tricolor).
    #   None      -> the enlarger_K blackbody for any paper (A/B only).
    #   (B, G, R) -> those laser lines in nm, for any paper (bracket runs).
    # Line powers are calibrated model parameters, balanced so the neutral at
    # K_MID needs no per-layer trim (_balance_laser_powers); not measured powers.
    exposure_lines_nm: object = "paper"
    # tricolor: the tricolor kernel.  False (the base default, and the white-light
    #   A/B reference for Endura) keeps the kernel above; EnduraPrintEngine
    #   defaults to True, the shipped Endura route.
    #   Kernel = blackbody(enlarger_K) x sum_f w_f T_f over the 47B, 99 and 25 filters,
    #   each at its full throughput, then one common normalisation.  The band weights
    #   are balanced so the lock offsets are equal at K_MID, the laser kernel's model
    #   convention (_balance_laser_powers); they are model parameters, not times.
    #   Kodak's typical times (E-4070) describe a real enlarger with its lamp,
    #   optics, reciprocity and negative, none of which the model carries, so the
    #   kernel does not use them.  The gray-axis lock re-solves the per-layer tone
    #   maps on top, so the result is a plausible rendering, not a validated
    #   printer.  Exclusive with laser lines.
    tricolor: bool = False
    # tricolor_blue: the 47B PROXY.  "98-2B" (default) = No. 98 less No. 2B in density,
    #   after B-3AKIC "No. 98: Equivalent to 47B plus No. 2B"; "98" = No. 98 itself.
    #   The catalogue equivalence is not an identity (No. 99 against 61 + 16: max
    #   |dD| 0.56), and neither proxy is guaranteed to contain the true 47B.
    tricolor_blue: str = "98-2B"
    # tricolor_censored: end of the censoring interval the kernel takes.  A chart point
    #   at its 3.0 D ceiling has transmission in [0, WRATTEN_CENSOR_T]; the derived
    #   98-2B proxy carries the interval T98 / T2B through the division, clipped to
    #   [0, 1] (both charts censored: [0, 1]).  "lower" or "upper".
    tricolor_censored: str = "lower"
    dw_nits: float = DW_NITS

    # ----- gray-axis lock anchors -----
    k_lo: float = K_LO
    k_hi: float = K_HI
    n_cal: int = N_CAL
    k_mid: float = K_MID
    d_mid: float = D_MID
    # mid-gray anchoring for the balancing offset `o`:
    #   "luminance" (default) -> solve for the neutral Status A density whose RENDERED
    #                luminance is y_mid, and anchor K_MID there.  d_mid is then unused.
    #   "density"   -> historical: anchor K_MID directly at Status A density d_mid.
    # Anchoring on Status A density conflates two different quantities: d_mid=0.74 was
    # commented "~0.18 reflectance" but actually renders Y=0.232 (L* 55.3), ~0.37 stop light.
    mid_anchor: str = "luminance"
    y_mid: float = 0.18
    # neutral master basis for the gray-axis lock:
    #   "visual" (default) -> lock the neutral ramp to a true D65-neutral
    #             chromaticity by solving per-point for the dye amounts that render
    #             achromatic at the density-lock's own luminance, falling back to
    #             the equal-density master wherever an exact neutral is unreachable.
    #   "density" -> lock all layers to a COMMON Status A density.  This is only
    #             visually neutral if the dye set is achromatic at equal density,
    #             which the Endura set is NOT: measured a* -0.9/b* +2.4 at D=0.30,
    #             through neutral near D~1.1, to a* +4.5/b* -3.7 at D=2.30 -- a
    #             CROSSED neutral axis (yellow highlights, blue-magenta shadows,
    #             Cab* up to 3.4 across the printable range).  Kept for A/B only.
    neutral_basis: str = "visual"
    # black_rolloff (visual basis only): where the master tone curve runs darker than
    # the deepest chromaticity-neutral mix the dyes reach inside their amount tables
    # (neutral_floor_Y), the equal-density fallback renders a cast.  True replaces it with a neutral
    # roll-off in visual density L = -log10 Y below the medium white: identity above
    # a knee, L_k + (L_f - L_k) tanh((L - L_k)/(L_f - L_k)) below it, so the neutral
    # target approaches the floor L_f without crossing it.  Along that target the
    # magenta amount PEAKS and then falls (cyan and yellow absorb more green as they
    # build); the monotone per-layer maps hold it at the peak, so the rendered black
    # sits below L_f with a residual cast.  The knee is fixed by the medium's own
    # limits, L_k = L_f - (L_max - L_f), L_max = the equal-density master's darkest L;
    # no free parameter.  A rendering convention like the lock itself.  OFF on every
    # shipped preset.  On the reflective papers the master
    # runs below the floor, and the equal-density fallback there keeps a declared, recorded
    # black cast.  black_rolloff_info / black_rolloff_required are computed whatever
    # the flag: "required" REPORTS that the master runs deeper than the feasible
    # neutral, it does not make this roll-off the mandatory remedy.
    black_rolloff: bool = False
    # neutral LOCUS: WHAT the chain treats as a neutral negative (neutral_locus.py).
    #   "sheet"  (default) -> the stock's published neutral exposure series (the three
    #             characteristic-curve records solved together through the spectral
    #             base).  The stock's Status M cube SUBTRACTS this locus's offset at
    #             K_MID, so the series meets k*(1,1,1) there and departs from it
    #             elsewhere (report_sheet_neutral measures the casts); this engine adds
    #             the same offset back before inverting Status M into dye amounts and
    #             locks the DIAGONAL onto the master neutral tone curve.  Print
    #             Adjustment's per-channel Pivot at K_MID therefore sits on the diagonal
    #             and a gamma about it keeps a diagonal input on the diagonal.  The engine checks its
    #             offset against the one in the shipped Status M cube's header.
    #   "spectrum" -> the sheet's midscale-neutral SPECTRUM (one exposure) instead.
    #             The sheet's two charts disagree about the neutral (Portra 400: the
    #             spectrum puts green 0.15 D above red where the curves put it 0.04 D)
    #             and each chart's neutral prints ~20 units of a*/b* off under the
    #             other's lock.  The two BRACKET the sheet neutral; the series ships,
    #             the spectrum is the other end and the error budget carries their
    #             distance ("neutral reference").  A/B and budget only: a cube built
    #             with it does not match the shipped Status M cube's offset.
    #   "equal"  -> no offset: equal image-dye Status M treated as neutral, a synthetic
    #             neutral no C-41 sheet produces (the sheet's own neutral rendered at
    #             b* -31 on Portra 400, -48 on Ektar 100 under it).  A/B only.
    neutral_locus: str = "sheet"
    # Chromatic adaptation from the medium's VIEWING white to the D65 display
    # white, applied to XYZ before the XYZ->Display-P3 matrix.  Required whenever
    # view_illuminant_spd is not D65 (e.g. a xenon projector), otherwise the
    # illuminant's cast is baked into every output colour.  False (default)
    # reproduces the historical reflective path exactly.
    adapt_view_white_to_d65: bool = False
    cat_method: str = "CAT02"

    # ----- darkroom controls (both default to no-ops: byte-identical output) -----
    # flare: VEILING FLARE at the paper, as a fraction of the open-gate exposure
    #   (E_l -> E_l + flare * sum_l(SENS_P_l * L_enl)).  Models enlarger lens flare, a
    #   deliberate pre-flash, and print-surface/room glare -- everything that puts light on
    #   the paper independent of the negative.  It lifts the toe, so it LOWERS contrast:
    #   system gamma per negative OD (endura_trim_check.py's metric, Portra 400, tricolor)
    #   3.05 at 0, 2.88 at 0.005, 2.71 at 0.010, 2.44 at 0.020, with mid-grey held at
    #   a* -0.01 / b* +0.01 throughout.
    #   Applied INSIDE paper_logE_raw, i.e. BEFORE the gray-axis lock, because flare is a
    #   property of the optical path that is present while the print is being balanced --
    #   so the lock accounts for it rather than fighting it.
    #   NB this is the honest version of what the 400/700 nm zero-fill bug was doing by
    #   accident: that leak was channel-SELECTIVE flare (97% of cyan's exposure, 0% of
    #   magenta's), which is why it bought plausible contrast at the cost of a crossed
    #   neutral axis.  A uniform term buys the contrast without the colour damage.
    flare: float = 0.0
    # printer_lights: per-layer paper-exposure trim in logE, [cyan, magenta, yellow] --
    #   dichroic/subtractive filtration in the enlarger head.  Roughly 0.025 logE per
    #   printer-light point on a conventional head.  This is COLOUR BALANCE, not contrast:
    #   a per-channel offset cannot change dD/dlogE at a given point on the H&D, it only
    #   changes which point you sit on.
    #   Applied AFTER the gray-axis lock (in dnorm_to_reflectance), which is the whole
    #   point: the lock defines the neutral reference, and printer lights are a deliberate
    #   departure from it.  Putting them before the lock would let the lock re-neutralize
    #   them straight back out, making the control a no-op on neutrals.
    printer_lights: tuple = (0.0, 0.0, 0.0)

    # ----- viewing/projection illuminant -----
    # None (reflective/Endura default) -> use the engine's D65 in the medium->XYZ
    # step, identical to the historical reflective path.  Provide an SPD sampled
    # on cgrid to replace it (e.g. a projector white for transmissive print film).
    view_illuminant_spd: Optional[np.ndarray] = None

# ================= small helpers =================
def tricolor_filters(cgrid, blue="98-2B", censored="lower"):
    """(3, Nc) transmissions of the 47B proxy, No. 99 and No. 25 (B, G, R) on cgrid,
    from the WRATTEN 2 traces, at the lower or upper end of each point's censoring
    interval (see PrintConfig.tricolor_blue and tricolor_censored)."""
    cgrid = np.asarray(cgrid, float)
    if censored not in ("lower", "upper"):
        raise ValueError("tricolor_censored must be 'lower' or 'upper', got %r" % (censored,))

    def trace(no):
        """Transmission interval (lo, hi): a measured point is [T, T], a censored
        point [0, WRATTEN_CENSOR_T]."""
        j = json.load(open(str(WRATTEN2) % no))
        wl = np.array(j["wavelength_nm"], float)
        if cgrid[0] < wl[0] or cgrid[-1] > wl[-1]:
            raise ValueError("WRATTEN No. %s trace covers %.0f-%.0f nm, not the grid"
                             % (no, wl[0], wl[-1]))
        T = 10.0 ** -np.interp(cgrid, wl, np.array(j["density"], float))
        c = np.interp(cgrid, wl, np.array(j["censored"], float)) > 0
        return np.where(c, 0.0, T), np.where(c, WRATTEN_CENSOR_T, T)

    b = trace("98")
    if blue == "98-2B":
        # 98 = 47B x 2B (the catalogue equivalence, assumed): T47B = T98 / T2B, so the
        # interval is [lo98 / hi2B, hi98 / lo2B], clipped to the physical [0, 1].
        lo2b, hi2b = trace("2B")
        with np.errstate(divide="ignore"):
            b = (np.clip(b[0] / hi2b, 0.0, 1.0),
                 np.where(lo2b > 0, np.clip(b[1] / np.where(lo2b > 0, lo2b, 1.0), 0.0, 1.0), 1.0))
    elif blue != "98":
        raise ValueError("tricolor_blue must be '98-2B' or '98', got %r" % (blue,))
    k = 0 if censored == "lower" else 1
    return np.stack([iv[k] for iv in (b, trace("99"), trace("25"))])


def peak_wl(wl, v):
    return float(np.asarray(wl)[int(np.argmax(v))])


class PrintEmulationEngine:
    """Configuration-driven C-41/ECN-2 negative -> print medium -> display engine.

    Supports both a REFLECTIVE medium (RA-4 paper; reflectance R = 10^-D) and a
    TRANSMISSIVE medium (print film; transmittance T = 10^-D).  The spectral
    math is identical for the two; they differ only in which illuminant SPD
    lights the medium in the colorimetry step (config.view_illuminant_spd) and,
    conceptually, in interpretation.  All Endura numerics are the defaults, so
    the default config reproduces the historical reflective output byte-for-byte.
    """
    def __init__(self, config=None):
        self.cfg = config if config is not None else PrintConfig()
        cfg = self.cfg
        self.DGRID = np.asarray(cfg.dgrid, float)
        self.CGRID = np.asarray(cfg.cgrid, float)
        DGRID, CGRID = self.DGRID, self.CGRID

        # ---------- NEGATIVE: image dyes (peak = 1 per dye) on DGRID and CGRID ----------
        dj = json.load(open(cfg.neg_dye_path))["shared_full_curves"]
        wl_d = np.array(dj["wavelength_nm"], float)
        self.DYE_neg = np.stack([resample_dye(wl_d, dj[l], DGRID) for l in LAYERS])    # (3, Nd)
        self.DYE_neg_C = np.stack([resample_dye(wl_d, dj[l], CGRID) for l in LAYERS])  # (3, Nc)

        # ---------- NEGATIVE: Status M responsivities (truncate 700, renormalize) --------
        smj = json.load(open(cfg.statusm_path))
        smw = np.array(smj["wavelength_nm"], float)
        PRT = np.stack([resample(smw, smj["responsivity_linear_peak1"][c], DGRID)
                        for c in ("red", "green", "blue")])
        self.PRT_n = PRT / PRT.sum(1, keepdims=True)
        self.S = self.statusm_fwd(np.eye(3)).T            # column l = Status M of unit neg dye l

        # ---------- NEGATIVE: spectral D-min (orange mask) ------------------------------
        # neg_dmin sentinel -> read from neg_curves_path; None -> FLAT ZERO base;
        # ndarray -> use directly (resampled onto CGRID).
        if cfg.neg_dmin is _DMIN_FROM_CURVES and cfg.neg_curves_path is not None:
            cd = json.load(open(cfg.neg_curves_path))
            sp = cd["spectral"]
            swl = np.array(sp["wavelength_nm"], float)
            self.dmin_spec_C = resample(swl, sp["dmin"], CGRID)         # neg base spectral density
        elif cfg.neg_dmin is None or cfg.neg_dmin is _DMIN_FROM_CURVES:
            # v1: Vision3 orange-mask not modelled; neutral axis handled by
            # gray-axis lock (documented approximation).
            self.dmin_spec_C = np.zeros(CGRID.size)
        else:
            self.dmin_spec_C = np.asarray(cfg.neg_dmin, float)

        # ---------- NEGATIVE: spectral support + edge treatment -------------------------
        # Where does the negative's data actually exist?  Outside that band its density is
        # unknown, and zero-filling it (density 0 == perfectly transparent) leaks light
        # into the paper exposure -- see PrintConfig.neg_support_mode.
        lo, hi = float(wl_d.min()), float(wl_d.max())
        have_curves = (cfg.neg_dmin is _DMIN_FROM_CURVES and cfg.neg_curves_path is not None)
        if have_curves:
            lo, hi = max(lo, float(swl.min())), min(hi, float(swl.max()))
            # The stored arrays span 400-700 nm on every stock, but a trace can stop
            # inside that span (Ektar 100 at 684.91 nm, held flat to 700 in the
            # array). The measured support is the digitiser's audit endpoints, used
            # unrounded, so a grid sample counts only if it lies inside the traced
            # span: the dye fit's own rule (portra_decompose; Invariants: support
            # comes from the data).
            ep = (cd.get("digitization_audit", {}).get("spectral_dye_density", {})
                  .get("endpoints"))
            if ep:
                lo = max(lo, float(max(v["wavelength_range_nm"][0] for v in ep.values())))
                hi = min(hi, float(min(v["wavelength_range_nm"][1] for v in ep.values())))
        self.neg_support = (lo, hi)
        inside = (CGRID >= lo) & (CGRID <= hi)
        if cfg.neg_support_mode == "flat_hold":
            # np.interp (no left/right) holds the terminal value outward, from the last
            # sample inside the measured support: the fitted dye curves continue past it
            # as basis extrapolation, which is no measurement to hold.  The dye floor
            # matches resample_dye(), so inside the support both modes carry the same
            # spectrum (every stock's magenta dye dips below zero in band).
            dye_floor = None if signed_dye() else 0
            m_d = (wl_d >= lo) & (wl_d <= hi)
            self.DYE_neg_C = np.stack([np.clip(np.interp(CGRID, wl_d[m_d],
                                                         np.asarray(dj[l], float)[m_d]),
                                               dye_floor, None)
                                       for l in LAYERS])
            if have_curves:
                _dm = np.array([np.nan if v is None else v for v in sp["dmin"]], float)
                m_s = (swl >= lo) & (swl <= hi) & ~np.isnan(_dm)
                self.dmin_spec_C = np.clip(np.interp(CGRID, swl[m_s], _dm[m_s]), 0, None)
        elif cfg.neg_support_mode == "zero_fill":
            # zero density outside the measured support, the stored arrays' held or
            # extrapolated samples included
            self.DYE_neg_C = np.where(inside, self.DYE_neg_C, 0.0)
            self.dmin_spec_C = np.where(inside, self.dmin_spec_C, 0.0)
        # Exposure-integration mask: "truncate" drops the uncovered bands entirely.
        if cfg.neg_support_mode == "truncate":
            self.exp_support = inside
        else:
            self.exp_support = np.ones(CGRID.size, bool)

        # ---------- PRINT MEDIUM: sensitivity / dye / H&D per layer ---------------------
        pj = json.load(open(cfg.print_medium_path))
        self.paper_prov = pj["provenance"]
        self.SENS_P = np.zeros((3, CGRID.size))           # linear paper sensitivity on CGRID
        self.DYE_P = np.zeros((3, DGRID.size))            # paper dyes (peak 1) on DGRID
        self.DYE_P_C = np.zeros((3, CGRID.size))          # paper dyes on CGRID (reflectance)
        self.hd_logE = []
        self.hd_dens = []
        self.Dbase = np.zeros(3)
        if cfg.print_support_mode not in ("zero_fill", "truncate", "flat_hold"):
            raise ValueError("print_support_mode must be zero_fill, truncate or flat_hold, "
                             "got %r" % (cfg.print_support_mode,))
        p_lo, p_hi = -np.inf, np.inf
        self.peak_sens = np.zeros(3)
        self.peak_dye = np.zeros(3)
        for i, l in enumerate(LAYERS):
            L = pj["layers"][l]
            sw = np.array(L["sensitivity"]["wavelength_nm"], float)
            sv = np.array(L["sensitivity"]["log_sensitivity"], float)
            self.SENS_P[i] = resample(sw, 10.0 ** sv, CGRID)
            self.peak_sens[i] = peak_wl(sw, sv)
            dw = np.array(L["dye"]["wavelength_nm"], float)
            dv = np.array(L["dye"]["density"], float)
            self.DYE_P[i] = resample(dw, dv, DGRID)
            self.DYE_P_C[i] = (np.clip(np.interp(CGRID, dw, dv), 0, None)
                               if cfg.print_support_mode == "flat_hold"
                               else resample(dw, dv, CGRID))
            p_lo, p_hi = max(p_lo, float(dw.min())), min(p_hi, float(dw.max()))
            self.peak_dye[i] = peak_wl(dw, dv)
            le = np.array(L["hd"]["logE"], float)
            de = np.array(L["hd"]["statusA_density"], float)
            if cfg.hd_above_base:
                de = de - de.min()
            order = np.argsort(le)
            self.hd_logE.append(le[order])
            self.hd_dens.append(de[order])
            self.Dbase[i] = float(de.min())
        self.print_support = (p_lo, p_hi)

        # ---------- PRINT MEDIUM: monotone-safe H&D inverse ------------------------------
        # The digitized curves are NOT strictly monotonic: they roll over slightly at the
        # dense end (Endura Premier cyan peaks 2.757 @logE -0.38 then falls to 2.738 at
        # the data edge) and drift ~0.002 D across the far toe -- 22-26 non-increasing steps out of
        # 143 per layer.  The FORWARD direction indexes logE and is fine, but inverting with
        # np.interp using DENSITY as the abscissa is silently wrong wherever density is
        # non-monotonic, so build a strictly-increasing view used for inversion only.
        self.hd_dens_inv = []
        self.hd_logE_inv = []
        for i in range(3):
            le, de = self.hd_logE[i], self.hd_dens[i]
            n = int(np.argmax(de)) + 1                 # drop the shoulder rollover
            d = np.maximum.accumulate(de[:n])          # remove toe / trace dips
            keep = np.concatenate(([True], np.diff(d) > 1e-9))
            self.hd_dens_inv.append(d[keep])
            self.hd_logE_inv.append(le[:n][keep])

        # ---------- PRINT MEDIUM: spectral base density (support D-min) ------------------
        # Physically the medium's spectral density is base(l) + sum_i a_i*Dye_i(l).
        # self.Dbase (above) is the per-layer SCALAR Status A floor used to strip the
        # base out of the H&D density before the DYE-ONLY Status A inversion; this is
        # the SPECTRAL counterpart that is added back when the spectrum is formed.
        # Absent -> exactly zeros (historical behaviour, bit-identical for Endura).
        if cfg.medium_base_spd is not None:
            self.base_spec_C = np.asarray(cfg.medium_base_spd, float)
        elif "base" in pj:
            bwl = np.array(pj["base"]["wavelength_nm"], float)
            bdv = np.array(pj["base"]["density"], float)
            self.base_spec_C = resample(bwl, bdv, CGRID)
        else:
            self.base_spec_C = np.zeros(CGRID.size)

        # ---------- PAPER: Status A responsivities (normalized on DGRID) ----------------
        saj = json.load(open(cfg.statusa_path))
        saw = np.array(saj["wavelength_nm"], float)
        RA = np.stack([resample(saw, saj["responsivity_linear_peak1"][c], DGRID)
                       for c in ("red", "green", "blue")])
        self.RA_n = RA / RA.sum(1, keepdims=True)
        self.SA = self.statusA_fwd(np.eye(3)).T           # column l = Status A of unit paper dye l

        # ---------- PRINT MEDIUM: per-LAYER dye amount along the neutral scale ----------
        # The three H&D curves are consistent with one another only on the neutral
        # series they were measured on, so that is where they are converted to
        # amounts: at every logE the Status A triplet is inverted to the three dye
        # amounts that reproduce it. Off-neutral rendering looks each layer up on
        # its own table (see step 5 in the module docstring).
        self.nt_logE = np.arange(max(l[0] for l in self.hd_logE),
                                 min(l[-1] for l in self.hd_logE) + 1e-9, 0.005)
        Dn = np.stack([interp_lin(self.nt_logE, self.hd_logE[i], self.hd_dens[i])
                       for i in range(3)], axis=1)
        self.nt_amt = self.invert_statusA(np.clip(Dn - self.Dbase, 0.0, None))     # (N,3)
        self.nt_solve_max_resid = float(np.max(np.abs(self.statusA_fwd(self.nt_amt)
                                                      + self.Dbase - Dn)))
        # Strictly increasing per-layer views for the amount -> logE inverse: the
        # shoulder rollover and toe dips are removed exactly as for hd_dens_inv.
        self.nt_tab = []
        for i in range(3):
            am = self.nt_amt[:, i]
            n = int(np.argmax(am)) + 1
            d = np.maximum.accumulate(am[:n])
            keep = np.concatenate(([True], np.diff(d) > 1e-9))
            self.nt_tab.append((self.nt_logE[:n][keep], d[keep]))

        # ---------- colorimetry (CMFs, D65) --------------------------------------------
        cm = json.load(open(cfg.cmfs_path))
        cw = np.array(cm["wavelength_nm"], float)
        self.CMF = np.stack([resample(cw, cm["x_bar"], CGRID),
                             resample(cw, cm["y_bar"], CGRID),
                             resample(cw, cm["z_bar"], CGRID)])
        CMF_full = self.CMF.copy()
        if cfg.print_support_mode == "truncate":
            self.CMF = self.CMF * ((CGRID >= p_lo) & (CGRID <= p_hi))
        shp = colour.SpectralShape(CGRID[0], CGRID[-1], 1)
        self.D65 = colour.SDS_ILLUMINANTS["D65"].copy().align(shp).values
        # Medium-viewing illuminant for the medium->XYZ step: default None keeps
        # the historical reflective path (self.D65, identical numerics); a config
        # SPD (on cgrid) replaces it for transmissive/projected viewing.
        if cfg.view_illuminant_spd is None:
            self.view_illum = self.D65
        else:
            self.view_illum = np.asarray(cfg.view_illuminant_spd, float)
        self.Yw = float(self.CMF[1] @ self.view_illum)    # unit-medium white luminance -> Y=1

        # ---------- exposure kernel: laser lines or tungsten blackbody (unit sum) -------
        lines = cfg.exposure_lines_nm
        if isinstance(lines, str) and lines == "paper":
            laser = str(self.paper_prov.get("exposure", "")).startswith("laser")
            lines = FRONTIER_LINES_NM if laser else None
        self.laser_lines = None if lines is None else tuple(float(w) for w in lines)
        self.tricolor_T = None
        if not isinstance(cfg.tricolor, bool):
            raise ValueError("tricolor must be True or False, got %r" % (cfg.tricolor,))
        if cfg.tricolor:
            if self.laser_lines is not None:
                raise ValueError("tricolor and laser lines %s are exclusive" % (self.laser_lines,))
            self.lamp_spd = colour.sd_blackbody(cfg.enlarger_K).copy().align(shp).values
            self.tricolor_T = self._tricolor_filters()
            self.tricolor_weights = np.full(3, 1.0 / 3.0)     # start; _balance_laser_powers sets them
            self._set_exposure_kernel(self._band_spd(self.tricolor_weights))
        elif self.laser_lines is None:
            bb = colour.sd_blackbody(cfg.enlarger_K).copy().align(shp).values
            self._set_exposure_kernel(bb)
        else:
            self.laser_idx = [int(np.argmin(np.abs(CGRID - w))) for w in self.laser_lines]
            lo, hi = self.neg_support
            if not all(lo <= CGRID[i] <= hi for i in self.laser_idx):
                raise ValueError("laser lines %s fall outside the negative's spectral support "
                                 "%.0f-%.0f nm" % (self.laser_lines, lo, hi))
            self.laser_powers = np.ones(3)
            self._set_exposure_kernel(self._laser_spd(self.laser_powers))

        # ---------- XYZ(D65) -> linear Display P3 --------------------------------------
        p3 = colour.RGB_COLOURSPACES["Display P3"]
        self.XYZ_to_P3 = np.array(p3.matrix_XYZ_to_RGB)

        # ---------- chromatic adaptation matrix: viewing white -> D65 display white ----
        # Built BEFORE the gray-axis lock so the lock's neutral targets are solved
        # in the same (adapted) space the pipeline outputs.
        self._CAT = None
        if cfg.adapt_view_white_to_d65:
            XYZ_view = (np.ones(CGRID.size) * self.view_illum) @ self.CMF.T / self.Yw
            XYZ_d65 = self.D65 @ CMF_full.T / float(CMF_full[1] @ self.D65)
            if not np.allclose(XYZ_view, XYZ_d65, atol=1e-6):
                self._CAT = colour.adaptation.matrix_chromatic_adaptation_VonKries(
                    XYZ_view, XYZ_d65, transform=cfg.cat_method)

        # ---------- neutral locus, then the gray-axis lock calibrated on it -------------
        self._solve_sheet_neutral_locus()
        if self.laser_lines is None and not cfg.tricolor:
            self.solve_gray_axis_lock()
        else:
            self._balance_laser_powers()

    # ---------- paper exposure kernel ----------
    def _set_exposure_kernel(self, spd):
        """Single source of the exposure kernel: unit-sum SPD, then the paper exposure
        weights (sensitivity x kernel) masked to where the negative is known.  No
        renormalization: the absolute scale is absorbed by the gray-axis lock's offsets."""
        self.L_enl = spd / spd.sum()
        self.EXP_W = self.SENS_P * self.L_enl * self.exp_support
        full = (self.SENS_P * self.L_enl).sum(1)
        self.exp_weight_kept = self.EXP_W.sum(1) / np.where(full > 0, full, 1.0)

    def _laser_spd(self, powers):
        """Three spikes on CGRID at the laser lines (B, G, R order), weighted by powers."""
        spd = np.zeros(self.CGRID.size)
        for p, i in zip(powers, self.laser_idx):
            spd[i] += p
        return spd

    def _tricolor_filters(self):
        return tricolor_filters(self.CGRID, self.cfg.tricolor_blue, self.cfg.tricolor_censored)

    def _band_spd(self, powers):
        """Three-band exposure SPD, B, G, R order: the laser lines, or the lamp through
        the tricolor filters, each band weighted by powers."""
        if self.tricolor_T is None:
            return self._laser_spd(powers)
        return self.lamp_spd * (np.asarray(powers, float) @ self.tricolor_T)

    def _balance_laser_powers(self):
        """Set the relative line powers by a calibration convention for the modelled
        laser enlarger (a model parameter, not a measured printer power): iterate so
        the gray-axis lock's balancing offsets o are equal across layers, i.e. a
        neutral negative at K_MID needs no per-layer trim.  Line B mainly exposes the
        yellow layer, G magenta, R cyan; each pass scales a line by
        10^(o_layer - mean o).  Absolute power is absorbed by the common offset.  The
        paper's cross-sensitivity couples the lines, so the powers set colour off the
        neutral axis too.  The lock is re-solved on every pass; iteration stops at the
        first pass whose offset spread is <= LASER_BALANCE_TOL and raises if
        LASER_BALANCE_MAX_ITERS passes do not reach it.  o_spread and
        laser_balance_passes report the converged state.  The tricolor kernel
        uses the same loop on its three filter bands and stores the result in
        tricolor_weights."""
        p = np.ones(3)
        for n in range(1, LASER_BALANCE_MAX_ITERS + 1):
            self._set_exposure_kernel(self._band_spd(p))
            self.solve_gray_axis_lock()
            if self.tricolor_T is None:
                self.laser_powers = p / p.sum()
            else:
                self.tricolor_weights = p / p.sum()
            self.o_spread = float(np.ptp(self.o))
            self.laser_balance_passes = n
            if self.o_spread <= LASER_BALANCE_TOL:
                return
            o_line = np.array([self.o[2], self.o[1], self.o[0]])     # C,M,Y -> B,G,R lines
            p = p * 10.0 ** (o_line - o_line.mean())
        raise RuntimeError("laser line-power balancing did not converge: offset spread "
                           "%.3g logE after %d passes (tolerance %.0e)"
                           % (self.o_spread, LASER_BALANCE_MAX_ITERS, LASER_BALANCE_TOL))

    # ---------- Status M integral densitometry (negative) ----------
    def statusm_fwd(self, dye):
        dye = np.atleast_2d(dye)
        T = 10.0 ** (-(dye @ self.DYE_neg))
        return -np.log10(np.clip(T @ self.PRT_n.T, 1e-12, None))

    def statusm_jac(self, dye):
        dye = np.atleast_2d(dye)
        T = 10.0 ** (-(dye @ self.DYE_neg))
        integ = T @ self.PRT_n.T
        num = np.einsum('nl,il,jl->nij', T, self.PRT_n, self.DYE_neg)
        return -np.log10(np.clip(integ, 1e-12, None)), num / integ[:, :, None]

    def invert_statusm(self, D, iters=14):
        """Gauss-Newton: negative image-dye amounts (>=0) matching Status M densities D."""
        D = np.atleast_2d(D)
        Sinv = np.linalg.inv(self.S)
        dye = D @ Sinv.T
        for _ in range(iters):
            Dv, J = self.statusm_jac(dye)
            r = Dv - D
            step = np.linalg.solve(J, r[:, :, None])[:, :, 0]
            dye = np.clip(dye - step, 0.0, 8.0)
        return dye

    # ---------- Status A integral densitometry (paper) ----------
    def statusA_fwd(self, dye):
        dye = np.atleast_2d(dye)
        T = 10.0 ** (-(dye @ self.DYE_P))
        return -np.log10(np.clip(T @ self.RA_n.T, 1e-12, None))

    def statusA_jac(self, dye):
        dye = np.atleast_2d(dye)
        T = 10.0 ** (-(dye @ self.DYE_P))
        integ = T @ self.RA_n.T
        num = np.einsum('nl,il,jl->nij', T, self.RA_n, self.DYE_P)
        return -np.log10(np.clip(integ, 1e-12, None)), num / integ[:, :, None]

    def invert_statusA(self, D, iters=40):
        """Gauss-Newton: paper dye amounts (>=0) matching Status A densities D."""
        D = np.atleast_2d(D)
        Sinv = np.linalg.inv(self.SA)
        dye = D @ Sinv.T
        for _ in range(iters):
            Dv, J = self.statusA_jac(dye)
            r = Dv - D
            step = np.linalg.solve(J, r[:, :, None])[:, :, 0]
            dye = np.clip(dye - step, 0.0, 8.0)
        return dye

    # ---------- per-layer amount <-> logE on the neutral-scale tables ----------
    def layer_amount(self, logE):
        """(n,3) per-layer log10 E -> (n,3) paper dye amounts (>= 0), each layer on
        its own neutral-scale table with terminal-slope extension beyond it."""
        logE = np.atleast_2d(logE)
        a = np.stack([interp_lin(logE[:, i], self.nt_logE, self.nt_amt[:, i])
                      for i in range(3)], axis=1)
        return np.clip(a, 0.0, None)

    def layer_logE(self, amt):
        """Inverse of layer_amount on the strictly increasing table views. The
        amount is clamped to the table's span first: an amount beyond the
        neutral scale's max black asks for more dye than the layer forms, and
        the shoulder's inverse slope would run that off to meaningless
        exposures, so the lock treats it as the paper does, by clipping."""
        amt = np.atleast_2d(amt)
        return np.stack([interp_lin(np.clip(amt[:, i], self.nt_tab[i][1][0], self.nt_tab[i][1][-1]),
                                    self.nt_tab[i][1], self.nt_tab[i][0])
                         for i in range(3)], axis=1)

    # ---------- neutral locus ----------
    def neutral_input(self, k):
        """The input the chain treats as neutral at grey level k: the diagonal
        k*(1,1,1), the stock's Status M cube having subtracted the neutral
        offset upstream (balanced Status M)."""
        k = np.atleast_1d(np.asarray(k, float))
        return np.repeat(k[:, None], 3, axis=1)

    def input_to_od(self, Dnorm):
        """Cube input (balanced Status M / DMAX) -> image-dye Status M density."""
        return (np.atleast_2d(np.asarray(Dnorm, float)) + self.locus_offset[None, :]) * self.cfg.dmax_input

    def od_to_input(self, D_od):
        """Image-dye Status M density -> cube input (balanced Status M / DMAX)."""
        return np.atleast_2d(np.asarray(D_od, float)) / self.cfg.dmax_input - self.locus_offset[None, :]

    def _solve_sheet_neutral_locus(self):
        """Neutral offset (Dnorm, R/G/B) per cfg.neutral_locus; see neutral_locus.py."""
        cfg = self.cfg
        self.locus_offset = np.zeros(3)
        self.sheet = None
        if cfg.neutral_locus == "equal":
            return
        if cfg.neutral_locus not in ("sheet", "spectrum"):
            raise ValueError("neutral_locus must be 'sheet', 'spectrum' or 'equal', got %r"
                             % cfg.neutral_locus)
        if cfg.neg_curves_path is None:
            raise ValueError("neutral_locus=%r needs neg_curves_path" % cfg.neutral_locus)
        if cfg.neutral_locus == "spectrum":
            sm = self.spectrum_neutral_statusm() / cfg.dmax_input
            self.locus_offset = sm - sm.mean()
            return
        dmin_d = np.interp(self.DGRID, self.CGRID, self.dmin_spec_C)
        self.sheet = sheet_neutral_locus(cfg.neg_curves_path, dmin_d, self.DYE_neg, self.PRT_n,
                                         cfg.dmax_input, k_mid=cfg.k_mid, k_lo=cfg.k_lo, k_hi=cfg.k_hi)
        self.locus_offset = self.sheet.offset

    def check_statusm_cube_offset(self, cube_path):
        """The shipped Status M cube must carry the offset this engine adds back."""
        if not Path(cube_path).exists():
            return None
        stamp, mine_stamp = header_dye_stamp(cube_path), dye_stamp(self.cfg.neg_dye_path)
        if stamp != mine_stamp:
            raise ValueError("dye mismatch: Status M cube %s has %r, this engine %r"
                             % (Path(cube_path).name, stamp, mine_stamp))
        h = header_offset(cube_path)
        if h is None:
            raise ValueError("%s carries no neutral offset in its header; rebuild it" % cube_path)
        mine = self.locus_offset * self.cfg.dmax_input
        if np.abs(h - mine).max() > 5e-4:
            raise ValueError("neutral offset mismatch: Status M cube %s has %s D, this engine %s D"
                             % (Path(cube_path).name, np.round(h, 4).tolist(), np.round(mine, 4).tolist()))
        return h

    def spectrum_neutral_statusm(self):
        """Image-dye Status M of the sheet's midscale-neutral spectrum less its
        D-min spectrum (spectral subtraction, the cube's own metric)."""
        sp = json.load(open(self.cfg.neg_curves_path))["spectral"]
        swl = np.array(sp["wavelength_nm"], float)
        mid = resample(swl, sp["midscale_neutral"], self.DGRID)
        base = resample(swl, sp["dmin"], self.DGRID)
        return -np.log10(self.PRT_n @ 10.0 ** (-(mid - base)))

    def report_sheet_neutral(self):
        """How the stock's published neutral prints: the sheet series over the
        band (its own curvature about the constant offset, never fitted), and the
        sheet's midscale-neutral SPECTRUM, a second chart the offset never reads,
        placed at Y = 0.18 by a common density offset only (no per-channel trim)."""
        cfg = self.cfg
        d65 = colour.CCS_ILLUMINANTS["CIE 1931 2 Degree Standard Observer"]["D65"]
        print("neutral locus: %s; offset added back to the input [R,G,B] = %s Dnorm (= %s D)"
              % (cfg.neutral_locus, np.round(self.locus_offset, 4).tolist(),
                 np.round(self.locus_offset * cfg.dmax_input, 3).tolist()))
        sh = self.sheet
        if sh is not None:
            print("  sheet neutral series (three Status M records solved together through the spectral "
                  "base; %d exposures, solve max |dD| %.1e D, amounts min %+.3f): departure from the "
                  "offset ranges %s Dnorm over k=%.2f+/-%.2f and %s over k in [%.2f, %.2f]"
                  % (sh.n, sh.resid, sh.amount_min, np.round(sh.spread_band, 4).tolist(), cfg.k_mid,
                     MID_BAND, np.round(sh.spread_span, 4).tolist(), cfg.k_lo, cfg.k_hi))
            for label, mask in (("k=%.2f+/-%.2f" % (cfg.k_mid, MID_BAND), sh.band),
                                ("k in [%.2f, %.2f]" % (cfg.k_lo, cfg.k_hi), sh.window)):
                P = sh.locus[mask] - self.locus_offset[None, :]       # as the Status M cube delivers it
                lab = colour.XYZ_to_Lab(self.dnorm_to_linP3(P)[1], d65)
                print("  sheet series printed over %s (n=%d): |a*| max %.2f, |b*| max %.2f, mean a* %+.2f "
                      "b* %+.2f (the series' own curvature; a per-channel offset cannot remove it and "
                      "nothing is fitted to it)"
                      % (label, len(P), np.abs(lab[:, 1]).max(), np.abs(lab[:, 2]).max(),
                         lab[:, 1].mean(), lab[:, 2].mean()))
        if cfg.neg_curves_path is not None:
            sm = self.spectrum_neutral_statusm()                         # image-dye Status M
            P0 = self.od_to_input(sm)[0]

            def y_of(offset):
                return float(self.dnorm_to_linP3((P0 + offset)[None, :])[1][0, 1])

            # a denser negative prints LIGHTER, so Y rises with the offset
            lo, hi = -P0.min() - 0.5, 1.0
            for _ in range(60):
                m = 0.5 * (lo + hi)
                if y_of(m) < 0.18:
                    lo = m
                else:
                    hi = m
            offset = 0.5 * (lo + hi)
            lab = colour.XYZ_to_Lab(self.dnorm_to_linP3((P0 + offset)[None, :])[1], d65)[0]
            print("  sheet midscale-neutral SPECTRUM (image-dye Status M %s; departure from the diagonal %s "
                  "Dnorm against the series' %s) placed at Y=0.18 by a common offset %+.3f Dnorm: a* %+.2f "
                  "b* %+.2f. The sheet's two charts disagree about the neutral; this is the other end of "
                  "the bracket (neutral_locus='spectrum' locks on it instead)"
                  % (np.round(sm, 4).tolist(),
                     np.round(sm / cfg.dmax_input - (sm / cfg.dmax_input).mean(), 4).tolist(),
                     np.round(self.locus_offset, 4).tolist(), offset, lab[1], lab[2]))

    def report_floor_loss(self, n=5000, dye_max=2.2, seed=1, render=None):
        """Colour lost at the Status M cube's output floor.  Balanced Status M is
        image-dye Status M minus the neutral offset, so a channel whose image-dye
        density is below a positive offset goes negative and the [0,1] cube clips
        it; adding the offset back cannot recover it.  Uniform non-negative dye
        triples over [0, dye_max]^3 (seed `seed`), exact render before and after
        clipping the balanced coordinate (`render`: linear P3 of an input, None = this
        engine), Display-P3 clipped, dE2000 in Lab D65:
        the share below the floor, the mean on that share and the maximum over
        all samples.  Returns (fraction, subset_mean, max)."""
        a = np.random.default_rng(seed).uniform(0.0, dye_max, (n, 3))
        P = self.od_to_input(self.statusm_fwd(a))
        below = (P < 0).any(1)
        p3_to_xyz = np.linalg.inv(self.XYZ_to_P3)
        d65 = colour.CCS_ILLUMINANTS["CIE 1931 2 Degree Standard Observer"]["D65"]

        def lab(points):
            lin = np.clip((render or self.dnorm_to_linP3)(points)[0], 0.0, 1.0)
            return colour.XYZ_to_Lab(lin @ p3_to_xyz.T, d65)

        de = colour.delta_E(lab(P), lab(np.clip(P, 0.0, 1.0)), method="CIE 2000")
        frac = float(below.mean())
        subset = float(de[below].mean()) if below.any() else 0.0
        print("balanced-encoding floor loss (dye 0-%.1f uniform, n=%d, seed %d; exact render before vs "
              "after clipping the balanced coordinate): %.2f%% of samples below the floor in some "
              "channel, mean dE2000 %.4f on that share, max %.4f over all samples; the print engine "
              "cannot recover what the Status M cube clipped"
              % (dye_max, n, seed, 100 * frac, subset, float(de.max())))
        return frac, subset, float(de.max())

    def lock_nonaffinity(self, k_lo, k_hi, n=200):
        """How far the gray-axis lock departs from a per-channel OFFSET over the
        neutral input span [k_lo, k_hi]: per layer (mean, min, max) of
        LEreq - LEraw in log10 E. The mean is a constant per-layer offset
        (enlarger filtration to first order); the range (max - min) is the
        departure from a constant offset absorbed on the neutral axis. It does
        not by itself exclude a physical pack: a fixed filter spectrum's
        exposure ratio varies with the negative's transmission at k."""
        kk = np.linspace(k_lo, k_hi, n)
        LEraw = self.paper_logE_raw(self.neutral_input(kk))
        out = []
        for i in range(3):
            corr = interp_lin(LEraw[:, i], self.LEraw_s[i], self.LEreq_s[i]) - LEraw[:, i]
            out.append((float(corr.mean()), float(corr.min()), float(corr.max())))
        return out

    def report_constant_balance(self):
        """The sheet neutral series printed under the constant per-layer balance
        `o` alone (an approximation to fixed filtration, whose exposure ratio
        also varies with the negative's transmission), beside the shipped lock.

        A conditional model diagnostic and no validation: the dye set, the paper
        tables and the band weights are shared by both renders, and `o` sets
        equal Status A density at K_MID by construction. The chroma of the rest
        of the series under `o` is not constrained and can fail. Samples are
        kept only where the Status M inverse closes with non-negative amounts,
        both renders' layer exposures lie inside the paper tables, both lie in
        the display gamut and both sit in L* 10-92."""
        if self.sheet is None:
            return None
        d65 = colour.CCS_ILLUMINANTS["CIE 1931 2 Degree Standard Observer"]["D65"]
        sh = self.sheet
        P = (sh.locus - self.locus_offset[None, :])[sh.window]
        LEraw = self.paper_logE_raw(P)
        LEc = LEraw + self.o[None, :]
        LEl = np.stack([interp_lin(LEraw[:, i], self.LEraw_s[i], self.LEreq_s[i])
                        for i in range(3)], axis=1)
        D = self.input_to_od(P)
        dye = self.invert_statusm(D)
        keep = (np.abs(self.statusm_fwd(dye) - D).max(1) < 1e-4) & (dye.min(1) >= -1e-9)
        lo = np.array([t[0][0] for t in self.nt_tab])
        hi = np.array([t[0][-1] for t in self.nt_tab])
        labs = []
        for LE in (LEc, LEl):
            a = self.layer_amount(LE)
            XYZ = self.adapt_to_display(self.medium_to_XYZ(
                10.0 ** (-(self.base_spec_C + a @ self.DYE_P_C))))
            lin = XYZ @ self.XYZ_to_P3.T
            lab = colour.XYZ_to_Lab(XYZ, d65)
            keep &= np.all((LE >= lo) & (LE <= hi), axis=1) & np.all((lin >= 0) & (lin <= 1), axis=1)
            keep &= (lab[:, 0] > 10.0) & (lab[:, 0] < 92.0)
            labs.append(lab)
        if keep.sum() < 3:
            print("constant-balance diagnostic: fewer than 3 supported series samples; not reported")
            return None
        Cc = np.hypot(labs[0][keep, 1], labs[0][keep, 2])
        Cl = np.hypot(labs[1][keep, 1], labs[1][keep, 2])
        print("constant-balance diagnostic (sheet series, %d supported samples in L* 10-92; a model "
              "comparison, no measured print behind it): C*ab max %.1f mean %.1f under the constant "
              "per-layer balance alone, max %.1f mean %.1f under the lock; the lock's chroma is the "
              "higher on %.0f%% of the samples"
              % (int(keep.sum()), Cc.max(), Cc.mean(), Cl.max(), Cl.mean(), 100.0 * (Cl > Cc).mean()))
        return float(Cc.max()), float(Cc.mean()), float(Cl.max()), float(Cl.mean())

    # ---------- raw (pre-calibration) paper exposure ----------
    def paper_logE_raw(self, Dnorm):
        """Normalized Status M density (D-min excluded) -> raw log10(E) per paper
        layer, BEFORE gray-balance.  This is the single source of the exposure
        computation used by BOTH the per-node pipeline and solve_gray_axis_lock."""
        D_od = self.input_to_od(Dnorm)
        dye_neg = self.invert_statusm(D_od)                              # (n,3)
        N = self.dmin_spec_C + dye_neg @ self.DYE_neg_C                  # (n, Nc)
        T_neg = 10.0 ** (-N)
        E = T_neg @ self.EXP_W.T                                        # (n,3)
        if self.cfg.flare:
            # veiling flare: light reaching the paper independent of the negative, as a
            # fraction of the open-gate (T=1) exposure.  Pre-lock by design -- see
            # PrintConfig.flare.  The open-gate exposure is the UNMASKED
            # sum_l(SENS_P_l * L_enl), not EXP_W: EXP_W carries exp_support, and
            # weighting flare by it makes a nominally uniform veil
            # channel-selective (a cyan deficit of 21%) -- reintroducing exactly
            # the cast this term is meant to model neutrally.
            open_gate = (self.SENS_P * self.L_enl).sum(1)
            E = E + self.cfg.flare * open_gate[None, :]
        return np.log10(np.clip(E, 1e-30, None))                        # (n,3)

    # ---------- gray-axis lock (per-channel full neutral tone curve) ----------
    def solve_gray_axis_lock(self):
        """Force ALL three paper layers onto a COMMON master neutral tone curve at
        every density (a true gray-axis lock), replacing the former two-point
        affine that only locked neutrality at two anchors.

        The master is the negative's own AVERAGED tonality (mean of the three
        balanced per-channel density curves), so no contrast is invented and
        highlights are not blown.  Result stored per channel as a monotone 1-D
        calibration (LEraw_l -> LEreq_l) applied globally in the pipeline.
        """
        cfg = self.cfg
        KK = np.linspace(cfg.k_lo, cfg.k_hi, cfg.n_cal)                 # (N,)
        neutral = self.neutral_input(KK)                                # (N,3) k*(1,1,1) + locus offset
        LEraw = self.paper_logE_raw(neutral)                           # (N,3) raw log10 E per layer

        # (3) balancing offset: neutral at K_MID -> the mid-gray anchor on every layer,
        # i.e. the per-layer exposures whose amounts give the anchor's equal Status A
        # density triplet
        LEmid = self.paper_logE_raw(self.neutral_input(cfg.k_mid))[0]  # (3,)
        self.d_anchor = self.mid_anchor_density()
        a_anchor = self.invert_statusA(np.full((1, 3), self.d_anchor) - self.Dbase)
        o = self.layer_logE(a_anchor)[0] - LEmid                       # (3,)
        self.o = o

        # (4) balanced per-layer amounts and the Status A density they produce
        Db = self.statusA_fwd(self.layer_amount(LEraw + o)) + self.Dbase   # (N,3)

        # (5) master neutral tone curve = mean over channels (data-preserving), clamped to
        # the density band ALL THREE layers can actually realise.  The three layers have
        # different D-min and D-max (Endura Premier: D-min 0.105/0.105/0.079, D-max
        # 2.757/2.525/2.443), so the unclamped mean runs past the weakest layer at both ends
        # -- at low k it asks for more than yellow's D-max, and inverting that extrapolates
        # off the shoulder.  A neutral can only be as dark as the shallowest layer's
        # D-max and as light as the densest layer's D-min; outside that the print correctly
        # clips to max black / paper white with all three layers still equal (so still
        # neutral), instead of breaking into colour.
        self.d_lo = max(float(d[0]) for d in self.hd_dens_inv)
        self.d_hi = min(float(d[-1]) for d in self.hd_dens_inv)
        Dtarget = np.clip(Db.mean(1), self.d_lo, self.d_hi)            # (N,)

        # (6) per-layer logE required to hit the neutral master at each KK: the amounts
        # of the equal-density triplet, each looked up on its layer's table
        Dtri = np.repeat(Dtarget[:, None], 3, axis=1)
        LEreq = self.layer_logE(self.invert_statusA(np.clip(Dtri - self.Dbase, 0.0, None)))
        self.visual_frac = 0.0
        self.black_rolloff_applied = False
        if cfg.neutral_basis == "visual":
            # True chromaticity-neutral ramp where it is reachable; equal-density elsewhere.
            self._black_floor_diag(Dtarget)
            rolloff = self._black_rolloff() if cfg.black_rolloff else None
            self.black_rolloff_applied = rolloff is not None
            LEv, ok = self._visual_neutral_LEreq(Dtarget, rolloff)
            LEreq = np.where(ok[:, None], LEv, LEreq)
            self.visual_frac = float(ok.mean())

        # (7) store monotone sample pairs (LEraw_l, LEreq_l); ensure strictly increasing
        self.LEraw_s = []
        self.LEreq_s = []
        for i in range(3):
            xr = LEraw[:, i]
            yr = LEreq[:, i]
            order = np.argsort(xr)
            xr = xr[order]
            yr = yr[order]
            keep = np.concatenate(([True], np.diff(xr) > 1e-12))       # dedupe non-increasing x
            xr, yr = xr[keep], yr[keep]
            # Enforce a MONOTONE map.  The visual-neutral basis and the master clamp can each
            # step LEreq backwards (worst observed -0.411 at the fallback boundary), and a
            # non-monotone calibration folds the LUT.  xr is ascending here, so yr must be
            # non-decreasing; accumulating the running maximum flattens any backward jump into
            # a plateau, which is the correct reading of it -- that region is clipping.
            self.LEraw_s.append(xr)
            self.LEreq_s.append(np.maximum.accumulate(yr))

    # ---------- mid-gray anchor ----------
    def mid_anchor_density(self):
        """Equal-layer Status A density that the K_MID neutral is anchored to.

        cfg.mid_anchor == "luminance": bisect for the density whose RENDERED luminance is
        cfg.y_mid, so mid-gray is placed by what it looks like rather than by a density
        number.  Y is monotone decreasing in density, so bisection is unconditional.
        "density" reproduces the historical behaviour (anchor straight at cfg.d_mid).
        """
        cfg = self.cfg
        if cfg.mid_anchor != "luminance":
            return float(cfg.d_mid)

        def Y_of(d):
            a = self.invert_statusA(np.full((1, 3), d) - self.Dbase)
            R = 10.0 ** (-(self.base_spec_C + a @ self.DYE_P_C))
            return float(self.medium_to_XYZ(R)[0, 1])

        lo = float(self.Dbase.max()) + 1e-3
        hi = float(min(d.max() for d in self.hd_dens_inv))
        for _ in range(48):
            mid = 0.5 * (lo + hi)
            if Y_of(mid) > cfg.y_mid:
                lo = mid
            else:
                hi = mid
        return 0.5 * (lo + hi)

    # ---------- visual-neutral gray-axis lock (print-film dyes) ----------
    def _solve_neutral_amounts(self, XYZ_target, iters=40):
        """Gauss-Newton: print dye amounts (>=0) whose medium->XYZ matches XYZ_target.
        Used to force the neutral ramp onto a true (D65-neutral) chromaticity."""
        ln10 = np.log(10.0)
        a = np.full((XYZ_target.shape[0], 3), 0.5)
        for _ in range(iters):
            # medium spectrum INCLUDES the spectral base (additive in density)
            R = 10.0 ** (-(self.base_spec_C + a @ self.DYE_P_C))       # (n, Nc)
            XYZ = (R * self.view_illum) @ self.CMF.T / self.Yw         # (n,3)
            r = XYZ - XYZ_target
            J = np.empty((a.shape[0], 3, 3))
            for j in range(3):
                dR = -ln10 * R * self.DYE_P_C[j][None, :]              # (n, Nc)
                J[:, :, j] = (dR * self.view_illum) @ self.CMF.T / self.Yw
            step = np.linalg.solve(J, r[:, :, None])[:, :, 0]
            a = np.clip(a - step, 0.0, 8.0)
        return a

    def neutral_floor_Y(self, L_lo=0.5, L_hi=6.0, iters=40):
        """Deepest luminance (relative to the medium white) of a chromaticity-
        neutral dye mix whose amounts lie inside every layer's amount table."""
        XYZw = self.medium_to_XYZ(np.ones((1, self.CGRID.size)))[0]

        def neutral_ok(L):
            target = (10.0 ** -L) * XYZw[None, :]
            a = self._solve_neutral_amounts(target)
            if not np.allclose(self.medium_to_XYZ(
                    10.0 ** (-(self.base_spec_C + a @ self.DYE_P_C))), target,
                    rtol=1e-6, atol=0.0):
                return False
            return all(self.nt_tab[i][1][0] <= a[0, i] <= self.nt_tab[i][1][-1]
                       for i in range(3))

        if not neutral_ok(L_lo):
            raise ValueError("no neutral mix at visual density %.2f" % L_lo)
        for _ in range(iters):
            mid = 0.5 * (L_lo + L_hi)
            if neutral_ok(mid):
                L_lo = mid
            else:
                L_hi = mid
        return 10.0 ** -L_lo

    def _equal_density_Y(self, Dtarget):
        """Luminance of the equal-Status-A-density triplet at each Dtarget."""
        Dtri = np.repeat(np.asarray(Dtarget)[:, None], 3, axis=1)
        a = self.invert_statusA(np.clip(Dtri - self.Dbase, 0.0, None))
        return self.medium_to_XYZ(10.0 ** (-(self.base_spec_C + a @ self.DYE_P_C)))[:, 1]

    def _black_floor_diag(self, Dtarget):
        """Neutral floor vs the equal-density master's darkest L, whatever
        cfg.black_rolloff says: black_rolloff_info and black_rolloff_required."""
        L_f = -np.log10(self.neutral_floor_Y())
        L_max = float(np.max(-np.log10(self._equal_density_Y(Dtarget))))
        L_k = L_f - (L_max - L_f)
        self.black_rolloff_info = {"L_floor": L_f, "L_max": L_max, "L_knee": L_k}
        self.black_rolloff_required = bool(L_max > L_f)

    def _black_rolloff(self):
        """Y -> Y map of cfg.black_rolloff for this master, or None when the master
        never runs below the neutral floor (needs _black_floor_diag first)."""
        bi = self.black_rolloff_info
        L_f, L_k = bi["L_floor"], bi["L_knee"]
        L_mid = -np.log10(self.cfg.y_mid)
        if not self.black_rolloff_required:
            return None
        if L_k <= L_mid:
            raise ValueError("black roll-off knee %.3f at or above mid-grey %.3f" % (L_k, L_mid))
        w = L_f - L_k

        def rolloff(Y):
            L = -np.log10(Y)
            return 10.0 ** -np.where(L <= L_k, L, L_k + w * np.tanh((L - L_k) / w))
        return rolloff

    def _visual_neutral_LEreq(self, Dtarget, rolloff=None):
        """Per-layer logE required so the neutral ramp renders D65-neutral at the
        density-lock's own luminance (preserves tonality, removes the dye cast)."""
        Nc = self.cfg.cgrid.size
        XYZw = self.medium_to_XYZ(np.ones((1, Nc)))[0]                 # Y=1, view-white chroma
        Dtri = np.repeat(np.asarray(Dtarget)[:, None], 3, axis=1)     # density-lock: equal per layer
        a_dl = self.invert_statusA(np.clip(Dtri - self.Dbase, 0.0, None))
        # medium spectrum INCLUDES the spectral base (additive in density)
        Y_t = self.medium_to_XYZ(
            10.0 ** (-(self.base_spec_C + a_dl @ self.DYE_P_C)))[:, 1]  # (N,) target luminance
        if rolloff is not None:
            Y_t = rolloff(Y_t)
        XYZ_target = Y_t[:, None] * XYZw[None, :]                      # neutral chroma at that Y
        a_star = self._solve_neutral_amounts(XYZ_target)              # (N,3) neutral dye amounts
        # An exactly-neutral rendering is not reachable everywhere: at the clamped max-black
        # end the three layers' unequal D-max makes it impossible, and the solve then clips a
        # dye amount and diverges (Endura: Cab* 92 at k=0.05 if used unguarded).  Report a
        # validity mask so the caller can fall back to the equal-density master there.
        ok = np.all((a_star > 1e-9) & (a_star < 8.0 - 1e-9), axis=1)
        for i in range(3):
            ok &= ((a_star[:, i] >= self.nt_tab[i][1][0]) &
                   (a_star[:, i] <= self.nt_tab[i][1][-1]))
        return self.layer_logE(a_star), ok

    # ---------- core: normalized Status M density -> reflectance / XYZ ----------
    def dnorm_to_reflectance(self, Dnorm):
        """Input [0,1]^3 normalized Status M density (D-min excluded) -> paper
        reflectance R on CGRID (n, Nc)."""
        Dnorm = np.atleast_2d(Dnorm)
        LEraw = self.paper_logE_raw(Dnorm)                            # (n,3) raw log10 E
        logE = np.stack([interp_lin(LEraw[:, i], self.LEraw_s[i], self.LEreq_s[i])
                         for i in range(3)], axis=1)                   # gray-axis-locked
        # printer lights: enlarger filtration, applied AFTER the lock so it is a deliberate
        # departure from the locked neutral rather than something the lock cancels out.
        pl = np.asarray(self.cfg.printer_lights, float)
        if pl.any():
            logE = logE + pl[None, :]
        a = self.layer_amount(logE)                                     # (n,3) paper dye amounts
        D_P = self.statusA_fwd(a) + self.Dbase                          # (n,3) Status A
        # medium spectrum INCLUDES the spectral base (additive in density)
        R = 10.0 ** (-(self.base_spec_C + a @ self.DYE_P_C))            # (n, Nc)
        return R, D_P, a

    def medium_to_XYZ(self, M):
        """Medium spectral quantity (reflectance R or transmittance T, both
        10^-D on CGRID) lit by the viewing illuminant -> XYZ, normalized so a
        unit medium (R=1 / T=1) under that illuminant gives Y=1."""
        return (M * self.view_illum) @ self.CMF.T / self.Yw             # (n,3), white -> Y=1

    # Back-compat alias (reflective callers).
    reflectance_to_XYZ = medium_to_XYZ

    def dnorm_to_linP3(self, Dnorm):
        R, D_P, a = self.dnorm_to_reflectance(Dnorm)
        XYZ = self.medium_to_XYZ(R)
        XYZ = self.adapt_to_display(XYZ)
        lin = XYZ @ self.XYZ_to_P3.T
        return lin, XYZ, D_P, a

    # ---------- chromatic adaptation: viewing white -> display (D65) white ----------
    def adapt_to_display(self, XYZ):
        """Adapt XYZ from the medium's VIEWING white to the display white (D65).

        The output space (Display P3) is D65-referred, so XYZ computed under a
        non-D65 viewing illuminant must be adapted or every colour inherits the
        illuminant's cast.  A projected print is viewed with the eye adapted to
        the projector white, so this models the observer, not a white-balance
        fudge.  No-op (identity matrix) when the viewing illuminant already IS
        D65 -- which is the reflective/Endura default, keeping it bit-identical."""
        if self._CAT is None:
            return XYZ
        return XYZ @ self._CAT.T


class EnduraPrintEngine(PrintEmulationEngine):
    """Kodak RA-4 reflective preset (Endura Premier unless `paper` names another
    KODAK_PAPERS key), tricolor exposure by default.

    Constructed with a PrintConfig whose fields equal the module-level Endura
    constants, plus tricolor=True unless an override sets it (tricolor=False is
    the white-light A/B reference).  Reads the module-global PAPER/NEG_* paths at construction time so callers
    that reassign them (e.g. compare.py does E.PAPER = pp) keep working.

    `stock` selects the NEGATIVE only; the paper is unchanged by it.  None or the
    default stock uses the module globals verbatim, preserving the reassignment
    behaviour above and keeping the default build byte-identical.  `paper`
    None reads the module-global PAPER the same way.
    """
    def __init__(self, stock=None, paper=None, **overrides):
        """overrides: further PrintConfig fields (A/B and diagnostics, e.g. tricolor=False)."""
        overrides.setdefault("tricolor", True)
        # Kodak papers print through the tricolor kernel only.
        overrides.setdefault("exposure_lines_nm", None)
        render = paper_render(DEFAULT_PAPER if paper is None else paper)
        overrides.setdefault("y_mid", render["y_mid"])
        overrides.setdefault("black_rolloff", render["black_rolloff"])
        spd = view_illuminant_spd(render["view_illuminant"])
        if spd is not None:
            overrides.setdefault("view_illuminant_spd", spd)
            overrides.setdefault("adapt_view_white_to_d65", True)
        paper_path = PAPER if paper is None else KODAK_PAPERS[paper][0]
        if render["medium_mode"] == "transmissive":
            overrides.setdefault("dw_nits", render["illuminator_nits"]
                                 * 10.0 ** -base_green_density(paper_path))
        neg_dye, neg_curves = ((NEG_DYE, NEG_CURVES) if stock in (None, NEG_STOCK)
                               else neg_paths(stock))
        super().__init__(PrintConfig(
            medium_mode=render["medium_mode"],
            neg_dye_path=neg_dye,
            neg_curves_path=neg_curves,
            statusm_path=STATUSM,
            statusa_path=STATUSA,
            cmfs_path=CMFS,
            print_medium_path=paper_path,
            **overrides,
        ))


# ================= serialization round-trip helper =================
def read_cube(path, size):
    vals = []
    for line in Path(path).read_text().splitlines():
        parts = line.split()
        if len(parts) == 3:
            try:
                vals.append([float(x) for x in parts])
            except ValueError:
                pass
    a = np.array(vals)
    if a.shape != (size ** 3, 3):
        raise ValueError("Unexpected cube payload %s" % (a.shape,))
    return a.reshape(size, size, size, 3).transpose(2, 1, 0, 3)


def trilinear(lut, pts):
    """Trilinear sample of a (S,S,S,3) LUT at pts in [0,1]^3 (engine/common/lut.py)."""
    return trilerp_unit(lut, pts)


def tetrahedral(lut, pts):
    """Tetrahedral sample, the scheme docs/resolve.md sets Resolve to."""
    return tetralerp_unit(lut, pts)


def report_paper_tables(eng, node, a, size):
    """Self-report of the per-layer amount tables over an emitted lattice: the
    neutral-scale solve residual (the one place a Status A inversion happens),
    how much of the lattice runs off the tables' digitised span (terminal-slope
    extension, register 16), and how much clips at zero amount."""
    print("paper tables: neutral-scale Status A solve over logE %.2f..%.2f (%d points), "
          "max |dD| %.1e; amount span per layer [C,M,Y] = %s"
          % (eng.nt_logE[0], eng.nt_logE[-1], eng.nt_logE.size, eng.nt_solve_max_resid,
             [(round(float(t[1][0]), 3), round(float(t[1][-1]), 3)) for t in eng.nt_tab]))
    LEraw = eng.paper_logE_raw(node)
    logE = np.stack([interp_lin(LEraw[:, i], eng.LEraw_s[i], eng.LEreq_s[i]) for i in range(3)], axis=1)
    off = (logE < eng.nt_logE[0]) | (logE > eng.nt_logE[-1])
    zc = (a <= 1e-12)
    print("  over the %d^3 lattice: layer logE outside the tables' span (extension engaged) "
          "[C,M,Y] = %s%%; amount clipped at zero [C,M,Y] = %s%%"
          % (size, np.round(100.0 * off.mean(0), 2).tolist(), np.round(100.0 * zc.mean(0), 2).tolist()))


def report_lock_nonaffinity(eng, k_lo, k_hi):
    """Print the lock's departure from a per-channel offset over [k_lo, k_hi]."""
    rows = eng.lock_nonaffinity(k_lo, k_hi)
    print("grey-axis lock over the printable window k in [%.3f, %.3f]: LEreq - LEraw per layer "
          "(mean / range) = %s logE; the mean is a constant per-layer offset, the range is the "
          "departure from a constant offset"
          % (k_lo, k_hi, "  ".join("%s %+.3f / %.3f" % (l, m, hi - lo)
                                   for l, (m, lo, hi) in zip(LAYERS, rows))))


PROBE_N = 5000          # random points for the interpolation probe
PROBE_SEED = 1          # seeded, so the reported figure is reproducible


def report_cube_fidelity(path, lut_mem, size, exact_fn, unit_scale=255.0):
    """Report a serialized print cube's fidelity as TWO distinct figures.

      * node quantization -- disk against the in-memory lattice, NODE FOR NODE.
        Because both are the same nodes, this can only ever be the six-decimal
        write-rounding floor (~3e-07). It catches a broken writer and nothing
        else; it is NOT an accuracy figure.
      * INTERPOLATION -- the cube READ BACK FROM DISK, trilinearly sampled at
        random points of its [0,1]^3 input domain (normalized Status M
        density), against the engine's own forward at those same points. This
        is the error a real LUT box delivers, and it is the number to quote.

    Also reported in 8-bit code values out of 255, the unit a reader can judge.
    """
    disk = read_cube(path, size)

    # Permanent indexing guard. read_cube ends in .transpose(2, 1, 0, 3), so an
    # axis-swapped interpolator would still produce a plausible-looking number.
    # Sampling at EXACT node coordinates must return those very nodes, to within
    # the write floor; if it does not, the indexing above is wrong.
    ax = np.linspace(0.0, 1.0, size)
    nodes = np.array(np.meshgrid(ax, ax, ax, indexing="ij")).reshape(3, -1).T
    node_err = float(np.max(np.abs(trilinear(disk, nodes) - disk.reshape(-1, 3))))
    assert node_err < 1e-6, (
        "cube axis order mismatch: interpolating %s at its own node coordinates "
        "missed the nodes by %.3e (expected <= the six-decimal write floor)"
        % (path.name, node_err))

    q = disk - lut_mem
    print("serialized %s: node quantization RMSE %.3e  max %.3e  "
          "(six-decimal write floor; not an accuracy figure)"
          % (path.name, float(np.sqrt(np.mean(q ** 2))), float(np.max(np.abs(q)))))

    pts = np.random.default_rng(PROBE_SEED).uniform(0.0, 1.0, (PROBE_N, 3))
    exact = np.asarray(exact_fn(pts), float)
    err = tetralerp_unit(disk, pts) - exact
    err_tri = trilerp_unit(disk, pts) - exact
    rmse = float(np.sqrt(np.mean(err ** 2)))
    mx = float(np.max(np.abs(err)))
    print("serialized %s: INTERPOLATION tetrahedral (deployment, docs/resolve.md) RMSE %.3e  max %.3e "
          "code value 0-1 (= %.2f / %.2f code values out of 255); trilinear RMSE %.3e  max %.3e "
          "(neither bounds the other; n=%d off-lattice points, seed %d)"
          % (path.name, rmse, mx, rmse * unit_scale, mx * unit_scale,
             float(np.sqrt(np.mean(err_tri ** 2))), float(np.max(np.abs(err_tri))),
             PROBE_N, PROBE_SEED))
    return rmse, mx


BLACK_END = 0.18                            # linear light of mid-grey, where the black subtraction ends


def paper_black(lin0):
    """The light b that the display cubes subtract: the lowest channel of the print at k = 0, linear Display P3.
    One amount for the three channels keeps a neutral neutral, and the lowest keeps every channel of that black at or above 0."""
    return float(np.min(np.clip(lin0, 0.0, None)))


def subtract_black(lin, b):
    """The paper's black b -> 0 in linear light, faded out by mid-grey: Y - b ((e - Y) / (e - b))^2 below e = BLACK_END, Y from e up.
    Value and slope agree at e; the slope is above 1 below it, so no tone at or above b merges with another."""
    lin = np.asarray(lin, float)
    return np.where(lin < BLACK_END, lin - b * ((BLACK_END - lin) / (BLACK_END - b)) ** 2, lin)


def restore_black(lin, b):
    """Inverse of subtract_black: the print with its paper's black. On a cube's output it is exact where no channel was clipped at 0;
    a clipped channel returns as b."""
    lin = np.asarray(lin, float)
    if b == 0:
        return lin
    s = BLACK_END - b
    u = (np.sqrt(s * s + 4.0 * b * np.maximum(BLACK_END - lin, 0.0)) - s) / (2.0 * b)
    return np.where(lin < BLACK_END, BLACK_END - u * s, lin)


BLACK_HEADER = "BLACK = paper black subtracted in linear light, faded out by mid-grey, Y - b ((0.18 - Y) / (0.18 - b))^2 below 0.18, b = %.8f"


def cube_black(path):
    """The b stamped in a display cube's header; 0 for a cube that carries the paper's own black."""
    with open(path) as f:
        for line in f:
            if not line.startswith("#"):
                break
            if line.startswith("# BLACK = paper black subtracted"):
                return float(line.rsplit("b =", 1)[1])
    return 0.0


def write_cube(path, lut, size, header_lines):
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w") as f:
        for h in header_lines:
            f.write("# %s\n" % h)
        f.write(cube_credit())
        f.write("LUT_3D_SIZE %d\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 1 1 1\n" % size)
        flat = lut.transpose(2, 1, 0, 3).reshape(-1, 3)     # R fastest
        for v in flat:
            f.write("%.6f %.6f %.6f\n" % (v[0], v[1], v[2]))


# ================= build + metrics =================
def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    # The pairing rule is enforced here, not merely documented: printing a
    # Fujifilm negative on Endura is a combination nobody ever ran, so it is
    # rejected by argparse rather than silently built.
    ap.add_argument("--stock", choices=ENDURA_STOCKS, default=NEG_STOCK,
                    help="NEGATIVE film stock to print (default: %s); the paper "
                         "is not stock-specific, but only the stocks paired "
                         "with Endura are accepted" % NEG_STOCK)
    ap.add_argument("--paper", choices=sorted(KODAK_PAPERS), default=DEFAULT_PAPER,
                    help="Kodak RA-4 paper (default: %s)" % DEFAULT_PAPER)
    args = ap.parse_args(argv)
    _, paper_token, paper_name, paper_sheet = KODAK_PAPERS[args.paper]
    outputs = paper_render(args.paper)["outputs"]
    neg = NEG_STOCKS[args.stock]
    neg_name = neg["display_name"]                  # e.g. "Portra 400"
    neg_prefix = cube_prefix(neg)                   # e.g. "Portra400"

    out_dir = PRINT_OUT
    eng = EnduraPrintEngine(args.stock, args.paper)
    eng.check_statusm_cube_offset(BUILDS / "monochrome" / "c41" / ("%s_StatusM.cube" % neg_prefix))
    kernel_header = [dye_stamp(eng.cfg.neg_dye_path), "EXPOSURE = tricolor: %.0f K lamp through WRATTEN 47B (proxy %s), 99, 25; "
                     "band weights B,G,R %s, balanced for equal lock offsets at K_MID"
                     % (eng.cfg.enlarger_K, eng.cfg.tricolor_blue,
                        np.round(eng.tricolor_weights, 4).tolist()),
                     "VIEW = %s illuminant, observer adapted (CAT02) to the D65 display white"
                     % paper_render(args.paper)["view_illuminant"],
                     "PRINT SUPPORT = colorimetry restricted to the dyes' measured %.0f-%.0f nm, "
                     "normalized to that support's white" % eng.print_support]
    print(kernel_header[0])
    print("tricolor band balance: lock offset spread %.1e logE after %d passes (tolerance %.0e)"
          % (eng.o_spread, eng.laser_balance_passes, LASER_BALANCE_TOL))
    print("=== C-41 -> RA-4 %s print-emulation engine ===" % paper_name)
    print("negative stock: %s" % neg_name)
    print("paper data: %s | %s" % (eng.paper_prov["source"], eng.paper_prov["status"]))
    print("input domain: normalized ISO Status M density [0,1]^3 = OD/%.2f, D-MIN EXCLUDED"
          % DMAX)
    for i, l in enumerate(LAYERS):
        print("  %-8s channel: sens peak %.1f nm, dye peak %.1f nm"
              % (l, eng.peak_sens[i], eng.peak_dye[i]))
    print("enlarger K = %.0f" % ENLARGER_K)
    print("negative spectral support: %.2f-%.2f nm, mode=%s ; paper exposure weight kept "
          "[C,M,Y] = %s" % (eng.neg_support[0], eng.neg_support[1],
                            eng.cfg.neg_support_mode,
                            np.round(eng.exp_weight_kept, 3).tolist()))
    print("gray-axis lock (all channels -> common master neutral tone curve at every density):")
    print("  basis=%s (chromaticity-neutral on %.1f%% of the calibration ramp, equal-density "
          "elsewhere)" % (eng.cfg.neutral_basis, 100.0 * eng.visual_frac))
    print("print-viewing support: %.0f-%.0f nm, mode=%s"
          % (eng.print_support[0], eng.print_support[1], eng.cfg.print_support_mode))
    if eng.cfg.neutral_basis == "visual":
        bi = eng.black_rolloff_info
        XYZb = eng.dnorm_to_linP3(eng.neutral_input(0.0))[1][0]
        XYZw = eng.adapt_to_display(eng.medium_to_XYZ(np.ones((1, eng.CGRID.size))))[0]
        duv = np.hypot(*(np.asarray(colour.xy_to_Luv_uv(colour.XYZ_to_xy(XYZb)))
                         - np.asarray(colour.xy_to_Luv_uv(colour.XYZ_to_xy(XYZw)))))
        print("  black (visual density below the medium white): neutral floor %.3f, "
              "equal-density master black %.3f; roll-off required %s, enabled %s, applied %s; "
              "ramp black %.3f, du'v' %.4f"
              % (bi["L_floor"], bi["L_max"], eng.black_rolloff_required, eng.cfg.black_rolloff,
                 eng.black_rolloff_applied, -np.log10(XYZb[1]), duv))
    print("  o [C,M,Y] (balancing offsets) = %s" % np.round(eng.o, 4).tolist())
    print("  mid-gray anchor: %s, K_MID=%.2f -> Status A density %.4f (target Y=%.2f)"
          % (eng.cfg.mid_anchor, K_MID, eng.d_anchor, eng.cfg.y_mid))
    print("  master neutral clamped to the band all 3 layers realise: D in [%.3f, %.3f]"
          % (eng.d_lo, eng.d_hi))
    print("  calibrated span k in [%.2f, %.2f], N=%d" % (K_LO, K_HI, N_CAL))
    D_mid_ach = eng.dnorm_to_reflectance(eng.neutral_input(K_MID))[1][0]
    print("  achieved print density @K_MID [C,M,Y] = %s (anchor %.4f)"
          % (np.round(D_mid_ach, 4).tolist(), eng.d_anchor))
    eng.report_sheet_neutral()
    eng.report_floor_loss()
    eng.report_constant_balance()

    # ---- neutral-axis ramp ----
    print("=== neutral-axis ramp: Dnorm = k*(1,1,1) (the Status M cube puts the sheet neutral there) ===")
    print("   k      DisplayP3(R,G,B)          chroma_err     Y")
    ks = np.arange(0.05, 0.601, 0.05)
    for k in ks:
        lin, XYZ, D_P, a = eng.dnorm_to_linP3(eng.neutral_input(k))
        rgb = np.clip(lin[0], 0.0, 1.0)
        m = max(abs(rgb.mean()), 1e-9)
        chroma = float(np.max(np.abs(rgb - rgb.mean())) / m)
        print("  %.2f   %-24s  %.4f       %.5f"
              % (k, np.round(rgb, 4).tolist(), chroma, float(XYZ[0, 1])))
    # which k lands mid-gray (linear P3 R~=G~=B~=0.18, i.e. 18% gray)
    kfine = np.linspace(0.02, 0.60, 400)
    linf, XYZf, D_Pf, af = eng.dnorm_to_linP3(eng.neutral_input(kfine))
    lin_mean = np.clip(linf, 0.0, 1.0).mean(1)
    j = int(np.argmin(np.abs(lin_mean - eng.cfg.y_mid)))
    k_mid = float(kfine[j])
    print("neutral input k reproducing mid-gray (linear P3 mean ~= %.2f): k=%.3f"
          % (eng.cfg.y_mid, k_mid))
    print("  -> linear P3 [R,G,B] = %s ; paper print density [C,M,Y] = %s (mean %.3f)"
          % (np.round(np.clip(linf[j], 0.0, 1.0), 4).tolist(),
             np.round(D_Pf[j], 4).tolist(), float(D_Pf[j].mean())))

    # ================= build 65^3 cubes =================
    SZ = 65
    ax = np.linspace(0.0, 1.0, SZ)
    node = np.array(np.meshgrid(ax, ax, ax, indexing="ij")).reshape(3, -1).T
    lin, XYZ, D_P, a = eng.dnorm_to_linP3(node)

    # ---- paper-side table use over the FULL emitted lattice ----
    report_paper_tables(eng, node, a, SZ)
    # same check on the input side, on the cube's own inputs (locus offset applied)
    D_od = eng.input_to_od(node)
    dye_in = eng.invert_statusm(D_od)
    mres = np.abs(eng.statusm_fwd(dye_in) - D_od)
    mclip = ((dye_in <= 1e-12) | (dye_in >= 8.0 - 1e-9)).any(1)
    print("Status M inversion residual |D| over the lattice: median %.3e  95th %.3e  max %.3e"
          "  (%.1f%% of nodes need an unrealizable negative-dye amount)"
          % (float(np.median(mres)), float(np.percentile(mres, 95)), float(mres.max()),
             100.0 * mclip.mean()))

    # ---- printable window: where the neutral ramp is between paper white and max black ----
    kf = np.linspace(0.0, 1.0, 501)
    Dn = eng.dnorm_to_reflectance(eng.neutral_input(kf))[1].mean(1)
    inside = (Dn > eng.d_lo + 0.02) & (Dn < eng.d_hi - 0.02)
    if inside.any():
        print("printable neutral window: Dnorm k in [%.3f, %.3f] (outside it the print clips to "
              "paper white / max black, as a real RA-4 print does)"
              % (float(kf[inside][0]), float(kf[inside][-1])))
        report_lock_nonaffinity(eng, float(kf[inside][0]), float(kf[inside][-1]))

    # gamut diagnostics (before clip)
    outside = 100.0 * np.mean(np.any((lin < 0.0) | (lin > 1.0), axis=1))
    print("=== gamut: %.2f%% of the 65^3 lattice outside Display-P3 [0,1] (pre-clip) ===" % outside)

    # ---- 9: Display P3 cube ----
    if "p3" in outputs:
        black = paper_black(lin[0])                     # node 0 is k = (0, 0, 0)
        enc_p3 = lambda v: colour.cctf_encoding(np.clip(subtract_black(v, black), 0.0, 1.0), function="sRGB")
        print("paper black subtracted: b = %.6f; print at k = 0 Y %.6f (L* %.1f); %.2f%% of nodes gain a channel at 0"
              % (black, XYZ[0, 1], 903.2963 * XYZ[0, 1] if XYZ[0, 1] < 0.008856 else 116.0 * np.cbrt(XYZ[0, 1]) - 16.0,
                 100.0 * np.mean(((lin > 0.0) & (lin < black)).any(1))))
        p3rgb = enc_p3(lin)
        lut_p3 = p3rgb.reshape(SZ, SZ, SZ, 3)
        CUBE_P3 = out_dir / "DisplayP3" / ("%s_%s_DisplayP3.cube" % (neg_prefix, paper_token))
        write_cube(CUBE_P3, lut_p3, SZ, kernel_header + [
            "%s (Status M density, D-min excluded) -> %s print -> Display P3" % (neg_name, paper_name),
            "Paper = %s (Status A); negative = %s surrogate-dye (register #8)" % (paper_sheet, neg_name),
            "INPUT  = normalized Status M density [0,1]^3 = OD/%.2f, D-MIN EXCLUDED" % DMAX,
            "         (chain AFTER %s_StatusM.cube; sole C-41 delivery route)" % neg_prefix,
            "OUTPUT = Display P3 (D65), sRGB-encoded, clipped [0,1]",
            BLACK_HEADER % black,
            "GRAY BALANCE = full per-channel gray-axis lock: all channels pulled onto the",
            "         mean neutral tone curve at every density, replacing the two-point affine",
        ])
        def f_p3(P):
            return enc_p3(eng.dnorm_to_linP3(P)[0])

        report_cube_fidelity(CUBE_P3, lut_p3, SZ, f_p3)
        print("wrote %s" % CUBE_P3.relative_to(ROOT))

    # ---- P3-D65 PQ cube (a paper whose PAPER_RENDER outputs name "pq") ----
    if "pq" in outputs:
        nits = eng.cfg.dw_nits
        L_cd = np.clip(lin, 0.0, None) * nits
        pqrgb = pq_encode(L_cd)
        lut_pq = pqrgb.reshape(SZ, SZ, SZ, 3)
        CUBE_PQ = out_dir / "P3D65_PQ" / ("%s_%s_P3PQ.cube" % (neg_prefix, paper_token))
        write_cube(CUBE_PQ, lut_pq, SZ, kernel_header + [
            "%s (Status M density, D-min excluded) -> %s print -> P3-D65 PQ" % (neg_name, paper_name),
            "Paper = %s (Status A); negative = %s surrogate-dye (register #8)" % (paper_sheet, neg_name),
            "INPUT  = normalized Status M density [0,1]^3 = OD/%.2f, D-MIN EXCLUDED" % DMAX,
            "         (chain AFTER %s_StatusM.cube; sole C-41 delivery route)" % neg_prefix,
            ("OUTPUT = P3-D65 primaries, ST2084/PQ transfer; paper white = %.0f nits (BT.2408)" % nits
             if eng.cfg.medium_mode == "reflective" else
             "OUTPUT = P3-D65 primaries, ST2084/PQ transfer; backlit base = %.1f nits, an estimate: "
             "%.0f (%s) x 10^-%.3f (Status A green base as transmission "
             "proxy); mid-grey (K_MID, Y %.2f of base) = %.2f nits"
             % (nits, paper_render(args.paper)["illuminator_nits"],
                paper_render(args.paper)["illuminator_name"],
                base_green_density(eng.cfg.print_medium_path),
                eng.cfg.y_mid, nits * eng.cfg.y_mid)),
        ] + ([
            "BLACK = neutral roll-off: below visual density %.3f under the base the ramp eases"
            % eng.black_rolloff_info["L_knee"],
            "         toward the deepest neutral the dyes reach (%.3f), never the equal-density cast"
            % eng.black_rolloff_info["L_floor"],
        ] if eng.black_rolloff_applied else []) + [
            "GRAY BALANCE = full per-channel gray-axis lock: all channels pulled onto the",
            "         mean neutral tone curve at every density, replacing the two-point affine",
        ])
        def f_pq(P):
            return pq_encode(np.clip(eng.dnorm_to_linP3(P)[0], 0.0, None) * nits)

        report_cube_fidelity(CUBE_PQ, lut_pq, SZ, f_pq)
        print("wrote %s" % CUBE_PQ.relative_to(ROOT))


if __name__ == "__main__":
    main()
