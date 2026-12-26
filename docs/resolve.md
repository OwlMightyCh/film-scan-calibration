# Using the tables in DaVinci Resolve

This document covers everything between a developed roll and a graded image:
capturing the scan, measuring the roll, and building the node chain for each of
the three film processes. [method.md](method.md) sets out the reasoning behind
the transforms, and [PROJECT.md](../PROJECT.md) documents every parameter.

[Installing the tables](#installing-the-tables) · [Scanning a roll](#scanning-a-roll) · [Resolve node chains](#resolve-node-chains) · [The print look is a choice](#the-print-look-is-a-choice)

> [!NOTE]
> **If Resolve is unfamiliar.** Grading in Resolve happens on the Color page,
> where **nodes** connected left to right apply one operation each. Press
> **Alt+S** (Option+S on macOS) or right-click the node graph and choose
> **Add Node → Serial** to add a node to the end of the chain. To apply a
> `.cube` table, right-click the selected node and choose the file from the
> **LUT** submenu. To apply a `.dctl` file, add the **DaVinci CTL** effect to
> the node from the Effects library and select the file from that effect's
> dropdown. The numbered lists below give one node each, in order.

---

## Installing the tables

From the [latest release](../../../releases/latest), download the `.dctl`
files, the scan-table archive for the camera, and the print tables for the
stock being graded. The tables unpack to about 1.6 GB in all, so the release
carries them as archives. The two archives one grade needs come to about 60 MB.
Each camera archive holds the build for that body, and `monochrome.7z` holds
the general build for a monochrome camera. A monochrome camera with a
sensor-specific archive (`QHYCCD_QHY600M-PH.7z`) takes that archive: the
general build is the weaker set beside it. Pair reversal tables with the shaper
pair of their corridor: 5.0 with a monochrome archive, 5.25 with a Bayer camera
archive.

Open **Project Settings → Color Management** and click **Open LUT Folder**.
Copy the `.cube` and `.dctl` files into the folder that opens, keeping the
print tables in a subfolder named `Print Paper`. Return to Resolve and click
**Update Lists**. On the same settings page, set **3D Lookup Table
Interpolation** to **Tetrahedral** and keep **Color science** on **DaVinci
YRGB**.

An HDR grade needs four more settings:

1. In **Project Settings → Color Management**, tick **Use separate color space
   and gamma** and set the output to **P3-D65** and **ST2084**.
2. On the same page, tick **Display HDR on viewers if available**.
3. Open **Preferences → System → General**, tick **Use 10-bit precision in
   viewers if available** and restart Resolve.
4. On a Mac with an XDR display, open **System Settings → Displays** and set
   **Preset** to **HDR Video (P3-ST 2084)**.

Settings 3 and 4 fail silently, so the viewer is the only place to see the
fault. Reversal film needs one more step at the output:
[E-6, reversal film](#e-6-reversal-film).

---

## Scanning a roll

### Capturing the frames

Capture each frame of the roll as three exposures by firing the light source's
red, green and blue channels one at a time, giving three raw files per frame.
(On the apparatus these tables were built for, the source is a CuteNew RGB Pro
Light Source. The project has no affiliation with its maker.) The converter
sorts a roll's files by the frame counter, the last number in the filename, and
groups them into consecutive R, G, B triplets. Capture the three exposures of a
frame in that channel order with nothing interleaved. Named flat frames are
excluded from the sequence wherever they sit. Before writing anything, the
converter refuses a sequence that is not a whole number of triplets, since a
missing or stray capture would shift the channels of every frame after it.
Where every file carries a counter, it refuses a repeated counter on the same
grounds. A gap in the counters gives only a warning, because a capture deleted
by hand leaves the same gap. The warning says whether the gap falls on a
triplet boundary, and the printed triplet listing confirms the assignment.

Fix aperture, ISO and LED drive level once, and hold them across every exposure
of the roll and its measurement sets. The anchoring step measures density as a
ratio between frames, and changing any of the three breaks the cancellation
that ratio relies on. Where a frame needs more or less light, change the
shutter time, which is spectrally free. Keep one exposure time per channel for
the whole roll, short enough that the clear film base (the most transmissive
region of the roll) stays below sensor clipping. The three channels' times need
not match one another.

Four further frame sets accompany the roll, the first required:

- **The clear film reference**, for D-min: the developed clear leader for
  reversal film, or an unexposed rebate or frame gap for a negative. Capture it
  first at the roll's per-channel exposure times. The converter offers frame
  0001 as the D-min frame and accepts any other frame number.
- **Plain light**, optional: the gate empty, at the roll's LED drive level. It
  adds a datasheet-comparable density scale to the anchor record. The anchor
  does not depend on it.
- **A D-max patch**, optional and diagnostic only: the unexposed rebate for
  reversal, or the light-struck leader tip for a negative. A dense patch
  transmits little light, so lengthen its capture exposure. Shutter
  normalisation divides the time out.
- **Flats**, optional: three captures with no film in the gate, one per channel
  in R, G, B order, from which the converter fits a vignetting-only model of
  gate illumination. Pass them as `--flats R G B`, or pass `--no-flats` to omit
  the correction. The converter also merges them into `plain.exr` in the roll
  folder, where they serve as the plain-light set.

Exposure time is otherwise free. The converter reads it from each file and
divides it out, so frames in a measurement set may differ in exposure from one
another and from the roll.

### Converting and anchoring

One program runs before Resolve. It converts the roll and anchors it in one
pass.

```
raw captures  →  raw_to_exr.py  →  anchored linear EXRs  →  Resolve
```

`engine/scan/raw_to_exr.py` converts the three narrowband exposures of each
frame into ZIP-compressed half-float linear EXR files, a precision of
approximately 0.0002 D down to a density of about 4.2 above the film base.
Denser values fall into the half-float subnormal range, where precision
coarsens to about 0.0013 D at 5.0 D and 0.0023 D at 5.25 D, the reversal
corridors. The 3.30 corridor of the negative chains stays inside the normal
range. EXR is preferred to 32-bit float TIFF because Resolve
imports it unmodified, applying no implicit transform on entry.

```bash
python3 engine/scan/raw_to_exr.py                    # interactive
python3 engine/scan/raw_to_exr.py --in-dir /path/to/roll --mode superpixel --no-flats \
    --roll V100-A --film-family reversal
```

The converter accepts `.dng`, `.arw`, `.arq`, `.cr2`, `.cr3`, `.nef`, `.nrw`
and `.raf` (Bayer GFX bodies, with X-Trans refused). `--mode superpixel` serves
ordinary single-shot captures, binned 2×2 to half resolution.
`--mode pixelshift` serves a per-site composite such as a Sony `.ARQ`,
retaining full resolution. The converter routes files by content regardless of
extension, and refuses any file whose structure mismatches the requested mode.
A sensor with no colour filter array, native or stripped, uses
`engine/scan/mono_to_exr.py`, which takes no mode and reads at full resolution.
Everything downstream, the anchor included, is identical.

Two alternatives do the same job for a Bayer camera.
`engine/scan/raw_to_exr_personal.py` keeps a roll library under
`~/Pictures/Linear scan` and also merges long-exposure pixel-shift sets. The
macOS app [Film Scan](../app/README.md) converts and anchors a roll in a
window, with no Python. The rest of this section describes `raw_to_exr.py`.

The program asks for a roll name. Frames go to a folder of that name inside the
scan folder, with the anchor record beside them as `<roll>.json`. `--roll`
gives the name, and `--out-dir` names another folder. If the folder already
holds a converted roll, the program asks before replacing it. The new roll goes
to a hidden staging folder first and replaces the earlier one as one set. Any
failure before that point leaves the folder unchanged.

Every roll has a D-min frame. After listing the frames, the program asks for
the film family, the D-min frame (Enter = 0001) and an optional D-max frame,
while a contact sheet window shows every frame, numbered. It merges the D-min
frame, the D-max frame and `plain.exr` first, then opens one region-of-interest
picker per frame set. Each picker displays a log-scaled preview, a live
histogram of the selected region, and a warning when that region contains a
second population of pixels, as happens when a film box or gate edge enters the
box. The measurement yields `dmin_exr_scale`, the D-min against sensor white
level. Before writing each half-float file, the program multiplies each channel
of every frame, `plain.exr` included, by 10<sup>D-min</sup>, setting the film
base to 1.0 (density 0). Each file records the gains in its header, and the
anchor record holds the measurement and measured boxes. The program applies a
measurement with warnings only after confirmation. It tests no ISO value
against a list and accepts any camera's base ISO. ISO must stay fixed across a
frame set, and any difference triggers a warning. [PROJECT.md](../PROJECT.md)
documents the program under **Per-roll anchoring** and the engine reference.

> [!WARNING]
> The anchor is valid only if the D-min frame was exposed at the roll's own
> per-channel exposure times and at the same ISO.

---

## Resolve node chains

Each process has its own chain, and Vision3 has two. Chains are **not
interchangeable**: the shaper pair, corridor value and table must correspond.
Every path expects the **anchored linear EXR files** from
[Scanning a roll](#scanning-a-roll) before node 1. Load each table on a node of
its own, with **tetrahedral** interpolation.

### C-41, colour negative

```
1  Preshaper 3.3.dctl              linear to density, over the 3.30 corridor
2  <Stock>_StatusM.cube            scanner density to Status M
2a Density Crosstalk.dctl         OPTIONAL; per-layer slopes and an experimental
                                   cross-layer correction; the defaults leave the image unchanged
3  Print Adjustment.dctl           OPTIONAL; the defaults leave the image unchanged
3a Density Crosstalk.dctl         OPTIONAL; the colour matrix of a ColorChecker
                                   calibration, Hold Neutral On
4  <Stock>_<Paper>_DisplayP3.cube  Status M to RA-4 print to Display P3
5  grade
```

| Setting | What it means |
|---|---|
| **Corridor** | 3.30. The 3.3 shaper pair and both tables must agree on this value |
| **Paper pairing** | Kodak stocks use the Endura Premier tables (`_EnduraPremier_`) or the lower-contrast Portra Endura tables (`_PortraEndura_`) for SDR. Fujifilm stocks use the minilab tables (`_Minilab_`, or `_MinilabSP3000_` with the light of an SP-3000 chart) for SDR |
| **One stock, both tables** | Use the same stock's table at nodes 2 and 4. Each table encodes its own D-min and characteristic curve |
| **Node 3 placement** | If used, place it ahead of the print table so that it drives the print like an enlarger |
| **Locus Stock (node 3)** | Set it to the roll's stock, the one in node 2. Printing down an overexposed frame with Gain then keeps the colour of the normal exposure. Printing up an underexposed frame gains less, because its shadows sit in the toe |
| **Density Crosstalk (node 2a)** | Optional. Nine sliders express each output channel as a weighted sum of all three input channels about mid-grey. Set Layer Basis to the roll's stock, the one in node 2, so the slider labels name the cyan, magenta and yellow dye layers exactly. The three diagonal sliders set a slope per dye layer for a roll whose layers developed to different contrasts. Measure the anchor first, then set them from a neutral scale photographed under a declared light. One grey patch cannot show contrast, and a scene's cast is the light, kept by design. The six off-diagonal sliders are experimental: they may mitigate a suspected processing error that couples the dye layers, and are demonstrated only on synthetic faults in the model. A neutral scale fixes only three of the nine numbers, and the chain has no measured target densities for coloured patches. Set the off-diagonal sliders of this node by eye. Hold Neutral keeps the input Status M diagonal fixed so no slider alters a neutral on that diagonal. Use it for colour-only grading. Recheck Gain R/G/B in node 3 after changing Gamma, Gain or Locus Stock. Checked in the engine's model only (Known limitations in PROJECT.md). Slider directions: [Reading the sliders](#reading-the-sliders). Procedure: [Correcting a processing error](#correcting-a-processing-error) |
| **Colour matrix (node 3a)** | Optional. A second `Density Crosstalk.dctl`, last before the print table, with Hold Neutral On and Layer Basis Off. Its six off-diagonal sliders come from a [ColorChecker calibration](colorchecker.md) and bring the print's colours towards those of the real chart. Leave the node out for the greys correction alone. The values belong to one roll, one print table and one Gamma |
| **Quality-control tap** | Stopping after node 2, multiplying by 3.30 and adding the neutral offset from the table header gives the Status M density of the image dyes alone. A densitometer and the datasheet's characteristic curves read the whole negative, base and fog included, so neither compares directly. The build self-report prints the full reading beside the image-dye one |
| **Neutral reference** | Each Status M table places its stock's published neutral series on the diagonal (equal values) at mid-grey, where the print table and Print Adjustment pivot expect a neutral. Away from mid-grey, the series departs from the diagonal by a few units of a\*/b\* through the print, while the print table renders the diagonal neutral. The datasheet's midscale spectrum, its other chart of the same neutral, disagrees by about 20 units of a\*/b\* through the print. A grey card on a real roll, balanced with node 3, is the only arbiter |

Node 4 outputs **Display P3 (D65), sRGB-encoded and clipped to [0,1]**, as
stated in every cube header. That display encoding replaces the postshaper and
linearisation stages required on the reversal chain. Mid-grey arrives encoded:
feeding a neutral k = 0.22 on the diagonal returns 0.4613, which is 18% grey
through the sRGB transfer function. Every print table views its print under
D50, the about-5000 K evaluation light named in the paper's datasheet, with the
eye adapted to display white. Add no colour space transform after this node.

#### Roll and frame corrections

Colour correction splits by scope. Node 2a corrects the roll for an error
shared by every frame, whether from processing or from film batch, age or
storage. Set it once on reference frames and copy it to every clip of the roll,
like the anchor. Node 3 corrects the frame for exposure and illumination
colour, such as tungsten or mixed light on daylight stock. Set Gain R/G/B, Gain
and Gamma per shot on top of node 2a. Each Gain R/G/B slider spans ±0.25, which
is ±0.825 D of Status M density. Scene light shifts exposure per layer,
and Gain R/G/B offsets that shift like printer lights. The correction is
partial: a constant density offset equals an exposure shift only on the
straight portion of a layer's curve, leaving a residual in the toe and
shoulder. Saturated colours also keep one because the light alters exposure
within each layer's band. Keep illumination adjustments in node 3 and out of
node 2a. Node 3a renders colour for the whole roll; copy it to every clip with
node 2a. No node removes a frame's light colour by itself. A cast stays until
the grader removes it.

#### Correcting a processing error

Node 2a is optional and corrects two kinds of roll-specific error, from
processing or film condition. Its three diagonal sliders set a slope per dye
layer when layers developed to different contrasts. Its six off-diagonal
sliders are experimental: they may mitigate an error that couples the dye
layers, and are demonstrated only on synthetic faults in the engine's model.
Most rolls need no correction. Leave the node at its defaults or omit it. If
saturated colours stay wrong on a roll whose greys are balanced, investigate
with a controlled reference (below). That symptom alone does not identify the
cause: anchor error, scanner error and batch variation can produce it, and the
matrix can compensate several causes without identifying any of them.

##### Reading the sliders

Set Layer Basis to the roll's stock first so the dye names in the labels name
the negative's dye layers exactly. A slider "X from Y" sets how far layer X
follows layer Y: at 0.05, layer X gains 5% of layer Y's departure from
mid-grey. The three "Slope" sliders scale one layer about mid-grey. Set them
from the neutral scale in step 5.

The print is a positive. Where a negative layer is denser, the print gains that
layer's light colour: red for cyan, green for magenta, blue for yellow. A
positive "X from Y" adds X's light colour wherever layer Y exceeds mid-grey.
Through the Portra 400 and Fujifilm 400 print tables, +0.05 produces these
shifts:

| Slider at +0.05 | Light greys | Colours |
|---|---|---|
| Cyan from Magenta | redder | greens move toward yellow |
| Cyan from Yellow | redder | blues move slightly toward magenta |
| Magenta from Cyan | greener | reds move toward yellow |
| Magenta from Yellow | greener | blues move toward cyan |
| Yellow from Cyan | bluer | reds move toward magenta |
| Yellow from Magenta | bluer | greens move toward cyan |

A negative value reverses each shift. At +0.05, a light grey moves by up to
about 1 unit of a\* or b\*, a saturated colour by up to about 3, and dark greys
move less. Every off-diagonal slider tints the grey scale, so step 7 resets the
greys. With Layer Basis Off, the sliders act on Status M channels: R for cyan,
G for magenta, B for yellow. Each channel reads mainly that dye, though
absorption in the other two channels means one layer change requires several
sliders.

##### Procedure

1. Measure the anchor first.
2. Set Layer Basis in node 2a and Locus Stock in node 3 to the roll's stock,
   the one in node 2, so the slider labels name the dye layers exactly.
3. Keep Hold Neutral off.
4. Set node 3's Gamma to 1, Gain to 0 and Literal Pow off for steps 5 to 7.
5. With node 2a's off-diagonal sliders at 0, set the greys from a neutral scale
   photographed under a declared light using node 2a's three "Slope" sliders
   and Gain R/G/B in node 3. Stop here if the colours look right.
6. Set node 2a's six off-diagonal sliders by eye on coloured references.
   [Reading the sliders](#reading-the-sliders) gives the direction of each one.
   In the model, a positive slider corrects a fault where one layer holds back
   another. That convention does not choose a sign for an unexplained cast.
7. Check the whole neutral scale again. Because the matrix alters grey-scale
   slope and offset, readjust the diagonal sliders and node 3's Gain R/G/B,
   then recheck the colours. Repeat steps 6 and 7 until both hold.
8. Copy the node 2a and node 3 settings from steps 2 to 7 to every clip of the
   roll. Like the anchor, they correct one processing run. Keep Gamma, Gain and
   the grade after node 4 per shot, and recheck Gain R/G/B after changing
   Gamma, Gain or Locus Stock.

Alternating steps 6 and 7 is an unvalidated practical procedure. The model
study fitted node 2a and node 3's offsets jointly against known chart targets.
On Portra 400 and Fujifilm 400, freezing the step 5 slopes left about 1 ΔE2000
mean, against 0.02–0.07 for the joint fit.

Hold Neutral keeps the input Status M diagonal fixed, whereas a coupling error
moves the greys. Chaining a Hold Neutral node 2a into a slope-only second node
2a and Gain R/G/B represents the same correction only when the slopes are
solved together with the matrix, and demands steeper slopes: in the model, a
fault twice the size of the tested one pushed the magenta slope past its 1.2
limit. With Hold Neutral off, the diagonal sliders stayed within 1.006–1.025
for that fault on Portra 400 and Fujifilm 400.

The chain defines no measured target densities for coloured patches. The
nearest practical measured reference is the same chart shot under the same
light on a known-good roll of the same stock, scanned on the same rig with both rolls anchored.
Record stock, batch, exposure, light, processing and scan conditions for both
rolls. The correction is relative to that roll: batch and exposure differences
remain in the comparison, with no measured accuracy.

#### Fitting the nodes to a ColorChecker frame

The [ColorChecker calibration](colorchecker.md) is an optional alternative to
the procedure above. It reads one ColorChecker Classic frame of an anchored roll
and gives three nodes:

- **Node 2a**, three slopes, and **node 3**, Gamma and Gain R/G/B. They bring the
  chart's greys to the engine's model of the stock under the declared light. The
  result is a candidate correction. The fit cannot tell a processing error from an
  error in the stock model, the scanner or the anchor.
- **Node 3a**, the colour matrix. It brings the chart's colours, as printed, towards
  the published colours of a real chart. This is a colour rendering, and it is
  optional.

The report numbers these nodes 1, 2 and 3.

1. Run the tool from the roll folder ([Use](colorchecker.md#use)), or open the
   roll in the macOS app [Film Scan](../app/README.md).
2. Read the flags. Do not enter values that carry SLOPE_LIMIT. With
   CONTRAST_IN_GAMMA, enter the Gamma of the report with its slopes: it holds part
   of the roll's contrast.
3. Enter every value the report lists, Gamma, Layer Basis, Hold Neutral and Locus
   Stock included. Layer Basis is Off in both crosstalk nodes.
4. Judge the picture with node 3a on and off, and keep the one you prefer.
5. Check node 2a on a frame under other light and exposure before copying it to
   the roll. Copy Gamma and Locus Stock of node 3 with it, as the start of every
   shot. Reset Gain R/G/B per shot. When you change Gamma on a shot, multiply
   Gain R/G/B by new Gamma / old Gamma.

The tool offers the seven Bayer camera builds for C-41 stocks. Pro 400H has no
published sensitivity data and no fit. The same tool serves the ADX16 route
([ECN-2, Kodak Vision3](#ecn-2-kodak-vision3)).

#### What each node does

One frame of Portra 400, written out before the anchor, as the converter writes
it, and after each active node of the chain above. Panel 1 is the merged scan
before the anchor, and panel 2 is the anchored EXR. Panels 3 to 5 follow nodes
1, 2 and 4. Nodes 2a and 3a (`Density Crosstalk`) and 3 (`Print Adjustment`) have
no panel of their own because their defaults leave the image unchanged. The D-min
values come from the roll's anchor measurement alone.

<img src="figures/c41-node-plate.jpg" alt="Six panels of the same fairground scene. Panels one and two are orange negatives, the second slightly less orange than the first. Panel three is a dark, low-contrast positive. Panel four is similar to three. Panel five is a bright, saturated print. Panel six is the delivered frame, darker, softer and less warm than five.">

1. **Linear scan.** The merged frame before the anchor: an orange negative
   throughout.
2. **Roll anchor.** The EXR delivered by `raw_to_exr.py`, with each channel
   multiplied by 10<sup>Dmin</sup> (×1.799, ×2.006 and ×2.045 for this roll).
   The film base reads density 0.
3. **Preshaper**, `Preshaper 3.3.dctl`. Negative base-ten logarithm, divided by
   the 3.30 corridor and clamped to [0,1]. **The positive appears here.**
4. **Status M table**, `Portra400_StatusM.cube` (the a7R III build, matching
   the capture camera). Maps scanner density to Status M, the standard of the
   datasheet curves.
5. **Print table**, `Portra400_EnduraPremier_DisplayP3.cube`. Maps Status M
   density through RA-4 print emulation to Display P3.
6. **As delivered.** Panel 5 with the photographer's `Print Adjustment`
   settings and grade applied, lowering gamma about the pivot to soften
   contrast, as published under [Sample results](../README.md#sample-results).

Three points in that sequence are easy to misread from the node list alone.

**The inversion is the logarithm.** Panels 1 and 2 are negatives, and panel 3
is a positive. Nothing between them flips tone: density rises with exposure, so
taking −log₁₀ of transmittance yields a positive by definition, and no stage in
this project performs a tone flip.

**The anchor is a measurement and looks subtle.** Its three gains share a
common exposure-normalisation factor of roughly 1.8. Only the residual
differences carry the orange removal, with green and blue exceeding red by
11.6% and 13.7%. That slight differential is the entire mask correction for
this roll, which is why the anchor is measured from the roll and never set by
eye.

**A negative occupies little of the corridor.** This frame peaks at 2.15
against a corridor of 3.30, with a median of 0.53, so panels 3 and 4 look dark
by design. Another 0.33% of pixels read below the roll's D-min and clamp to
zero in the pre-shaper as designed.

> [!NOTE]
> The roll's anchor measurement is committed beside the figure as
> [`figures/portra400-roll-anchor.json`](figures/portra400-roll-anchor.json).
> The 39 MB source EXR is not held in this repository, so a clone alone cannot
> rebuild the plate.

### ECN-2, Kodak Vision3

The **ADX16 route** is the primary Vision3 path into an ACES timeline. One
table serves all four stocks, mapping the scan to ADX16 code values (SMPTE ST
2065-3) over Academy Printing Density, the quantity a motion picture printer
sees through the negative. After the Academy decode and printer-light trims, a
datasheet-exposed 18% grey decodes to 0.18 in ACES, and the ACES output
transform renders the image.

```
1  Preshaper 3.3.dctl              linear to density, over the 3.30 corridor
2  Vision3 to ADX16.cube           scanner density to ADX16 code values
3  Printer Lights ADX16.dctl       per-channel density trims, dialled on a known neutral; Locus Stock set to the roll's stock
4  ADX decode                      input colour space ADX (16-bit), i.e. CSC.Academy.ADX16_to_ACES, into the ACES timeline
```

| Setting | What it means |
|---|---|
| **Corridor** | 3.30. Node 1 is shared with the C-41 path |
| **One table, four stocks** | 50D, 200T, 250D and 500T all use the same table, built on the family-average dye basis. Stock selection enters only at node 3, through the printer-light trims and Locus Stock menu |
| **Printer lights** | The Academy decode assumes a reference film this stock does not meet, leaving a balance offset and grey-axis channel spread. Locus Stock applies modelled grey trims that place a datasheet-exposed 18% grey at 0.18 on each channel after decoding. Without them, that grey decodes 0.34 stops dark on 50D, 0.58 on 250D and 0.08 on 200T, and 0.07 stops bright on 500T. Because the rig and roll add their own offset, dial the sliders once per stock and rig on a known neutral. They act as offsets from the grey trims. The [ColorChecker calibration](colorchecker.md) reports trims from a chart frame: a fit to the engine's model, and separate Neutral 5 trims that make the chart's own mid-grey decode neutral |
| **Locus Stock (node 3)** | Set it to the roll's stock. Printing down an overexposed frame with Master density then keeps the colour of a normal exposure. Printing up an underexposed frame gains less because its shadows sit in the toe. With Locus Stock Off, the grey trims are absent, the sliders carry the whole trim, and an ACES exposure change after node 4 roughly halves the cast |
| **Display brightness** | The ACES output transform shows scene 18% grey near a tenth of display white: 10.0% on ACES 2.0 SDR 100 nits (P3 D65), and 10.4% on ACES 1.0 SDR Video. To show it at 18%, lift exposure after node 4 and before the output transform by +0.78 stops on ACES 2.0 or +0.56 on ACES 1.0. Printer Lights Master density +0.136 D gives the ACES 2.0 lift on all four stocks. Highlights compress into the ACES shoulder below display white: on ACES 2.0, scene white moves from 46% to 60% of display white |
| **Timeline gamma** | When ACES Transform nodes perform the decode, set timeline gamma to ACEScct |
| **Accuracy** | Lossy by construction: ColorChecker dE2000 averages 6.3–7.3 after printer-light trims against the scene-linear route, with effective contrast at 0.93–0.99 of scene contrast and a mid-grey channel spread of 9–11%. The scene-linear route below is the model reference for that figure and the choice for graded work. This chain provides its finished rendering |
| **Print look** | Optional. Enable Resolve's built-in "LMT Kodak 2383 Print Film Emulation" in the ACES timeline after node 4 for a print-through look |

The **scene-linear route** is the secondary, scene-referred path for graded
work. Each stock's own table inverts that stock's characteristic curves and
outputs scene-linear DaVinci Wide Gamut. The two chains fork only at node 2,
and the table must match the scanned stock.

```
1  Preshaper 3.3.dctl                   linear to density, over the 3.30 corridor
2  Vision3 <Stock> to Scene DWG.cube    scanner density to scene-linear DaVinci Wide Gamut
3  display transform                    CST (DaVinci Wide Gamut / Linear to timeline), then grade
```

| Setting | What it means |
|---|---|
| **Corridor** | 3.30. Node 1 matches the ADX16 chain |
| **Per stock** | `Vision3 50D`, `200T`, `250D` and `500T` each have their own table reflecting their characteristic curves and spectral sensitivities. Match the table to the roll's stock |
| **No postshaper, no printer lights** | The table outputs scene-linear values, negatives permitted, and nothing downstream re-encodes to density. Apply exposure and balance trims after node 2 in linear space or in the graded timeline |
| **Balance illuminant** | Each table renders its stock under its nominal illuminant (D55 for daylight stocks, 3200 K tungsten for 200T and 500T), Bradford-adapted to D65. Tungsten stock shot under tungsten decodes neutral without correction, while daylight stock shot under tungsten stays warm, as recorded on film |
| **Mid-grey anchor** | The exposure scale anchors to the datasheet's midscale neutral so a flat 18% grey on the published neutral series decodes to 0.18 in DWG linear. The datasheet's midscale spectrum, its other chart of that neutral, departs from the series and decodes 1.9–10.1 ΔE2000 off neutral (largest on 50D). Moving the anchor applies a uniform per-stock exposure trim without touching that colour residual. A grey card on a real roll is the only arbiter |
| **HDR** | No separate table is needed. Because the output is linear, the CST at node 3 targets whichever timeline is in use, P3-D65 ST2084 included |

### E-6, reversal film

```
1  Preshaper 5.0.dctl              match the pair to the table, see below
2  <Stock>_XYZ_D50.cube            scanner density to white-relative D50 XYZ
3  Postshaper 5.0.dctl             × 5.0, returning to density
4  Density to Linear.dctl          10^-D; leave its offsets at their defaults here
5  XYZ D50 to DWG.dctl             an explicit 3×3; do NOT substitute a Resolve CST
6  grade
7  Color Space Transform           HDR output, see below
```

| Setting | What it means |
|---|---|
| **Corridor** | **5.0** for the monochrome tables in `monochrome.7z` and `QHYCCD_QHY600M-PH.7z`, and **5.25** for every Bayer camera archive on the release. The two are not interchangeable, and both shapers must match the table. Because narrowband scan density exceeds Status A density, never infer a corridor from physical D-max. A table rebuilt for another camera needs its own value, which `reversal_transform.py` prints on every build |
| **Why not a CST at node 5** | The table outputs *white-relative* XYZ, which differs from CIE XYZ. Resolve's colour space transform cannot convert it accurately whatever its white-adaptation setting reports |
| **Where trims belong** | Place trims after node 5, leaving node 4's built-in offsets at their defaults. Equal density offsets across all three channels shift a slide's colour alongside its tone, and highlights lost to the film base do not return |
| **HDR output** | Node 7 converts DaVinci WG, Linear, to P3-D65, ST2084, with tone mapping set to None. Because its input is already DaVinci Wide Gamut, the warning on node 5 does not apply here. Untick **Use Standard HDR Conversions** to unlock **Apply Forward OOTF**, then untick **Apply Forward OOTF**. `OutputGain` in node 4 sets the level: film base measured about 200 nits × `OutputGain` on the a7R III chain, so 4.0 puts it near 800 nits. Confirm the level on a nits scope and keep film base below the display's peak |

> [!NOTE]
> Every node between the pre-shaper and the linearisation node looks inverted
> on the viewer. That is expected while the image remains in density space
> prior to rendering.

## The print look is a choice

Pairing Kodak film to a Kodak paper and Fujifilm to Crystal Archive matches the
paper a laboratory would use. It carries no obligation. Crossing the pairing
deliberately, substituting another print-emulation LUT, or omitting the print
stage to grade from density are all legitimate choices. Doing so forfeits the
claim that the output corresponds to a specific paper while leaving upstream
stages intact.

Within the pairing, the cubes render an idealised print without enlarger
veiling flare, surface glare or viewing surround
([method.md](method.md#simulating-the-darkroom)). Rendered contrast therefore
sits above that of a print in the hand. `Print Adjustment` at node 3 is the
intended place to bring it to taste, and a Gamma below 1.0 there is ordinary
use.

Stopping before the print stage yields the following in each process:

| Process | Without print emulation |
|---|---|
| **C-41** | Multiplying node 2 by 3.30 gives Status M density, a defined published metric, though not a viewable image. Grading from it is a deliberate choice that leaves inversion and look creation to the colourist |
| **ECN-2** | Neither route bakes in a print stage. On the ADX16 route, the Academy decode at node 4 lands the negative in ACES, where Resolve's "LMT Kodak 2383 Print Film Emulation" is an optional print look. The scene-linear route delivers the scene at node 2, ready to grade |
| **E-6** | No print stage exists. Reversal film is viewed directly, so the chain is colorimetric throughout |

---

[method.md](method.md) sets out the reasoning behind each stage, and
[PROJECT.md](../PROJECT.md) documents every parameter of every node alongside
the known systematics of the pipeline.
