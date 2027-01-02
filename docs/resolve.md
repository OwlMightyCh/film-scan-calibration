# Using the tables in DaVinci Resolve

This document covers everything between a developed roll and a graded image:
capturing the scan, measuring the roll, and building the node chain for each of
the three film processes. [method.md](method.md) sets out the reasoning behind
the transforms, and [PROJECT.md](../PROJECT.md) documents every parameter.

The chains need **DaVinci Resolve Studio**, the paid edition: they rely on DCTL
nodes, which the free edition does not run.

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
files and the scan-table archive for the camera. Colour negative film (C-41) also
needs `print.7z`. Slide film and Vision3 need the camera archive alone. Vision3
also takes `Printer Lights 2393.dctl` from that archive, in its `ecn2` folder. The
tables unpack to about 1.7 GB in all, so the release carries them as archives of
about 30 MB each.
Each camera archive holds the build for that body, and `monochrome.7z` holds
the general build for a monochrome camera. A monochrome camera with a
sensor-specific archive (`QHYCCD_QHY600M-PH.7z`) takes that archive: the
general build is the weaker set beside it. Pair reversal tables with the shaper
pair of their corridor: 5.0 with a monochrome archive, 5.25 with a Bayer camera
archive.

| Archive | Camera |
|---|---|
| `monochrome.7z` | any monochrome camera with no archive of its own |
| `QHYCCD_QHY600M-PH.7z` | QHYCCD QHY600M-PH |
| `Canon_EOS_R5.7z` | Canon EOS R5, also R5 C |
| `Canon_EOS_R5m2.7z` | Canon EOS R5 Mark II |
| `Nikon_D850.7z` | Nikon D850 |
| `Sony_ILCE-7RM2.7z` | Sony a7R II |
| `Sony_ILCE-7RM3.7z` | Sony a7R III, also a7R III A |
| `Sony_ILCE-7RM4.7z` | Sony a7R IV, also a7R IV A and a7R V |
| `Fujifilm_GFX_100.7z` | Fujifilm GFX 100, also GFX 100S |

