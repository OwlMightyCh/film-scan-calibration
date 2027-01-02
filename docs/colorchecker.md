# ColorChecker calibration

`engine/colorchecker/colorchecker_calibration.py` fits the controls of a
Resolve DCTL chain to one ColorChecker Classic frame of a scanned roll. The
roll is a set of anchored linear EXRs from the converters
([README](../README.md#scanning-a-roll)). The stock chooses the route:

- **C-41 print route.** The tool sets three nodes: `Density Crosstalk.dctl`
  (slopes), `Print Adjustment.dctl` (Gamma, Gain R/G/B) and an optional second
  `Density Crosstalk.dctl` (a colour matrix).
- **ECN-2 ADX16 route.** The tool fits Trim R/G/B of
  `Printer Lights ADX.dctl`, scored after the Academy ADX16 decode.

Reversal stocks have no route.

## Scope

The tool performs **experimental model matching**. Its target is the engine's
model of the stock under the declared light. The C-41 colour matrix has another
target, the published colours of a real chart. No part of the C-41 chain has a
measured check. On ECN-2, the one comparison against measured negatives (the
Academy's Annex C matrices for 5207 and 5219) tests the dye spectra, the mask
and the responsivity tables along the neutral series. It tests no part of the
scan side or of the chart fit. Every fitted value is a **candidate
correction**, conditional on the chart's light and exposure, the scanner and
the stock model. The fit cannot tell a processing error from an error in the
stock model, the scanner or the anchor.

## Method of the C-41 route

One run gives three nodes, in this order between the Status M table and the
print table:

1. **`Density Crosstalk.dctl`, Hold Neutral Off, Layer Basis Off**: three slopes.
2. **`Print Adjustment.dctl`**: Gamma, Gain R/G/B and Locus Stock.
3. **`Density Crosstalk.dctl`, Hold Neutral On, Layer Basis Off**: the colour
   matrix, in the six off-diagonal sliders. **This node is optional.** Leave it out
   to keep the greys correction alone.

`Print Shadows.dctl` follows these nodes, directly before the print table, with its Paper
set to the paper of that table ([resolve.md](resolve.md#deep-shadows-on-a-display)). It is
a display rendering choice. The fit, the scores and the previews leave it out.

The print table subtracts its paper's black below mid-grey, and that stays in the fit of the matrix and in every score
below, because the matrix is fitted to the table as delivered. The published chart colours keep their own
light. A perfect print of the chart would therefore score about 0.3 mean dE2000 on the 18 colours, 0.9 at most, and
1.0 to 1.3 on the black patch. The three slopes and the gains do not depend on it.

Nodes 1 and 2 bring the roll's greys to the stock's model. They correct the roll.
Node 3 brings the chart's colours, as printed, towards the colours of a real
chart. It is a rendering choice, like the colour correction in the software of a
minilab. An enlarger has no such step, so a print table with node 3 departs from
the emulation of a darkroom print.

The two targets need two crosstalk nodes. Node 1 must move the greys, and Hold
Neutral would cancel its slopes. Node 3 must keep them, and it needs Hold Neutral.
Locus Stock is a curve between the two that acts at every Gamma other than 1 and
every Gain other than 0.

### Greys: nodes 1 and 2

1. **Measurement.** A homography from four corner patches (1, 6, 19, 24)
   places 24 windows. The median scanner density of each window passes
   through the camera's Status M table.
2. **Target.** A spectral exposure model of the chart
   (`engine/colorchecker/chart_model.py`) drives the stock's
   sheet model (`engine/c41/sheet_model.py`), with its signed dye curves, through the same Status M table.
   Each layer's exposure is taken relative to that layer's exposure of
   Neutral 5, so the target is white-balanced on Neutral 5 under the declared
   spectrum. One common log exposure, solved on the measured Neutral 5 green
   density, places the chart; it is the same in every light case. The
   model's Neutral 5 must lie inside the sheet's support and the table
   domain and need no negative dye amount, or the case fails. Target and
   measurement pass through the same Print Adjustment master. Film contrast in
   Gamma (item 5) is the one exception: the target then keeps the first Gamma.
3. **Fit.** One stage, G1, solves the three slopes and Gain R/G/B by bounded least
   squares on density. It compares patches 19 to 23 (white to Neutral 3.5) with
   the target after node 2, before the clamp. No colour patch enters: the film
   separates colours more than the model does, so a fit to the model's colours
   lowers the saturation of the whole roll. The ranges and steps come from both
   DCTLs: slopes 0.8 to 1.2, Gain R/G/B ±0.25 (±0.825 D). Values are rounded to the
   0.001 step and evaluated again.
4. **Black stays out.** Patch 24 sits in the toe, where the model departs from the
   scanned rolls.
5. **Gamma.** Without `--gamma` it is 1.00 on every paper, the start value of
   `Print Adjustment.dctl`. This is a viewing choice, judged by eye and measured
   nowhere. `--gamma` overrides it.
   Gain R/G/B act after Gamma, so they belong to the Gamma of the fit. For
   another Gamma multiply them by new Gamma / fitted Gamma. The fitted Gamma is
   the one the report lists for node 2. This lands within 0.002 of a refit from
   0.60 to 1.50 on five rolls. Left as they are, they shift the worst
   Fujifilm 400 grey by 2.2 dE2000 at 0.80.
   **Film contrast in Gamma.** A film with more contrast than the model needs slopes
   below 1. When one of them reaches the lower limit, Gamma falls in 0.01 steps until
   all three slopes lie inside their range, and it carries part of the film's contrast.
   The target keeps the first Gamma, so the print keeps its contrast. The
   report names both values (CONTRAST_IN_GAMMA). On the
   second Portra 160 roll Gamma goes from 1.00 to 0.90 and the slopes from 0.82, 0.73
   and 0.76 to 0.904, 0.809 and 0.845. This part of Gamma belongs to the roll, as the
   slopes do: start every frame from the fitted Gamma. The values hold for a chart in
   even light, normally exposed, on a roll with a good anchor. A shadow on the dark
   patches of the chart, or an underexposed chart, has the same effect as film contrast.
   Three frames get no such help and stop at SLOPE_LIMIT:
   - a frame that needs Gamma below 0.8 of its first value. Gamma then takes no more
     than one slope may, and the two together correct up to 1.56 times the model's
     contrast.
   - a frame that needs more Gain R/G/B than the sliders have, because the cast then
     pulls the slopes.
   - a slope at the upper limit, because glare on the chart looks like that.
6. **Result.** The report always gives G1, beside S0 (no correction, at the first Gamma). At least four
   of the five greys must be usable, or the run stops. The mean dE2000 of all
   patches compares the film with the model, and the film's stronger colour
   separation stays in it: read the greys. Held-out scores are leave-one-out;
   Neutral 5 anchors the target and is never held out, so every held-out score is
   conditional on that anchor and the model.
7. **Light scenarios.** Refits over 12 daylight cases (two reference spectra
   sets, D50/D55/D65, two short-wave cut-offs), compared on the patch set
   common to every case. Any other declared light gives four cases: the two
   spectra sets and the two cut-offs. The spread is a scenario sensitivity. It
   is not a bound.
8. **Guards and flags.** Neutral 5 admissibility (abort), NO_DATA,
   NONPOSITIVE, CLIPPED, EXCLUDED, WINDOW_OUTSIDE, QUADRANT_SPREAD, N5_SPREAD,
   OUTSIDE_SUPPORT, OUTSIDE_CUBE, NEGATIVE_AMOUNT, AT_LIMIT, SLOPE_LIMIT,
   CONTRAST_IN_GAMMA, BRACKET_SPREAD, LOO_GAP, INPUT_CLIP, SCENARIO_INCOMPLETE, UNMEASURED_BAND,
   MATRIX_UNAVAILABLE, COMPILED_CHECK_SKIPPED (no C compiler) and, at a master
   other than Gamma 1 and Gain 0, LOCUS_FALLBACK. QUADRANT_SPREAD marks a
   patch whose quadrant medians differ by more than 0.02 D, and N5_SPREAD
   marks the same on Neutral 5. SLOPE_LIMIT marks a slope at its limit: the greys of
   the frame differ from the model by more than the slider corrects. The report and
   the terminal then say not to enter the values. The Gold 200 chart frame is one
   case: its red density needs a slope near 1.27, and green and blue stay near 1.
   BRACKET_SPREAD allows 0.02 on the slopes and
   0.02 D on Gain R/G/B. The report states each layer's
   share of exposure outside 380-700 nm. The roll pass skips the D-min, D-max
   and plain frames, and lists frames whose anchor, shutter or ISO differ from
   the chart frame's.
9. **Untraced sensitivity band (chosen prior).** Three of the four Fuji
   sheets (Fujifilm 200, Fujifilm 400, Superia Premium 400) draw their
   sensitivity curves from 400 nm inside a frame that starts near 380 nm;
   each file records the start (`curves_drawn_from_nm`). Their yellow curve
   begins there at 50%, 50% and 25% of its peak, so 380-400 nm carries no
   data. A curve counts only when it starts within 2 nm of the drawing start
   at 10% of its peak or more. Every C-41 curve traced through the band falls
   in it: eight stocks (Ektar 100, Fujicolor 100, Gold 200, Portra 160, 400
   and 800, Pro Image 100, Ultramax 400; seven Kodak and one Fuji) reach
   0.107 to 0.337 of their 401 nm value at 380 nm, median 0.142, the mark of
   the UV-absorbing top layer. Fujicolor 100 is traced from 381 nm, so its
   ratio is the 381 nm value held 1 nm. The model fills the band with the
   first traced value times the median fall-off, chosen on this physical
   ground and never by manufacturer, and flags it (UNMEASURED_BAND). Under
   D55 the band then carries 4.22% of the yellow exposure on Fujifilm 200 and
   400 and 1.97% on Superia Premium 400, against 8.20%, 8.21% and 3.91% under
   a flat hold. The 400 nm cut-off cases remove 380-399 nm of it.
10. **Alternatives through the fit.** Each run solves the central target
    again under each alternative treatment of sensitivity or reflectance
    outside the traced span, refits G1, and reports the
    target shift and each control's shift against the same refit of the
    central target. BRACKET_SPREAD flags a group whose control spread exceeds
    the limit. The groups:
    - *Untraced band* (above): zero, the references' lowest and highest
      ratio, flat hold.
    - *Short-wave tail*: per layer, the band from 380 nm to the first traced
      sample, zero in the model, filled with the fleet cap: the layer's edge
      value times the highest ratio any other C-41 stock traces there, capped
      at 1, zero where no stock traces it. No slope extrapolation.
    - *Long-wave tail*: every layer above its last traced sample, the same
      way.
    - *Below 380 nm*: each patch's reflectance below 380 nm held at its own
      380 nm value, at lens transmission 1, with the traced sensitivity and
      the light extended below 380 nm (both routes). ColorChecker patches
      lose reflectance toward the UV, so this is the upper extreme.

    At a 0.52 D anchor through the Minilab table, with a synthetic frame equal to the
    model, the largest target shift (max dE2000) and control shift of G1:

    | Alternative | Fujifilm 200 | Superia Premium 400 |
    |---|---|---|
    | untraced band: zero | 0.30; Yellow Slope +0.006 | 0.19; +0.004 |
    | untraced band: references' lowest / highest | 0.07 / 0.12; Yellow Slope +0.002 / -0.003 | 0.05 / 0.07; +0.001 / -0.002 |
    | untraced band: flat hold | 0.30; Yellow Slope -0.007 | 0.19; -0.004 |
    | short-wave tail, cyan | 0.99 (cyan patch); Cyan Slope -0.002 | 0.83; -0.002 |
    | short-wave tail, magenta | 0.70 (purplish blue patch); Magenta Slope -0.001 | 0.36; -0.001 |
    | long-wave tail | 0.11; below 0.001 | 0.12; below 0.001 |

    Every spread stays within the 0.02 limit, because the greys reflect almost evenly
    and the alternatives act mainly on the colours. The tails stay at zero in the
    model: a non-zero prior would desaturate a model that the film already
    out-saturates. On Gold 200 every alternative moves the target by 0.12 dE2000 at
    most and G1 by 0.001.
    Below 380 nm the target moves by 0.15 dE2000 at most on 250D (0.09 on 500T
    under A, 0.05 on 50D) and the trims do not move.

    The ECN-2 route reports the same short-wave and long-wave tail
    alternatives. Its fleet cap takes the other three Vision3 stocks as
    references. On a synthetic chart under each stock's balance light, the
    tails move the target by 0.87 dE2000 at most on 50D (magenta short-wave
    tail), 0.43 on 200T (magenta), 0.34 on 500T (long-wave tail) and 0.06 on
    250D (cyan). With a known printing-density fault on the frame, the
    recommended grey trims (S1) do not move under any tail.
11. **Compiled check.** Both DCTLs compile with `cc`. The usable patches run
    through them, and the result must agree with the Python emulation within
    1e-5.

### Colour separation: information only

The report ends its settings with one line on how strongly the film separates colours.
No setting, flag or recommendation reads it.

- **Measure.** Each channel's scanner density is read through the grey scale of the same
  frame, which gives an equivalent exposure and removes cast and contrast. The spread of a
  patch is its largest minus its smallest channel exposure. The figures are medians over
  the colour patches that lie inside the grey scale and that the model spreads by more
  than 0.1 log10 exposure. Greys 19 to 23 and eight such patches must be usable. Black
  joins the grey scale when it is usable.
- **Against the model.** 1.0 is a film that behaves as the model. The model leaves out
  interimage.
- **Against a film without dye overlap.** This second reference is the exposure of the
  three layers themselves. Positive overlap between the dyes can only lower a film below
  it, so a film above 1.0 has a mechanism that drives the layers apart.
- **Causes stay open.** Interimage and over-correction by the orange mask both act in this
  direction. The process and a fault common to every roll, such as the sensitivity data or
  the chart spectra, can add to it. One chart frame cannot tell them apart.

| Chart frame | Against the model | Against no overlap | Patches above 1.0 on the second figure |
|---|---|---|---|
| Portra 160 | 1.57 | 1.22 | 18 of 18 |
| Portra 160, second roll | 1.53 | 1.20 | 18 of 18 |
| Portra 800 | 1.42 | 1.25 | 16 of 18 |
| Gold 200 | 1.48 | 1.19 | 16 of 17 |
| Fujifilm 400 | 1.83 | 1.15 | 17 of 18 |
| Superia Premium 400 | 1.36 | 1.16 | 16 of 17 |

Daylight from D50 to D75 or light source A moves the first figure by 0.04 at most. Without the black patch
Fujifilm 400 falls from 1.83 to 1.52, on five patches. The report of the
macOS app carries the same line.

### Colour matrix: node 3

- **Target.** The matrix minimises the dE2000 of patches 1 to 18 against the
  published colours of a real ColorChecker (BabelColor average) under D50, adapted
  to the display white as the print is. The fit sees them through the print table,
  with nodes 1 and 2 on. It describes scene colours and isolates no processing
  error.
- **Place.** Node 3 stands after node 2. Hold Neutral keeps an exact
  R = G = B only, and Gain R/G/B balances the greys. Ahead of node 2 the matrix
  would turn those gains into a cast. The film's own greys lie slightly off
  R = G = B, so the matrix moves them: 0.3 to 1.7 dE2000 on the
  Fujifilm 400 frame (0.4 to 2.0 with the SP-3000 table). On Portra Endura it moves them
  0.2 to 0.8 on the two Portra 160 rolls, 0.4 to 0.6 on Portra 800 and 0.1 to 2.1 on Gold 200.
  On Endura Premier the most is 1.7, 1.1 and 3.0. A matrix that strengthens colours
  strengthens this tint of the greys too: their mean chroma rises from 2.0 to 2.7 on
  Fujifilm 400 (1.8 to 2.6 with the SP-3000 table). It falls on every Kodak frame: on
  Portra Endura from 3.3 to 2.8 on both Portra 160 rolls, from 2.7 to 2.4
  on Portra 800 and from 2.7 to 2.3 on Gold 200, on Endura Premier to 2.1, 1.8 and 1.9.
- **Scope.** A matrix belongs to its own roll as scanned and to its own print table.
  A roll without a chart uses the table without a matrix.
- **Tables.** A run on Portra Endura, the paper of the tool's window for a Kodak stock,
  fits a second matrix for Endura Premier. The two differ by up to 0.11 on a slider, so
  each belongs to its own print table. A Fujifilm stock is fitted for both minilab tables in one run,
  this project's scanner (`_Minilab_`) and the SP-3000 light (`_MinilabSP3000_`).
  Nodes 1 and 2 are the same for both tables of a stock.
- **Files.** The run writes `matrix.json`, and `matrix_premier.json` for Endura Premier
  or `matrix_sp3000.json` for the SP-3000 table, beside `report.json`. `engine/colorchecker/colour_matrix.py
  <report.json>` fits the matrix again from the report's patches, with
  `--strength`, `--gamma`, and `--scanner premier` or `--scanner sp3000` for the second table.
- **Strength.** `--strength` scales the six sliders between 0 and 1 (default 1).
- **Gamma.** The matrix belongs to the Gamma of the fit. `--gamma` fits it at another
  Gamma: node 1 keeps its slopes, and Gain R/G/B follow Gamma as in item 5 above.
  Kept at another Gamma, the matrix loses this much mean dE2000 against such a fit:

  | Chart frame, fitted at | 0.80 | 1.00 | 1.20 |
  |---|---|---|---|
  | Fujifilm 400, 1.00 | 0.04 | - | 0.03 |
  | Fujifilm 400, SP-3000 table, 1.00 | 0.05 | - | 0.07 |
  | Portra 160, 1.00 | 0.7 | - | 0.4 |
  | Portra 160, Endura Premier, 1.00 | 0.5 | - | 0.2 |
  | Portra 160, second roll, 0.90 | 0.2 | 0.2 | 0.8 |
  | Portra 160, second roll, Endura Premier, 0.90 | 0.1 | 0.1 | 0.4 |
  | Portra 800, 1.00 | 0.9 | - | 0.4 |
  | Portra 800, Endura Premier, 1.00 | 0.6 | - | 0.3 |
  | Gold 200, 1.00 | 0.5 | - | 0.2 |
  | Gold 200, Endura Premier, 1.00 | 0.2 | - | 0.1 |

- **Colour trims.** Add a colour trim to Gain R/G/B, on top of the calibrated
  values. It passes through the matrix, which turns its hue slightly, so set it by
  eye with node 3 on.
- **`MATRIX_UNAVAILABLE`.** The chart gives no matrix: fewer than 12 usable colour
  patches, an exposure outside the print's range, or a print table that is not on
  disk. Nodes 1 and 2 stay valid.
- **`CHART_LIGHT`.** A chart in tungsten light gives a matrix that also corrects
  for that light. Use a chart frame in daylight.
- **`NO_CLEAR_GAIN`.** Each colour patch is left out once and predicted by a
  refit. The notice appears when the matrix does not improve on the plain table
  there by 0.25 dE2000 and by two standard errors. The values are still given.
- **`AT_LIMIT`.** A matrix slider ends at its ±0.3 limit, so the matrix stops short
  of its best fit. The values are valid. Several sliders do this on the
  Fujifilm 200 frame.
- **`SLOPE_LIMIT`.** A slope ends at its limit, so the values of every node may be
  unreliable. A chart frame in even light corrects this.

Mean dE2000 of the colour patches against the real chart:

| Chart frame | Plain table | Matrix | Matrix, left-out patches |
|---|---|---|---|
| Portra 160, Portra Endura | 5.0 | 3.9 | 4.5 (`NO_CLEAR_GAIN`) |
| Portra 160, Endura Premier | 8.3 | 6.1 | 6.9 |
| Portra 160, second roll, Gamma 0.90, Portra Endura | 4.9 | 3.8 | 4.4 (`NO_CLEAR_GAIN`) |
| Portra 160, second roll, Gamma 0.90, Endura Premier | 7.8 | 5.5 | 6.4 |
| Portra 800, Portra Endura | 5.0 | 3.4 | 3.9 |
| Portra 800, Endura Premier | 7.8 | 5.2 | 5.9 |
| Gold 200, Portra Endura | 8.0 | 5.7 | 6.6 (`SLOPE_LIMIT`) |
| Gold 200, Endura Premier | 11.0 | 8.4 | 9.6 (`SLOPE_LIMIT`, `NO_CLEAR_GAIN`) |
| Fujifilm 400 | 10.1 | 8.6 | 9.8 (`NO_CLEAR_GAIN`) |
| Fujifilm 400, SP-3000 table | 10.4 | 8.8 | 10.2 (`NO_CLEAR_GAIN`) |
| Fujifilm 200 (glare on the chart) | 18.3 | 16.9 | 18.1 (`SLOPE_LIMIT`, `NO_CLEAR_GAIN`, `AT_LIMIT`) |
| Fujifilm 200, SP-3000 table | 18.8 | 17.1 | 17.9 (`SLOPE_LIMIT`, `NO_CLEAR_GAIN`, `AT_LIMIT`) |

Endura Premier is the paper with more contrast, and its prints lie further from the chart
than those of Portra Endura on the same frame.

Four chart frames without a flagged slope have gone through this fit, two of Portra 160
and one each of Portra 800 and Fujifilm 400. On Portra Endura the gain on left-out patches
passes the `NO_CLEAR_GAIN` rule on Portra 800 only, by a small margin: 1.09 dE2000, where two
standard errors are 0.96. On Endura Premier it passes on all three Portra frames: 1.38, 1.39 and
1.94, where two standard errors are 1.07, 1.03 and 1.11. On Fujifilm 400 it does not pass. The
Portra 800 chart carries N5_SPREAD
(0.029 D) and BRACKET_SPREAD on the cyan and yellow slopes (0.040 and 0.042). Pro 400H has both minilab tables and no calibration, because it has no
sensitivity data.

## Method of the ECN-2 ADX16 route

The route follows the shipped chain from the anchored EXR: `Preshaper
3.3.dctl`, `Vision3 to ADX16.cube` of the camera (tetrahedral), then
`Printer Lights ADX.dctl`, then the ADX (16-bit) input transform into ACES. The trims are
densities, so the same values serve the ADX10 chain.

In Resolve, set `Locus Stock`, `Exposure` and `Grey Lift` of that node to the values in
the report, then enter the three trims. Afterwards correct the exposure of each frame
with `Exposure`. When the project uses an ACES 1.0 output transform, run the tool with
`--grey-lift aces1`.

1. **Measurement.** The window medians pass through the camera's ADX16 table
   to ADX16 code values.
2. **Target.** The spectral exposure model drives the Vision3 scene engine's
   forward model: the stock's layer sensitivities, its neutral-series amount
   tables and its own dye set, scanned with the SSF named in the table's
   header. The model's scanner density passes through the same table. Each
   layer's exposure is taken relative to that layer's exposure of Neutral 5,
   so the target is white-balanced on Neutral 5 under the declared spectrum.
   One common log exposure, solved on the measured Neutral 5 green printing
   density, places the chart. The model's Neutral 5 must then lie inside the
   layer supports and the table domain and need no negative dye amount, or
   the case fails. Target and measurement pass through the same Exposure,
   Grey Lift and Locus Stock, with the stock's grey trims when Locus Stock is set.
3. **Fit.** Bounded least squares on per-patch dE2000 after the Academy
   decode (ACES2065-1 to XYZ by Bradford adaptation, CIELAB with a D65
   white). The grey trims and neutral series are parsed from the DCTL; the grey
   trims are checked against its legend. With Locus Stock
   set, a trim acts as the node applies it: a shift of exposure along the
   stock's neutral series, worth its density at mid-grey.
4. **Stages.** S0 no correction; S1 Trim R/G/B on the greys (a grey-patch
   frame model match); S2 Trim R/G/B on all patches. An experimental,
   unpublished crosstalk node adds further stages with `--crosstalk`; a
   checkout without that node stops at the option with a message.
5. **Flags.** The shared flags, with OUTSIDE_CUBE for a target whose scanner
   density leaves the table domain, NEGATIVE_AMOUNT for a target that needs a
   negative dye amount (the signed toe amounts of the scene model), and
   LOCUS_FALLBACK for a patch with a channel whose input or destination lies
   beyond the ends of the neutral series while Exposure or Grey Lift moves the picture. Printer Lights has no output
   clamp, so INPUT_CLIP does not apply.
6. **Compiled check.** `Printer Lights ADX.dctl` compiles with `cc`, and the
   usable patches must agree with the Python emulation within 1e-5 D of
   printing density.
7. **Report.** The settings table and the Resolve chain; the N5 exposure in
   stops from the model's mid-grey; each layer's share of exposure below
   380 nm, which every light case leaves out (yellow: 0.51% on 50D, 1.75% on
   250D, 1.46% on 500T under D55), with its effect in the alternatives table
   (C-41 method, item 10). A layer with no traced sensitivity below 380 nm
   reads "untraced": every layer of 200T, and the cyan and magenta layers of
   the other stocks. The alternatives table also gives the effect of the
   sensitivity tails beyond each traced curve; per-patch printing densities; and previews through
   a plain Reinhard curve, which is not the ACES Output Transform.
8. **Two answers.** The fitted trims are a frame model match: they make the
   frame resemble the model through the chain. The Neutral 5 neutral trims,
   a diagnostic, are the Trim R and Trim B (Trim G at 0) that make the
   measured Neutral 5 decode with equal AP0 channels: the DCTL's "known
   neutral at normal exposure". The report gives the a* and b* the entered
   (rounded) values produce. At normal exposure, Exposure 0, Grey Lift Off and
   Locus Stock set, the model's own Neutral 5 decodes within 0.26 of neutral in a* and b*
   on the camera builds checked, and within 1.35 with Grey Lift on ACES 2, where the
   decode itself leaves a small cast. The decode puts the model's other greys off
   neutral, by up to 6.5 in b* at white and black, so only Neutral 5 serves as
   the known neutral.

## Use

The tool runs from a checkout of the project and needs three things:

- **The tables**, in `builds/`. Unpack the camera's archive from the
  [release](../../../releases/latest) there and, for a C-41 stock, `print.7z`.
  Each archive holds one folder: `tar -xf <archive>.7z -C builds`. The DCTLs
  come with the checkout, in `dctl/output/`.
- **Python packages**: `numpy`, `scipy`, `colour-science`, `OpenEXR` and
  `matplotlib`. The windows use the native macOS backend of `matplotlib`. The
  command-line form opens no window.
- **An anchored roll**, written by one of the project's converters or by the
  app. The tool stops on a chart frame with no roll anchor in its header.

Photograph the chart in even light, turned so that no sun reflects off its
surface. Glare on the greys lowers their contrast, and the fit answers with
slopes above 1, up to the 1.2 limit (SLOPE_LIMIT). Slopes from such a frame add
contrast to the whole roll.

From a scan roll folder:

```
python3 "<repo>/engine/colorchecker/colorchecker_calibration.py"
```

1. Window 1: pick the ColorChecker frame.
2. Window 2: drag the four handles onto the centres of patches 1, 6, 19 and
   24. Scroll to zoom; drag empty space to pan; Rotate and Flip fix a turned
   chart. The status line turns green when the grey column runs the right
   way.
3. Choose the stock, the camera and the light, then press Run. A C-41 paper
   follows the registry (Kodak to Portra Endura, Fuji to Minilab); a
   Vision3 stock takes the ADX16 route. The light defaults to Tungsten
   3200 K for 200T and 500T, and to daylight otherwise.
4. The window closes. The analysis runs in the Terminal with numbered steps
   and counters, prints the settings and stage tables, and writes
   `colorchecker_calibration/report.html`, `report.json`, `session.json` and, for
   a C-41 stock, the matrix files.

The command-line form takes the same inputs as flags (`--help`). The default
pool uses the performance cores minus two and leaves the efficiency cores
free; `--jobs` overrides it. A C-41 run with 14 roll frames takes about 20 s on an
M4 Pro; an ECN-2 run takes a few seconds. The ECN-2 form takes
`--stock 250D` (or 50D, 200T, 500T), no `--paper`, and optional `--exposure`
(stops, 0 when left out), `--grey-lift` (`aces2`, `aces1` or `off`; `aces2` when left out)
and `--no-locus`. `--light` also accepts `P:<CCT>`, a Planckian radiator.
The compiled check needs a C compiler (`cc`).

The macOS app [Film Scan](../app/README.md) does the same calibration in its
Calibration function, with its own native code. When a slope is at its
limit, the app shows a warning and still copies the values. App version 0.4.10
fits the Vision3 trims as constant densities and lists a Master density. The
current node has no such control, and its trims shrink in the shadows. Both agree at
mid-grey; for this node, take the values of the command-line tool.

## Coverage

C-41: every fleet stock with spectral sensitivity data, on its registry
paper, with the seven Bayer camera builds. The sheet model reads the camera's
measured sensitivity, so the monochrome builds serve the ECN-2 route only.
Pro 400H has no sensitivity data, and the tool stops with that message. ECN-2: the four Vision3 stocks on every camera build with an ADX16
table, monochrome included. On the general monochrome build the route assumes
a unity sensor response.

## Verification

| Check | Result |
|---|---|
| Unit tests | 162 pass on the development checkout (the tests are not part of the published repository): 85 C-41 and window tests, 26 tests of the minilab tables and the colour matrix, 47 ECN-2 tests, 4 for a checkout without the experimental node |
| **C-41 route** | |
| Greys recovery | known slopes (1.05/0.94/1.08) and gains at Gamma 0.80 return within one 0.001 step; altered colour and black patches leave the result unchanged |
| Film contrast in Gamma | greys with 1.35 times the model's contrast run through a lower Gamma to usable values; one process and the pool give the same report; 5 single-line faults, all caught |
| Matrix recovery | a known matrix returns within 0.0021 on the Fujifilm 400, Gold 200 and Portra 160 cases |
| Perfect print | the chart's own reflectance, seen by the print engine's viewing stage, scores below 0.3 dE2000 on every patch against the matrix target |
| Matrix against the engine | the same correction applied to the scan densities inside the minilab engine: within 0.25 dE2000 on average and 0.8 at most |
| Sheet neutral series | the published Status M curves, through the dye amounts solved from them, against the scan and the Status M table: 0.00007 D on Gold 200 (limit 0.0005 D). It closes the amount solve on the sheet's own curves and measures no film. Neutral only, so blind to any off-neutral error |
| Analytic exposure ratio | a flat-reflectance chart: per-layer exposure ratios equal the reflectance ratios. Flat spectra make this check blind to the light's and the sensitivities' shape |
| Mutation tests | 16 single-line faults, 15 caught, including a 2% exposure scale error, a transposed matrix and a wrong print table. The sixteenth, a clamp inside the density fit, acts only above 3.30 D, which no chart grey reaches |
| Compiled DCTLs against the Python emulation | max \|dk\| 3.4e-8 |
| Admissibility guards | on Fujifilm 400 at a 0.52 D anchor the black patch needs a negative dye amount and leaves the table: it is masked; Gold 200 has no masked patch; a Neutral 5 that needs a negative amount aborts the case |
| Parallel fitting against the serial run | the same values |
| **ECN-2 route** | |
| Neutral series and grey trims parsed from the DCTL | 167/72/74/70 knots over the three channels of 50D/250D/200T/500T; grey trims match the legend within 6e-5 |
| Compiled DCTL against the Python emulation | every stock and Off, 500 random inputs each: within 1e-5 D; 6.6e-8 to 7.6e-8 D on synthetic charts |
| Scene-engine cross-check | the route's per-layer exposure ratios equal the scene engine's own reflectance path (same sensitivity tables, a different grid and code path: it catches a plumbing error and is blind to a data error) on both reference sets, for each stock under its balance light (D55 for 50D and 250D, 3200 K for 200T and 500T), within 1e-3 log10; measured 0.0000 |
| Design-point closure | a flat 18% chart at the model's mid-grey decodes to AP0 0.18 within 1e-4 on each channel through the DCTL's grey trims with Grey Lift Off (monochrome build), with a* and b* within 0.05. The generator solved those trims on the same model grey and decode, so this checks the route's chain against the DCTL and leaves the model untested |
| Analytic exposure ratio | a flat-reflectance chart: per-layer exposure ratios equal the reflectance ratios. Flat spectra make this check blind to the light's and the sensitivities' shape |
| Synthetic charts from the scene engine's own exposure path | 250D, chart 0.5 stop under, blue layer at 0.85 exposure, scanner fault +0.02/-0.01/+0.03 D, the anchor re-solved on the faulted green: S1 mean dE2000 0.11 from 3.29; 500T under 3200 K, no fault: S1 mean 0.06 from 0.84. The charts come from the model under test, so this row tests the fit's recovery only |
| Fixed-target offset recovery | S1 and S2 recover a known printing-density offset within 0.0015 D when the target is held fixed |
| Guards | the anchor guard rejects a Neutral 5 whose model needs a negative dye amount (forced in the test: the tables count dye above the curves' unexposed film, so no in-support exposure needs one); a missing patch reports no corrected value; Exposure -3 raises LOCUS_FALLBACK at the dark end |
| Mutation tests | 15 single-line faults, all caught, including grey trim sign, target without the node, anchor channel, density scale, Lab white, a model on the wrong sensor, the amount mask, each Locus fallback branch and the sign of the Neutral 5 diagnostic |

## Limitations

- The C-41 route is tested on six real chart frames (two of Portra 160, Portra 800,
  Gold 200, Fujifilm 400 and Fujifilm 200), all scanned with a Sony a7R III under daylight.
  Portra 160, Portra 800 and Fujifilm 400 give usable values, the second Portra 160 roll with part
  of its contrast in Gamma. Fujifilm 200 (sun glare and a
  shadow on the chart) and Gold 200 (low red contrast) stop at the slope limit. No
  Vision3 roll with a chart frame has been scanned, so the ECN-2 route is tested on
  synthetic charts only.
- The model has no interimage effect, so the film out-saturates it. The greys fit
  takes no colour from the model, and the matrix aims at a real chart.
- One chart frame cannot tell film saturation from a real mixing error in the scan
  or the process. The matrix answers both alike.
- The calibration requires the CuteNew RGB Pro Light Source: the camera
  tables and the model's scanner response use its measured spectrum.
- Repeated grid placements by hand move individual sliders by 0.001 to
  0.002.
