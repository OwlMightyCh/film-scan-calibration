# ColorChecker calibration

`engine/colorchecker/colorchecker_calibration.py` fits the controls of a
Resolve DCTL chain to one ColorChecker Classic frame of a scanned roll. The
roll is a set of anchored linear EXRs from the converters
([README](../README.md#scanning-a-roll)). The stock chooses the route:

- **C-41 print route.** The tool fits node 2a (`Density Crosstalk.dctl`) and
  the Gain R/G/B of node 3 (`Print Adjustment.dctl`), scored through the print
  table.
- **ECN-2 ADX16 route.** The tool fits Trim R/G/B of
  `Printer Lights ADX16.dctl`, scored after the Academy ADX16 decode.

Reversal stocks have no route.

## Scope

The tool performs **experimental model matching**. Its target is the engine's
model of the stock under the declared light. No part of the C-41 chain has a
measured check. On ECN-2, the one comparison against measured negatives (the
Academy's Annex C matrices for 5207 and 5219) tests the dye spectra, the mask
and the responsivity tables along the neutral series. It tests no part of the
scan side or of the chart fit. Every fitted value is a **candidate
correction**, conditional on the chart's light and exposure, the scanner and
the stock model. The fit cannot tell a processing error from an error in the
stock model, the scanner or the anchor.

## Method of the C-41 route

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
   measurement pass through the same Print Adjustment master.
3. **Fit.** Bounded least squares on per-patch dE2000 through the print table,
   inside the slider ranges and steps parsed from both DCTLs. Values are
   rounded to the 0.001 step and evaluated again.
4. **Stages.** S0 no correction; S1 Gain R/G/B; S2 and S3 slopes and gains on
   the greys (Status M channels, dye layers); S4 and S5 slopes and gains on
   all patches (both bases); S6 and S7 all nine sliders and gains (both
   bases).
5. **Recommendation.** The stage with the lowest held-out mean dE2000 wins. A
   stage with fewer parameters within 0.25 dE of it takes precedence. S0 can
   win ("no supported improvement"). A stage qualifies only when each of its
   held-out folds leaves more dE residuals than it has parameters: with six
   greys, S2 and S3 (6 parameters, 5 residuals per fold) are shown but never
   recommended.
6. **Held-out scores.** Leave-one-out with fold isolation. Neutral 5 anchors
   the target and is never held out, so every held-out score is conditional
   on that anchor and the model.
7. **Light scenarios.** Refits over 12 daylight cases (two reference spectra
   sets, D50/D55/D65, two short-wave cut-offs), compared on the patch set
   common to every case. The spread is a scenario sensitivity. It is not a
   bound.
8. **Guards and flags.** Neutral 5 admissibility (abort), NONPOSITIVE,
   CLIPPED, WINDOW_OUTSIDE, N5_SPREAD, OUTSIDE_SUPPORT, OUTSIDE_CUBE,
   NEGATIVE_AMOUNT, AT_LIMIT, BRACKET_SPREAD, LOO_GAP, INPUT_CLIP,
   SCENARIO_INCOMPLETE, UNDERDETERMINED, UNMEASURED_BAND and, at a master
   other than Gamma 1 and Gain 0, LOCUS_FALLBACK. The stage table lists the
   controls at a limit for every stage. BRACKET_SPREAD allows 0.02 on the
   matrix sliders and 0.02 D on Gain R/G/B. The report states each layer's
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
    outside the traced span, refits the recommended stage, and reports the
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

    At a 0.52 D anchor through Pro Laser, with a synthetic frame equal to the
    model, the largest target shift (max dE2000) and control shift of S6:

    | Alternative | Fujifilm 200 | Superia Premium 400 |
    |---|---|---|
    | untraced band: zero | 0.37; Yellow Slope +0.008 | 0.22; +0.005 |
    | untraced band: references' lowest / highest | 0.09 / 0.15; Yellow Slope +0.002 / -0.004 | 0.06 / 0.09 |
    | untraced band: flat hold | 0.41; Yellow Slope -0.010 | 0.24; -0.005 |
    | short-wave tail, cyan | 1.13 (cyan patch); Cyan Slope -0.042 | 0.83; -0.034 |
    | short-wave tail, magenta | 0.81 (yellow patch); Magenta Slope -0.019 | 0.54; -0.017 |
    | long-wave tail | 0.13; Yellow Slope -0.006 | 0.14; -0.005 |

    The untraced band stays within the 0.02 limit (Yellow Slope spread
    0.018). The short-wave tails exceed it: Cyan Slope spreads by 0.042 on
    Fujifilm 200 and 0.034 on Superia Premium 400, so BRACKET_SPREAD flags
    them. The tails stay at zero in the model: a non-zero prior would
    desaturate a model that the film already out-saturates. On Gold 200 every
    alternative moves the target by 0.13 dE2000 at most and S6 by 0.001.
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

## Method of the ECN-2 ADX16 route

The route follows the shipped chain from the anchored EXR: `Preshaper
3.3.dctl`, `Vision3 to ADX16.cube` of the camera (tetrahedral), then
`Printer Lights ADX16.dctl`, then the ADX (16-bit) input transform into ACES.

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
   the case fails. Target and measurement pass through the same Master and
   Locus Stock, with the stock's grey trims when Locus Stock is set.
3. **Fit.** Bounded least squares on per-patch dE2000 after the Academy
   decode (ACES2065-1 to XYZ by Bradford adaptation, CIELAB with a D65
   white). The Locus curves and grey trims are parsed from the DCTL and
   checked against its legend.
4. **Stages.** S0 no correction; S1 Trim R/G/B on the greys (a grey-patch
   frame model match); S2 Trim R/G/B on all patches. An experimental,
   unpublished crosstalk node adds further stages with `--crosstalk`; a
   checkout without that node stops at the option with a message.
5. **Flags.** The shared flags, with OUTSIDE_CUBE for a target whose scanner
   density leaves the table domain, NEGATIVE_AMOUNT for a target that needs a
   negative dye amount (the signed toe amounts of the scene model), and
   LOCUS_FALLBACK for a patch whose input or destination green leaves the
   Locus curve's support at a non-zero Master. Printer Lights has no output
   clamp, so INPUT_CLIP does not apply.
6. **Compiled check.** `Printer Lights ADX16.dctl` compiles with `cc`, and the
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
   (rounded) values produce. At normal exposure, Master 0 and Locus Stock
   set, the model's own Neutral 5 decodes within 0.26 of neutral in a* and b*
   on the camera builds checked. The decode puts the model's other greys off
   neutral, by up to 6.5 in b* at white and black, so only Neutral 5 serves as
   the known neutral.

## Use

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
   follows the registry (Kodak to Portra Endura, Fuji to Pro Laser); a
   Vision3 stock takes the ADX16 route. The light defaults to Tungsten
   3200 K for 200T and 500T, and to daylight otherwise.
4. The window closes. The analysis runs in the Terminal with numbered steps
   and counters, prints the settings and stage tables, and writes
   `colorchecker_calibration/report.html`, `report.json` and
   `session.json`.

The command-line form takes the same inputs as flags (`--help`). The default
pool uses the performance cores minus two and leaves the efficiency cores
free; `--jobs` overrides it. A full C-41 roll run takes about 1 min 17 s on an
M4 Pro; an ECN-2 run takes a few seconds. The ECN-2 form takes
`--stock 250D` (or 50D, 200T, 500T), no `--paper`, and optional `--master`
and `--no-locus`. `--light` also accepts `P:<CCT>`, a Planckian radiator.
The compiled check needs a C compiler (`cc`).

The macOS app [Film Scan](../app/README.md) does the same calibration in its
Calibration function, with its own native code.

## Coverage

C-41: every fleet stock with spectral sensitivity data, on its registry
paper. Pro 400H has no sensitivity data, and the tool stops with that
message. ECN-2: the four Vision3 stocks on every camera build with an ADX16
table, monochrome included. On the general monochrome build the route assumes
a unity sensor response.

## Verification

| Check | Result |
|---|---|
| Unit tests | 112 pass on the development checkout (the tests are not part of the published repository): 63 C-41 and window tests, 45 ECN-2 tests, 4 for a checkout without the experimental node |
| **C-41 route** | |
| Synthetic recovery | S6 recovers a known matrix within 0.003 and gains within 0.002 |
| Sheet neutral series | the published Status M curves, through the dye amounts solved from them, against the scan and the Status M table: 0.00007 D on Gold 200 (limit 0.0005 D). A closure of the amount solve on the sheet's own curves, not a film measurement. Neutral only, so blind to any off-neutral error |
| Analytic exposure ratio | a flat-reflectance chart: per-layer exposure ratios equal the reflectance ratios. Flat spectra make this check blind to the light's and the sensitivities' shape |
| Mutation tests | 10 single-line faults, all caught, including a 2% exposure scale error |
| Compiled DCTLs against the Python emulation | max \|dk\| 3.4e-8 |
| Admissibility guards | on Fujifilm 400 at a 0.52 D anchor the black patch needs a negative dye amount and leaves the table: it is masked; Gold 200 has no masked patch; a Neutral 5 that needs a negative amount aborts the case |
| Parallel and batched fitting against the serial run | recommended settings within one 0.001 step; mean dE within 0.002 |
| **ECN-2 route** | |
| Locus curves and grey trims parsed from the DCTL | knots 200/205/176/129; support and grey trims match the legend within 6e-5 |
| Compiled DCTL against the Python emulation | every stock and Off, 500 random inputs each: within 1e-5 D; 6.6e-8 to 7.6e-8 D on synthetic charts |
| Scene-engine cross-check | the route's per-layer exposure ratios equal the scene engine's own reflectance path (same sensitivity tables, a different grid and code path: it catches a plumbing error, not a data error) on both reference sets, for each stock under its balance light (D55 for 50D and 250D, 3200 K for 200T and 500T), within 1e-3 log10; measured 0.0000 |
| Design-point closure | a flat 18% chart at the model's mid-grey decodes to AP0 0.18 within 1e-4 on each channel through the DCTL's grey trims (monochrome build), with a* and b* within 0.05. The generator solved those trims on the same model grey and decode, so this checks the route's chain against the DCTL, not the model |
| Analytic exposure ratio | a flat-reflectance chart: per-layer exposure ratios equal the reflectance ratios. Flat spectra make this check blind to the light's and the sensitivities' shape |
| Synthetic charts from the scene engine's own exposure path | 250D, chart 0.5 stop under, blue layer at 0.85 exposure, scanner fault +0.02/-0.01/+0.03 D, the anchor re-solved on the faulted green: S1 mean dE2000 0.11 from 3.29; 500T under 3200 K, no fault: S1 mean 0.06 from 0.84. The charts come from the model under test, so this row tests the fit's recovery, not the model |
| Fixed-target offset recovery | S1 and S2 recover a known printing-density offset within 0.0015 D when the target is held fixed |
| Guards | the anchor guard rejects a Neutral 5 whose model needs a negative dye amount (forced in the test: the tables count dye above the curves' unexposed film, so no in-support exposure needs one); a missing patch reports no corrected value; Master -0.6 raises LOCUS_FALLBACK at the dense end |
| Mutation tests | 15 single-line faults, all caught, including grey trim sign, target without the master, anchor channel, density scale, Lab white, a model on the wrong sensor, the amount mask, each Locus fallback branch and the sign of the Neutral 5 diagnostic |

## Limitations

- The C-41 route is tested on one scanned roll: Gold 200, scanned with a
  Sony a7R III, chart under daylight. No Vision3 roll with a chart frame has
  been scanned, so the ECN-2 route is tested on synthetic charts only.
- The model has no interimage effect, so the film out-saturates it. A matrix
  stage can lower dE2000 by flattening the film's saturation toward the
  model's. On the Gold 200 frame the full matrix (S6), which the report
  recommends, lowered dE2000 mainly that way. Read a matrix stage's gain
  against the slope and gain stages before you use it.
- The calibration requires the CuteNew RGB Pro Light Source: the camera
  tables and the model's scanner response use its measured spectrum.
- Repeated grid placements by hand move individual sliders by 0.001 to
  0.002.