The aliases match `data/cameras/index.json`. The Nikon Z 7 and Z 7II are
reported to use the D850's sensor, though no measured response here confirms
that their colour filters match it. For a camera outside the table, a later
model of the same line included, build the tables from its own response
([method.md](method.md#the-scanning-apparatus)).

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

Settings 3 and 4 fail silently: the viewer shows blown-out highlights while the
scopes read normally. Reversal film needs one more step at the output:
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
triplet boundary, and the printed triplet listing confirms the assignment. A
triplet of mixed image sizes is also refused.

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
`engine/scan/mono_to_exr.py`:

```bash
python3 engine/scan/mono_to_exr.py --in-dir /path/to/roll --no-flats
```

It takes no mode, reads at full resolution and averages a pixel-shift composite
across its planes. Everything downstream, the anchor included, is identical.
Nothing in the file tells a stripped array from an intact one, so the choice of
program declares the sensor. Keep monochrome files out of `raw_to_exr.py`.

Two alternatives do the same job for a Bayer camera.
`engine/scan/raw_to_exr_personal.py` keeps a roll library under
`~/Pictures/Linear scan`, offers a 180-degree rotation for pixel-shift frames
and also merges long-exposure pixel-shift sets. The merge's black handling,
linearity limit and seam bound were measured on one Sony a7R III. The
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
frame set, and any difference triggers a warning naming the frames. A drifting
aperture stops the measurement. `engine/scan/decode_selftest.py` tests both
converters and the anchor without sample files. [PROJECT.md](../PROJECT.md)
documents the program under **Per-roll anchoring** and the engine reference.

> [!WARNING]
> The anchor is valid only if the D-min frame was exposed at the roll's own
> per-channel exposure times and at the same ISO.

---

## Resolve node chains

Each process has its own chain, and Vision3 has three. Chains are **not
interchangeable**: the shaper pair, corridor value and table must correspond.
Every path expects the **anchored linear EXR files** from
[Scanning a roll](#scanning-a-roll) before node 1. Load each table on a node of
its own, with **tetrahedral** interpolation.

### C-41, colour negative

```
1  Preshaper 3.3.dctl              linear to density, over the 3.30 corridor
2  <Stock>_StatusM.cube            scanner density to Status M
2a Density Crosstalk.dctl         OPTIONAL; three slopes for the roll's greys
3  Print Adjustment.dctl           OPTIONAL; Gamma, Gain and Gain R/G/B
3a Density Crosstalk.dctl         OPTIONAL; the colour matrix, Hold Neutral On
3b Print Shadows.dctl             opens the deep shadows; Paper = the paper of node 4
4  <Stock>_<Paper>_DisplayP3.cube  Status M to RA-4 print to Display P3
5  grade
```

Nodes 2a, 3 and 3a carry the roll's calibration. A
[ColorChecker frame](#fitting-the-nodes-to-a-colorchecker-frame) on the roll gives
the values of all three. At their defaults they leave the image unchanged. Node 3b
is part of the standard chain and acts at its defaults.

| Setting | What it means |
|---|---|
| **Corridor** | 3.30. The 3.3 shaper pair and both tables must agree on this value |
| **Paper pairing** | Kodak stocks use the Endura Premier tables (`_EnduraPremier_`) or the lower-contrast Portra Endura tables (`_PortraEndura_`) for SDR. Fujifilm stocks use the minilab tables (`_Minilab_`, or `_MinilabSP3000_` with the light of an SP-3000 chart) for SDR |
| **One stock, both tables** | Use the same stock's table at nodes 2 and 4. Each table encodes its own D-min and characteristic curve |
| **Node 3 placement** | If used, place it ahead of the print table so that it drives the print like an enlarger |
| **Locus Stock (node 3)** | Set it to the roll's stock, the one in node 2. Printing down an overexposed frame with Gain then keeps the colour of the normal exposure. Printing up an underexposed frame gains less, because its shadows sit in the toe |
| **Density Crosstalk (node 2a)** | Optional. With a ColorChecker calibration, enter the three slopes of its report, keep Layer Basis and Hold Neutral Off, and leave the off-diagonal sliders at 0. The rest of this row is for a roll without a chart. Nine sliders express each output channel as a weighted sum of all three input channels about mid-grey. Set Layer Basis to the roll's stock, the one in node 2, so the slider labels name the cyan, magenta and yellow dye layers exactly. The three diagonal sliders set a slope per dye layer for a roll whose layers developed to different contrasts. Measure the anchor first, then set them from a neutral scale photographed under a declared light. One grey patch cannot show contrast, and a scene's cast is the light, kept by design. The six off-diagonal sliders are experimental: they may mitigate a suspected processing error that couples the dye layers, and are demonstrated only on synthetic faults in the model. A neutral scale fixes only three of the nine numbers, and the chain has no measured target densities for coloured patches. Set the off-diagonal sliders of this node by eye. Hold Neutral keeps the input Status M diagonal fixed so no slider alters a neutral on that diagonal. Use it for colour-only grading. Recheck Gain R/G/B in node 3 after changing Gamma, Gain or Locus Stock. Checked in the engine's model only (Known limitations in PROJECT.md). Slider directions: [Reading the sliders](#reading-the-sliders). Procedure: [Correcting a processing error](#correcting-a-processing-error) |
| **Colour matrix (node 3a)** | Optional. A second `Density Crosstalk.dctl`, after node 3, with Hold Neutral On and Layer Basis Off. Its six off-diagonal sliders come from a [ColorChecker calibration](colorchecker.md) and bring the print's colours towards those of the real chart. Leave the node out for the greys correction alone. The values belong to one roll, one print table and one Gamma |
| **Print Shadows (node 3b)** | Eases the deep shadows into the range the paper still separates, so that black keeps detail on a display. Set **Paper** to the paper of node 4: the Endura Premier setting on another paper lifts the film's black about three to five times as far as it should, and either other setting on Endura Premier leaves that black where it was. Mid-grey and everything lighter pass unchanged. **Shadows** scales the effect, and 0 turns it off. A frame printed up with Gain needs less. The idea comes from the toe of ACEScct: [Deep shadows on a display](#deep-shadows-on-a-display) |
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

#### Fitting the nodes to a ColorChecker frame

The [ColorChecker calibration](colorchecker.md) sets the roll's nodes from a
measurement. It reads one ColorChecker Classic frame of an anchored roll and gives
three nodes, two of them `Density Crosstalk`:

- **Node 2a**, three slopes, and **node 3**, Gamma and Gain R/G/B. They bring the
  chart's greys to the engine's model of the stock under the declared light. The
  result is a candidate correction. The fit cannot tell a processing error from an
  error in the stock model, the scanner or the anchor.
- **Node 3a**, the colour matrix. It brings the chart's colours, as printed, towards
  the published colours of a real chart. This is a colour rendering, and it is
  optional.

The two crosstalk nodes stay separate: node 2a must move the greys, and node 3a
must hold them. The report numbers these nodes 1, 2 and 3.
[What each node does](#what-each-node-does) shows them on a real frame.

1. Run the tool from the roll folder ([Use](colorchecker.md#use)), or open the
   roll in the macOS app [Film Scan](../app/README.md).
2. Read the flags. Values that carry SLOPE_LIMIT may be unreliable; a chart
   frame in even light corrects this. With
   CONTRAST_IN_GAMMA, enter the Gamma of the report with its slopes: it holds part
   of the roll's contrast.
3. Enter every value the report lists, Gamma, Layer Basis, Hold Neutral and Locus
   Stock included. Layer Basis is Off in both crosstalk nodes.
4. Judge the picture with node 3a on and off, and keep the one you prefer.
5. Check node 2a on a frame under other light and exposure before copying it to
   the roll. Copy Gamma and Locus Stock of node 3 with it, as the start of every
   shot. Reset Gain R/G/B per shot. For another Gamma on a shot, multiply
   Gain R/G/B by new Gamma / old Gamma.

The tool offers the seven Bayer camera builds for C-41 stocks. Pro 400H has no
published sensitivity data and no fit. The same tool serves the ADX16 route
([ECN-2, Kodak Vision3](#ecn-2-kodak-vision3)).

#### Correcting a processing error

This procedure sets node 2a by hand, for a roll without a ColorChecker frame. The
node corrects two kinds of roll-specific error, from processing or film
condition. Its three diagonal sliders set a slope per dye
layer when layers developed to different contrasts. Its six off-diagonal
sliders are experimental: they may mitigate an error that couples the dye
layers, and are demonstrated only on synthetic faults in the engine's model.
With no neutral scale on the roll, leave the node at its defaults or omit it. If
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

#### What each node does

One frame of Portra 800, written out before the anchor, as the converter writes
it, and after each node of the chain above. Panel 1 is the merged scan before the
anchor, and panel 2 is the anchored EXR. Panels 3 to 9 follow nodes 1, 2, 2a, 3,
3a, 3b and 4. The D-min values come from the roll's anchor measurement alone, and
the settings of panels 5 to 7 from the
[ColorChecker calibration](#fitting-the-nodes-to-a-colorchecker-frame) of a chart
frame on the same roll.

<img src="figures/c41-node-plate.jpg" alt="Ten panels of the same white yacht moored in green water. Panels one and two are pale negatives with pink water, the second brighter than the first. Panel three is a dark, low-contrast positive with a green cast. Panel four is warmer and has lost most of the cast. Panels five to eight stay dark: five is flatter, six loses the remaining yellow tint, seven has slightly different colours, and eight has lighter, flatter shadows. Panels nine and ten are twice as wide. Nine is a bright print with neutral greys and visible detail in the dark wharf. Ten is the delivered frame, close to nine and slightly lighter.">

1. **Linear scan.** The merged frame before the anchor: a negative throughout.
2. **Roll anchor.** The EXR delivered by `raw_to_exr.py`, with each channel
   multiplied by 10<sup>Dmin</sup> (×1.596, ×1.624 and ×1.675 for this roll).
   The film base reads density 0.
3. **Preshaper**, `Preshaper 3.3.dctl`. Negative base-ten logarithm, divided by
   the 3.30 corridor and clamped to [0,1]. **The positive appears here.**
4. **Status M table**, `Portra800_StatusM.cube` (the a7R III build, matching
   the capture camera). Maps scanner density to Status M, the standard of the
   datasheet curves.
5. **Greys, slopes** (node 2a), the first `Density Crosstalk.dctl`. Cyan Slope
   0.881, Magenta Slope 0.815 and Yellow Slope 0.906. All three lie below 1,
   because the greys of this roll carry more contrast than the model of the stock.
6. **Greys, gains** (node 3), `Print Adjustment.dctl`. Gain R −0.020, Gain G
   −0.018 and Gain B 0.000, at Gamma 1.00 with Locus Stock on Portra 800. Together
   with the slopes, they bring the greys of the chart to the model.
7. **Colour matrix** (node 3a), the second `Density Crosstalk.dctl`, with Hold
   Neutral On, fitted for the Endura Premier print table:

   | Slider | from Cyan | from Magenta | from Yellow |
   |---|---|---|---|
   | Cyan | | 0.001 | 0.090 |
   | Magenta | 0.008 | | 0.005 |
   | Yellow | 0.169 | 0.121 | |

   It moves the colours and holds equal channels (R = G = B) exactly.
8. **Print shadows** (node 3b), `Print Shadows.dctl`, with Paper on Endura Premier
   and Shadows at 1.00. It raises the density of the deep shadows, by 0.043 D on
   average over this frame and by 0.305 D at most. Mid-grey and lighter tones pass
   unchanged.
9. **Print table** (node 4), `Portra800_EnduraPremier_DisplayP3.cube`. Maps Status M
   density through RA-4 print emulation to Display P3. The dark wharf keeps its
   detail because node 3b placed it in the range the paper still separates.
10. **As delivered.** The finished frame, with the photographer's grade on the
    calibrated chain, as published under
    [Sample results](../README.md#sample-results).

These settings belong to this roll and this print table. Another roll needs its
own chart frame.

Three points in that sequence are easy to misread from the node list alone.

**The inversion is the logarithm.** Panels 1 and 2 are negatives, and panel 3
is a positive. Nothing between them flips tone: density rises with exposure, so
taking −log₁₀ of transmittance yields a positive by definition, and no stage in
this project performs a tone flip.

**The anchor is a measurement and looks subtle.** Its three gains share a
common exposure-normalisation factor of roughly 1.6, and green and blue exceed
red by only 1.8% and 5.0%. Against plain light, the film base measures 0.37,
0.82 and 1.16 D in red, green and blue: that is the orange colouration. The
light levels of the three channels offset most of it at capture, so panel 1
does not look orange, and the anchor removes the rest. A difference this small
cannot be judged by eye, which is why the anchor is measured from the roll.

**A negative occupies little of the corridor.** This frame peaks at 2.21
against a corridor of 3.30, with a median of 0.60, so panels 3 to 8 look dark
by design.

> [!NOTE]
> The roll's anchor measurement is committed beside the figure as
> [`figures/portra800-roll-anchor.json`](figures/portra800-roll-anchor.json).
> The 41 MB source EXR is not held in this repository, so a clone alone cannot
> rebuild the plate.

### ECN-2, Kodak Vision3

Three routes read a Vision3 scan. Choose one per project:

| Route | Choose it for | It delivers |
|---|---|---|
| **2393 print** | a finished film look; the first choice | Display P3 for SDR, or P3-D65 PQ for HDR |
| **ACES (ADX16 or ADX10)** | a project that is graded in ACES | an ACES picture, ready for the grade and an ACES output transform |
| **Scene-linear** | a grade from scene light, without a film or ACES look | linear DaVinci Wide Gamut |

The **2393 print route** is the first choice. It prints the negative on a model of
KODAK VISION Premier Color Print Film 2393 and delivers a finished picture, for SDR
or for HDR. An exact match to a real 2393 print is not the primary aim: the model
starts from the data sheet, and the black level, the shadows and the SDR brightness
are adjusted for a good picture on a display
([method.md](method.md#the-motion-picture-negatives-three-routes)).

```
1  Preshaper 3.3.dctl                 linear to density, over the 3.30 corridor
2  Printer Lights 2393.dctl           Stock = the roll's stock; Print = SDR or HDR; exposure and balance
3  Vision3 to 2393 Print.cube         the print; one table for SDR and HDR
4  Projector Lamp PQ.dctl             HDR only: P3-D65 PQ at the chosen brightness
4  Print Black SDR.dctl               SDR only, OPTIONAL: a deeper black
```

| Setting | What it means |
|---|---|
| **Matching pair** | Nodes 2 and 3 come from the archive of the camera that made the scan, and always go together. Node 2 writes the input scale of node 3, so never switch node 2 off alone |
| **Stock and Print (node 2)** | `Stock` loads the stock's neutral series and its grey balance. `Print` set to SDR shows 18% grey at 18% of white. Set to HDR it makes the darker, richer print for node 4 |
| **Exposure (node 2)** | Corrects the exposure of the frame, in stops. Colours keep the balance of a normal exposure. The black of the film moves with it, as in a print |
| **Trim R/G/B (node 2)** | The balance of the roll, in density at mid-grey. Set them once on a known neutral. Without a grey card, use several things that should be close to neutral: bright clouds, an overcast sky, white cloth. They settle green against magenta well. Warmth stays a judgement by eye, because the light of the scene is part of it |
| **Shadows (node 2)** | Opens the deep shadows. 1 is the standard amount of each print, 0 the print's own |
| **Lamp nits (node 4, HDR)** | The brightness of clear film, the lightest tone possible. 18% grey shows at 0.107 of it and scene white near 0.6. It scales every tone alike. 475 is the default; a roll that prints dark can take 1000 on a display that holds it |
| **Black (node 4)** | Subtracts the light that the print's black still passes, and fades out by mid-grey. 0 keeps the print's own black. Lower it when `Shadows` is below 1 |
| **One table, two outputs** | Node 3 always gives Display P3 with the sRGB curve. For SDR that is the output. For HDR it is a stage on the way: node 4 turns it into P3-D65, ST 2084. Tag the output so and apply no tone mapping |
| **Accuracy** | The model rests on data sheets alone. It has been judged by eye on Vision3 250D scanned with a Sony a7R III. No frame has been compared with a real print |

The [ColorChecker calibration](colorchecker.md) fits the trims of the ADX16 route.
Its values do not carry over to node 2 of this chain.

The **ACES route**, called the ADX16 route in the other documents, leads into an ACES
timeline, for a project that is graded there. One table serves all four stocks. It maps
the scan to ADX code values (SMPTE ST 2065-3) over Academy Printing Density, the
quantity a motion picture printer sees through the negative. The ACES output transform renders the image. Keep
**Color science** on **DaVinci YRGB**: the ACES Transform node does the conversion.

**The short chain** goes straight from the scan to the display:

```
1  Preshaper 3.3.dctl              linear to density, over the 3.30 corridor
2  Vision3 to ADX16.cube           scanner density to ADX16 code values
3  Printer Lights ADX.dctl         Encoding ADX16; balance, exposure and shadows; Locus Stock set to the roll's stock
4  ACES Transform                  Input Transform ADX 16 - CSC, Output Transform of the display
```

Every chain needs node 3. A scanned roll very likely needs an adjustment of red, green and
blue before its colours look normal, because the film, its processing and the scanner each
add an offset. **Trim R/G/B** makes that adjustment. The node also carries the grey
balance and the brightness of the stock: without it, 18% grey shows at only 6–11% of
display white through ACES 2.0 SDR.

**To grade in ACES**, replace node 4 by these nodes. With no grade in 4b, they give the same
picture as node 4 alone:

```
4a ACES Transform                  Input Transform ADX 16 - CSC, Output Transform ACEScct - CSC
4b grade                           any number of nodes, in ACEScct
4c ACES Transform                  Input Transform ACEScct - CSC, Output Transform of the display
```

**ACES Transform** is an effect of the Effects library. For SDR, choose the output
transform of the display. For HDR, choose one of its peak brightness, such as P3-D65
ST2084 (1000 nit). Use the same **ACES Version** in 4a and 4c.

**Set it up in this order:**

1. In node 3, set **Locus Stock** to the stock of the roll. It is Off at first, and
   Exposure, Shadows, Grey Lift and the trims only work as described below once it is set.
2. In node 3, set **Grey Lift** to the ACES version of node 4.
3. Balance the roll with **Trim R/G/B** on something neutral, at a normal exposure.
   Expect to need this on most rolls. Use the same trims for the whole roll.
4. Correct each frame with **Exposure**.
5. Raise **Shadows** if the deep shadows look closed.
6. For a grade in 4b, first set the timeline color space to ACEScct in **Project Settings
   → Color Management**. With **Use separate color space and gamma** ticked, set ACES
   (AP1) and ACEScct. The HDR palette and other tools that follow the timeline then act
   correctly.

The same chain runs on ADX10, a scale that is easier to read on the scopes:

| | ADX16 | ADX10 |
|---|---|---|
| **Node 2** | `Vision3 to ADX16.cube` | `Vision3 to ADX10.cube` |
| **Node 3, Encoding** | ADX16 | ADX10 |
| **Node 4 or 4a, Input Transform** | ADX 16 - CSC | ADX 10 - CSC |
| **Film base, code value** | 1520 | 95 |

Switch all three together. A mix gives a strong colour cast. The picture and every slider
value are the same in both. The notes inside the files call the two inputs ADX (16-bit)
and ADX (10-bit). Values above code 1023 pass from node to node in floating
point; do not store ADX10 in an integer file.

| Setting | What it means |
|---|---|
| **Corridor** | 3.30. Node 1 is shared with the C-41 path |
| **One table, four stocks** | 50D, 200T, 250D and 500T all use the same table of an encoding, built on the family-average dye basis. Stock selection enters only at node 3, through the printer-light trims and Locus Stock menu |
| **Printer lights** | The Academy decode assumes a reference film this stock does not meet, leaving a balance offset and grey-axis channel spread. Locus Stock applies modelled grey trims that place a datasheet-exposed 18% grey at 0.18 on each channel after decoding, with Grey Lift Off. Without them, that grey decodes 0.34 stops dark on 50D, 0.58 on 250D and 0.08 on 200T, and 0.07 stops bright on 500T. Because the rig and roll add their own offset, dial the sliders once per stock and rig on a known neutral. They act as offsets from the grey trims. With Locus Stock set, a trim is worth its density at mid-grey and shrinks towards the unexposed film, where 30–61% of it is left. The black takes less tint than from a constant density, and a slight cast can remain. The [ColorChecker calibration](colorchecker.md) reports trims from a chart frame: a fit to the engine's model, and separate Neutral 5 trims that make the chart's own mid-grey decode neutral |
| **Locus Stock (node 3)** | Set it to the roll's stock; it starts Off. Exposure, Shadows, Grey Lift and the trims along the film's curve need it. With Locus Stock Off, the grey trims are absent, the sliders carry the whole trim, Exposure adds one density to every tone, the black included, and an exposure change in the grade (4b) roughly halves the cast |
| **Exposure (node 3)** | Corrects the camera exposure of a frame, in stops. It moves each tone along the stock's own curve, and the unexposed film stays close to black. Use it for a frame that is too dark or too bright. Large positive settings also lift the black and the noise of deep shadows |
| **Shadows (node 3)** | The ACES output transform squeezes the deep shadows. Shadows eases them up before it, from 1 stop under mid-grey down. 0 is off, 1 a moderate lift. The black gets lighter, and the shadows lose some contrast and colour: a choice by eye |
| **Grey Lift (node 3)** | Shows a correctly exposed 18% grey at 18% of display white, with Exposure at 0. The ACES SDR output transforms alone show it near a tenth. Set it to the version of the output transform: `ACES 2` or `ACES 1`. On `ACES 2` the grey shows at 29 nits through HDR 1000 nits, and scene white near 149. `Off` leaves the grey at 0.18 in ACES, for a project that sets its own brightness in the grade (4b). Use one of the two: with Grey Lift on, a general lift in the grade (4b) counts twice. It needs Locus Stock |
| **Accuracy** | Lossy by construction: ColorChecker dE2000 averages 6.3–7.3 after printer-light trims against the scene-linear route, with effective contrast at 0.93–0.99 of scene contrast and a mid-grey channel spread of 9–11%. The scene-linear route below is the model reference for that figure and the choice for graded work. This chain provides its finished rendering |
| **Print look** | Optional: Resolve's built-in "LMT Kodak 2383 Print Film Emulation", between the grade (4b) and 4c. The table expects linear ACES (ST 2065-1, AP0). In this chain, place a Color Space Transform from ACEScct to ACES linear before it and one back to ACEScct after it |

The **scene-linear route** is the scene-referred path for graded
work. Each stock's own table inverts that stock's characteristic curves and
outputs scene-linear DaVinci Wide Gamut. It departs from the ACES chain at node 2,
and the table must match the scanned stock.

```
1  Preshaper 3.3.dctl                   linear to density, over the 3.30 corridor
2  Vision3 <Stock> to Scene DWG.cube    scanner density to scene-linear DaVinci Wide Gamut
3  display transform                    CST (DaVinci Wide Gamut / Linear to timeline), then grade
```

| Setting | What it means |
|---|---|
| **Corridor** | 3.30. Node 1 matches the ACES chain |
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
intended place to bring it to taste. Its Gamma starts at 1.00, the contrast of the
print table alone.

### Deep shadows on a display

A paper stops separating tones before the negative does. On the model, Endura Premier
prints everything from about 2.9 stops under mid-grey as one black, while a Portra 160
negative still holds detail to about 4.3. A print in the hand also reflects some light
from its surface, which the print tables leave out. A constant added to the finished
print imitates that light and gives haze, because the paper has already removed the
detail. `Print Shadows` at node 3b therefore works on the negative's density, ahead of
the table. It opens the deep shadows alone and leaves mid-grey and the lighter tones as
they are.

The idea comes from ACEScct. That encoding is ACEScc with a toe: below a join, its
logarithmic curve becomes a straight line in linear light, with equal value and slope at
the join. Node 3b gives the negative's density the same shape, channel by channel. The
numbers are this project's own. ACEScct joins about 4.5 stops under mid-grey, where these
papers are black already. This node joins just under mid-grey, at k = 0.205 against 0.22.

Each paper has its own strength, and all stocks on it share that strength. The strength
puts the film's black, with its distance from mid-grey scaled by 0.80, where the print
reaches 0.90 of its maximum density. That point comes from ISO 6846, a standard for
black-and-white paper. At the default Gamma of 1.00 the film's black then prints at L\*
1.9 to 3.2, against 0.0 to 0.6 without the node.

The table at node 4 does the second half. A print's own black still reflects about half a
percent of its white, which would leave the lowest code values of a display unused. The
table subtracts that light in linear light, in full at the black and fading out by mid-grey. Mid-grey
and the lighter tones stay as the paper gives them. With node 3b on, the film's black prints just above the display's black, at codes 28 to 46 of 1023, and
dark greys stand further apart. A saturated dark colour can lose the tone of a channel that
lies below the paper's black. Each table's header states the amount.

This is a rendering choice, judged by eye in Resolve. No measurement supports it, and no
paper does it. Dark colours become slightly calmer.
[The knowledge note](../knowledge/idealised-print-on-a-display.md) shows where the paper
loses the detail, compares other corrections and gives the relation to ACEScct in full.

Stopping before the print stage yields the following in each process:

| Process | Without print emulation |
|---|---|
| **C-41** | Multiplying node 2 by 3.30 gives Status M density, a defined published metric, though not a viewable image. Grading from it is a deliberate choice that leaves inversion and look creation to the colourist |
| **ECN-2** | The ACES and scene-linear routes carry no print stage. On the ACES route, node 4 brings the negative through ACES, where Resolve's "LMT Kodak 2383 Print Film Emulation" is an optional print look. The scene-linear route delivers the scene at node 2, ready to grade |
| **E-6** | No print stage exists. Reversal film is viewed directly, so the chain is colorimetric throughout |

---

[method.md](method.md) sets out the reasoning behind each stage, and
[PROJECT.md](../PROJECT.md) documents every parameter of every node alongside
the known systematics of the pipeline.
