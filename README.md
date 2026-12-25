# Film Scan Calibration

Colour transforms for camera-scanned film, derived from manufacturer
datasheets. No curve is adjusted by eye.

[Sample results](#sample-results) · [What this does](#what-this-does) · [How it works](#how-it-works) · [What is provided](#what-is-provided) · [Using the tables](#using-the-tables) · [Scanning a roll](#scanning-a-roll) · [Regenerating the tables](#regenerating-the-tables) · [Building for another apparatus](#building-for-another-apparatus) · [Limitations](#limitations) · [Documentation](#documentation) · [Related projects](#related-projects) · [Licence](#licence) · [Credits](#credits)

## What this does

The colour of a camera scan depends on the light source, the sensor and, on
colour negative film, the orange mask. The usual remedy is a set of
per-channel curves, adjusted until a known grey renders grey. This project
models the optical behaviour of the film from published spectral data and
lands the result on a defined colorimetric standard. A script generates every
transform from datasheet measurements, and no stage inspects the photograph.

> [!IMPORTANT]
> **The shipped `.cube` files are built for a monochrome camera and for seven
> Bayer cameras.** The twenty-one tables that read a scan ship in nine
> builds. The general monochrome build assumes a sensor with no colour filter
> array and a flat spectral response. One sensor-specific monochrome build
> uses the published response of a measured camera assembly, and the general
> build is the weaker set beside it
> ([A monochrome camera](#a-monochrome-camera)). Each of the other seven is
> built for one Bayer body. On any other Bayer camera, the general monochrome
> build is an approximation that degrades in dense tones. Naming the camera
> removes it ([A Bayer camera](#a-bayer-camera)). The twenty-nine print tables
> take Status M density as input and suit any camera.
>
> This is a research pipeline, developed on one apparatus: a Sony a7R III
> over a CuteNew RGB Pro Light Source, a narrowband RGB LED panel. The maker
> is named only so readers can reproduce the setup. It has no affiliation
> with or sponsorship of this project. No output has been checked against a
> physical reference measurement. Read [Limitations](#limitations) before
> relying on any figure here.

### Common questions

<details>
<summary><b>What is being published?</b></summary>

A method, its implementation, and one worked instantiation. The method derives
a transform from the film's published spectral behaviour and the measured
spectrum of the scanning apparatus. The engines in `engine/` compute that
transform and emit lookup tables. The forty-five `.cube` files are the output for
one particular light source. Given the two apparatus measurements, anyone can
build the equivalent for their own rig from the same engines and film data.

</details>

<details>
<summary><b>How does this differ from adjusting curves until a grey renders grey?</b></summary>

Neutral alignment solves for a transform that makes one reference patch
neutral. That solution is not unique: many transforms neutralise the same
patch while disagreeing everywhere else. Here, published spectral data fixes
the transform before any frame is examined. The output lands on Status M
density, CIE XYZ under D50 or, for motion picture negative, the scene exposure
recorded by the stock's characteristic curves. The cost is rigidity. Neutral
alignment adapts to any apparatus, whereas these tables are built for one.

</details>

<details>
<summary><b>Why does no stage inspect the photograph?</b></summary>

A stage that reads image content cannot distinguish a colour cast from a
coloured scene. Nothing here samples a patch or estimates an illuminant. The
light a frame was shot in survives into the output, and every frame on a roll
receives an identical transform.

</details>

<details>
<summary><b>Why take the film's behaviour from published data?</b></summary>

This project measures the apparatus and takes the film from published
spectra. Reading a known target through the whole chain is more adaptive and
needs no literature, yet yields one fused number with no way to attribute an
error. Separating the two allows naming and bounding a systematic error.

</details>

<details>
<summary><b>Is narrowband illumination a requirement?</b></summary>

Yes. It is the only constraint the method places on an apparatus. Each
exposure must interrogate the film near a single wavelength, keeping channel
crosstalk small at the point of measurement. The engines integrate whatever
spectrum is supplied, so the wavelengths themselves are not prescribed. A
broadband source lies outside the design, and no part of this pipeline models
one.

</details>

<details>
<summary><b>What does it take to build these for a different apparatus?</b></summary>

Two measurements, of which one is usually free: the illuminant spectrum and,
for a Bayer camera, its sensitivity. A monochrome sensor of constant response
cancels out of a density measurement, and `data/cameras/` holds measured
sensitivities for forty-four Bayer bodies. Of the forty-five tables, only the
twenty-one that convert a scan into a standard or into the scene need
rebuilding. The twenty-nine print tables take Status M density as input and are
valid on any apparatus.
[Building for another apparatus](#building-for-another-apparatus) gives the
formats and the metrics to read afterwards.

</details>

<details>
<summary><b>Does a different camera change the result?</b></summary>

By a bounded amount, mostly in dense tones. Read through a colour negative's
orange mask as in the tables, the a7R III sits under 0.12 D from the
monochrome model below a peak dye density of about 1.2, and up to 0.78 D at a
dense yellow. Among the forty-four measured sensitivities, scan density
spreads by about 0.007 D in a light tone and by up to 0.17 D at a dense
saturated colour. Naming a camera at build time removes the approximation.

</details>

<details>
<summary><b>Has any of this been checked against a physical measurement?</b></summary>

No. The single external comparison available is qualitative, and every
quantitative figure in this repository is otherwise the model reporting on
itself. The missing test is a grey-ramp exposure series, a ColorChecker frame
and colour-separation wedges, exposed on film and read on a spectrophotometer.

</details>

<details>
<summary><b>Can these tables tell one colour negative stock from another?</b></summary>

Partly. The modelled dyes cannot: the fit infers three curves from one
aggregate published curve, which cannot determine three components. The orange
masks do differ and come directly from the datasheets without inference,
though that difference reaches the print tables away from the neutral axis
only. [Limitations](#limitations) gives both figures.

</details>

<details>
<summary><b>May these tables be used commercially?</b></summary>

Yes, with attribution on the data. [Licence](#licence) gives the terms, which
differ between the code, the tables and the imported camera sensitivities.

</details>

## Sample results

Frames from the author's own rolls, published unmodified at their exported
resolution. Each image embeds a Display P3 profile for colour-managed
browsers.

### Reversal, through `E100_XYZ_D50.cube`

<img src="docs/samples/e100_perth-22.jpg" alt="A shaded urban plaza with picnic tables and planted beds" width="100%">

<img src="docs/samples/5294_tas-14.jpg" alt="Autumn trees lining a suburban road, seen past an open car door" width="49%"> <img src="docs/samples/5294_tas-29.jpg" alt="A person seated in a café booth, seen through the window from the street" width="49%">

*Ektachrome E100 at the top, Ektachrome 100D (5294) in the pair beneath. One
table, `EktachromeE100_dye_density.json`, serves E100 and 100D/5294–7294: the
two share an emulsion, and their dye curves agree to 0.006–0.011 D.*

> [!NOTE]
> These three frames are **high dynamic range**: Lightroom JPEG exports with
> an ISO 21496-1 gain map. A display and browser that support gain maps show
> highlights above diffuse white. Elsewhere the frames show their standard
> dynamic range base. A resize discards the gain map, so these three stay at
> full size.

### Colour negative, through RA-4 print emulation

<img src="docs/samples/portra400-10.jpg" alt="A carnival game stall beside a fairground ride" width="49%"> <img src="docs/samples/portra400-11.jpg" alt="A prize stall at a fairground, with inflatable rides beyond" width="49%">

<img src="docs/samples/portra400-13.jpg" alt="A road intersection in low sun, with people waiting to cross and a fairground ride rising above the treeline" width="49%"> <img src="docs/samples/portra400-15.jpg" alt="A white weatherboard building with a picket fence, beside a gravel path and lawn" width="49%">

<img src="docs/samples/portra400-2.jpg" alt="A person bending to search the seabed by hand in shallow surf" width="49%"> <img src="docs/samples/portra400-19.jpg" alt="A horse sculpture beside a coastal path" width="49%">

<img src="docs/samples/fujicolor100_ca-17.jpg" alt="Tall-masted vessels moored along a harbour boardwalk" width="49%"> <img src="docs/samples/fujicolor100_ca-19.jpg" alt="A moored fishing boat with waterfront buildings behind" width="49%">

*The first six frames are Portra 400 printed onto Endura Premier, the final
pair Fujicolor 100 onto Fujicolor Pro Laser. Each stock pairs with its own
manufacturer's paper.*

The print stage has no verified reference ([Limitations](#limitations)).
These frames carry the author's own `Print Adjustment` trim, which lowers the
gamma about the pivot to soften contrast. The node is optional, and its
defaults leave the image unchanged.

## How it works

A scan enters as linear data. It leaves on a defined density standard or, for
Vision3, decoded to the scene through the stock's own characteristic curves.
The only measurement taken from the roll is the density of its clear film
base.

<img src="docs/figures/c41-node-plate.jpg" alt="Six panels of one frame at successive stages: two orange negatives, a dark positive, a second similar positive, a saturated print, and the delivered frame." width="100%">

*The same frame after each stage of the colour negative chain.*

Panels 1 and 2 are still negative. The logarithm in panel 3 produces the
positive, and no stage performs a tone flip.
[docs/resolve.md](docs/resolve.md#what-each-node-does) reads the chain node by
node, and [docs/method.md](docs/method.md) explains why each stage exists.

## What is provided

Fifty DaVinci Resolve `.cube` tables on a 65³ grid, covering three
processes, all generated by the engines in `engine/`.

- **Colour negative (C-41)**, twelve stocks: Portra 400, Portra 160, Ektar 100,
  Gold 200, Ultra Max 400, Pro Image 100, Portra 800, Fujifilm 400, Fujifilm
  200, Fujicolor 100, Superia Premium 400 and Pro 400H. Each lands on Status M
  density and on an RA-4 print emulation. Kodak stocks print on Endura Premier
  or on the lower-contrast Portra Endura in standard dynamic range. Fujifilm
  stocks print on Fujicolor Pro Laser in standard dynamic range, or as a
  digital minilab print of the camera scan, with calmer colour (beta,
  [Known limitations](PROJECT.md#known-limitations)). A second minilab table per
  stock uses the light of an SP-3000 scanner chart of unverified origin.
- **Reversal (E-6)**: Velvia 100, Velvia 50, Provia 100F and Ektachrome
  E100/100D, landing on colorimetric D50 XYZ.
- **Motion picture (ECN-2)**: Kodak Vision3 50D, 250D, 200T and 500T. One
  shared table lands the family on ADX16 code values (SMPTE ST 2065-3) over
  Academy Printing Density, as the entry to an ACES timeline. Locus Stock
  places a datasheet-exposed 18% grey at 0.18 in ACES, and printer-light
  trims on a known neutral absorb the rig and the roll. A secondary route
  lands each stock on scene-linear DaVinci Wide Gamut through its
  characteristic curves and spectral sensitivities, giving a per-stock model
  estimate of scene exposure for graded work.

**Which camera each table suits.** The twenty-nine print tables take normalised
Status M density, a published standard, so they are valid on any apparatus.
The twenty-one tables that convert a scan into a standard or into the scene
are built for this one light source and for a camera: a **monochrome camera**,
or one of seven Bayer bodies ([A Bayer camera](#a-bayer-camera)).
[Building for another apparatus](#building-for-another-apparatus) covers any
other camera and other LEDs.

The DCTL nodes of the Resolve chain accompany the tables, along with two
raw-to-EXR converters: one for Bayer and pixel-shift raw files, and one for
sensors without a colour filter array. The converters also anchor each roll to
its film base. A ColorChecker calibration performs experimental model
matching: it fits the controls of the C-41 print chain or the ECN-2 ADX16
chain to one chart frame of a scanned roll, as a candidate correction
([docs/colorchecker.md](docs/colorchecker.md)).

> [!NOTE]
> A script in `engine/` regenerates every table from the data in `data/`. No
> table has been adjusted by hand.

## Using the tables

Grading material that is already converted and anchored needs only DaVinci
Resolve.

1. From the [latest release](../../releases/latest), download the `.dctl`
   files, the archive of the tables that read a scan, and the print tables
   for the stock. Each camera archive holds the build for that body
   ([A Bayer camera](#a-bayer-camera)), and `monochrome.7z` holds the general
   build for a monochrome camera
   ([A monochrome camera](#a-monochrome-camera) lists the sensor-specific
   build).
2. Copy the `.cube` and `.dctl` files into Resolve's LUT folder. Reversal
   tables take the shaper pair of their corridor: 5.0 with a monochrome
   archive, 5.25 with a Bayer camera archive.
3. Apply the [Resolve settings](#resolve-settings) below.
4. Build the node chain for the film process, following
   [docs/resolve.md](docs/resolve.md).

### Resolve settings

> [!IMPORTANT]
> The tables depend on these settings, and two of the HDR settings fail
> silently: the viewer shows blown-out highlights while the scopes read
> normally.

Every grade needs two settings in **Project Settings → Color Management**:

- Set **3D Lookup Table Interpolation** to **Tetrahedral**.
- Keep **Color science** on **DaVinci YRGB**.

An HDR grade needs four more:

1. In **Project Settings → Color Management**, tick **Use separate color space
   and gamma** and set the output to **P3-D65** and **ST2084**.
2. On the same page, tick **Display HDR on viewers if available**.
3. Open **Preferences → System → General**, tick **Use 10-bit precision in
   viewers if available** and restart Resolve.
4. On a Mac with an XDR display, open **System Settings → Displays** and set
   **Preset** to **HDR Video (P3-ST 2084)**.

Reversal film needs one more step at the output. In the Color Space Transform
that ends the chain, untick **Use Standard HDR Conversions** to unlock
**Apply Forward OOTF**, then untick **Apply Forward OOTF**.
[docs/resolve.md](docs/resolve.md#e-6-reversal-film) gives the full setting.

## Scanning a roll

Each frame is three exposures. The light source fires its red, green and blue
channels one at a time, producing three raw files per frame in that order.
Fix aperture, ISO and LED drive level for the roll. Keep one exposure time per
channel for the whole roll, short enough that the clear film base stays below
sensor clipping. Capture the roll's clear film reference first: the converter
offers frame 0001 as the D-min frame and accepts any other frame number. A
plain-light set, with no film in the gate, is optional.
[docs/resolve.md](docs/resolve.md#scanning-a-roll) gives the full procedure.

One program runs before Resolve. It converts the roll and anchors it in one
pass:

```
raw captures  →  raw_to_exr.py  →  anchored linear EXRs  →  Resolve
```

**`engine/scan/raw_to_exr.py`** merges the three exposures of each frame into
one ZIP-compressed half-float linear EXR, which Resolve imports unmodified.
Run it with no arguments for an interactive session, or directly:

```bash
python3 engine/scan/raw_to_exr.py --in-dir /path/to/roll --mode superpixel --no-flats \
    --roll V100-A --film-family reversal
```

`--mode superpixel` reads single-shot captures, and `--mode pixelshift` reads
a pixel-shift composite. The reader routes on file content, ignores the
extension, and refuses any file whose structure mismatches the mode.
`--flats R G B` names three captures with no film in the gate, one per
channel, for a vignetting-only correction. `--no-flats` omits it. The
converter also merges the flats into `plain.exr`, the plain-light set of the
anchor measurement.

**Every roll has a D-min frame**: the developed clear leader of a reversal
roll, or the unexposed rebate of a negative. Frame 0001 is the default, and
`--dmin-frame N` names another. A contact sheet of the numbered frames stays
on screen while the program asks. The converter merges the D-min frame first
and opens a region picker on it. It then multiplies each channel of every
frame by 10<sup>D-min</sup>, setting the film base to 1.0 (density 0) in every
file. Frames go to a roll-named folder inside the scan folder, with the anchor
record `<roll>.json` beside them. A plain-light set adds a
datasheet-comparable density scale to that record. The anchor does not depend
on it.

**`engine/scan/mono_to_exr.py`** serves a sensor with no colour filter array,
native or stripped. The two monochrome builds on the release serve this camera.
Nothing in the file tells a stripped array from an intact one, so the choice
of program declares the sensor. The program reads frames at full resolution
with no binning, averages a pixel-shift composite across its planes, and
anchors the roll in the same way. Keep monochrome files out of
`raw_to_exr.py`.

```bash
python3 engine/scan/mono_to_exr.py --in-dir /path/to/roll --no-flats
```

Both converters refuse a triplet of mixed image sizes, a sequence that is not
a whole number of triplets, and a repeated frame counter. Each of these would
merge the wrong channels into a plausible frame. A skipped counter gives only
a warning and prints the triplet assignment, because a capture deleted by
hand leaves the same gap. `engine/scan/decode_selftest.py` tests both
converters and the numeric core of the anchor without sample files, and
exits non-zero on any failure.

Neither converter is tied to a camera body. Each reads the exposure time from
the file and divides it out, so frames in a set may differ in exposure. A
longer exposure reaches a D-max patch. Neither program restricts ISO: density
is a ratio of two frames, so any sensor gain common to both cancels. For the
same reason, aperture and ISO must stay fixed across a frame set. The anchor
measurement refuses a drifting aperture and warns on a drifting ISO, naming
the frames.

[PROJECT.md](PROJECT.md) documents every option of both converters and the
untested parts of the decode path.

**`engine/scan/raw_to_exr_personal.py`** is the Bayer converter with a roll
library. It writes each roll to `~/Pictures/Linear scan/<roll>/`, offers a
180-degree rotation for pixel-shift frames, and merges long-exposure
pixel-shift sets. The merge's black handling, its linearity limit and its
seam bound were measured on one Sony a7R III. Its docstring lists every
difference from `raw_to_exr.py`.

**[Film Scan](app/README.md)** is the project's macOS app. It does the work of
this converter and of the ColorChecker calibration in one window, and needs a
Mac with Apple silicon on macOS 15 or later. The app is a native program that
needs no Python. Its download is on
[its own release](https://github.com/OwlMightyCh/film-scan-calibration/releases/tag/app-v0.4.1).
The Python tools do the same jobs from a terminal.

## Regenerating the tables

`data/` holds everything the engines require, so a fresh clone rebuilds every
table without the datasheet PDFs:

```bash
python3 engine/c41/c41_statusm_engine.py --stock portra400
```

Each engine reports its own accuracy when it finishes, and every committed
table is one its script reproduces. Building requires `numpy`, `scipy` and
`colour-science`. The scanning programs also require `rawpy`, `OpenEXR`,
`tifffile` and `matplotlib`. The datasheet tracers, needed only to add a
stock, require `pdfminer.six`, `pdfplumber` and `PyMuPDF`.
[BUILDING.md](BUILDING.md) gives the command behind every table.

## Building for another apparatus

Each engine integrates the product of the illuminant spectrum and the sensor's
spectral response. The other inputs (dye curves, target responsivity and, on
the print path, the paper) belong to the film and to published standards. Only
the two apparatus terms change. An apparatus consists of a light source whose
narrowband red, green and blue channels fire one at a time, a camera focused
on the film, a holder that keeps the film flat, and one measured spectrum per
channel.

### A monochrome camera

A monochrome sensor has no colour filter, so one response curve serves all
three exposures. Its overall level cancels, because density is a ratio of two
integrals: a constant response moves no modelled density by more than
2 × 10⁻¹⁶ D. Its spectral shape does not cancel. The curve stays inside both
integrals, weighted by the emission of each LED, so its variation across each
LED band, tails included, reaches the density. The engines default to
`--sensor none`, a unity response with nothing synthesised in its place.
`monochrome.7z` holds this build, the general monochrome build. A response
tilting by 1% per 10 nm, a scenario measured on no sensor, costs under 0.008 D
up to a dye density of 1.8.

**A sensor-specific monochrome build.** The general build assumes a flat
response, and no measurement bounds that assumption for any camera. A
sensor-specific build replaces the assumption with a measured response of the
camera assembly. For a camera that has one, the general build is the weaker
set. The release carries one such build:

| Archive | Assembly | Source of the response |
|---|---|---|
| `QHYCCD_QHY600M-PH.7z` | QHYCCD QHY600M-PH: IMX455 detector and camera window | Ofek et al. 2023, PASP 135, 065001, Table 3 |

`data/sensors/` holds the reduced curve and its provenance. On the Portra 400
dye set, the modelled scan density of this build differs from the general
build by at most 0.017 D at equal dye amounts of 0.3, 1.2 and 2.5, and by
0.034 D at magenta 2.5. Three limits apply:

- The measurement describes one unit, with no lens.
- Another camera with the same sensor designation, a converted colour body
  included, has its own window and filter stack. It needs its own measured
  response.
- The curve is a quantum efficiency converted to a response per unit radiant
  power. The conversion assumes that the LED file records radiant power, and
  the export unit of that file is unconfirmed (PROJECT.md register #9).

### A Bayer camera

A colour filter breaks that cancellation, because the three channels do not
share one curve. `data/cameras/` holds measured sensitivities for forty-four
interchangeable-lens bodies from Canon, Nikon, Sony, Fujifilm and Panasonic,
imported from the Academy Software Foundation's `rawtoaces-data` library.
`data/cameras/index.json` lists the EXIF model strings and market names of
each body, and [BUILDING.md](BUILDING.md#per-camera-builds) lists every body
as `--sensor` expects it. Naming one is the whole change:

```bash
python3 engine/c41/c41_statusm_engine.py --stock portra400 --sensor Nikon_Z_f
python3 engine/reversal/reversal_transform.py velvia50-narrowband-d50 --sensor Canon_EOS_R6
```

A named build writes to `builds/<Body>/` and cannot overwrite the monochrome
tables in `builds/monochrome/`. Every cube header records the response that
built it.

**Builds on the release.** Each `.7z` archive on the release holds the
twenty-one tables that read a scan, in `c41/`, `ecn2/` and `reversal/`.
`monochrome.7z` holds the general monochrome build, and
`QHYCCD_QHY600M-PH.7z` the sensor-specific monochrome build
([A monochrome camera](#a-monochrome-camera)). Each Bayer camera archive
carries the `--sensor` name:

| Archive | Body |
|---|---|
| `Canon_EOS_R5.7z` | Canon EOS R5, also R5 C |
| `Canon_EOS_R5m2.7z` | Canon EOS R5 Mark II |
| `Nikon_D850.7z` | Nikon D850 |
| `Sony_ILCE-7RM2.7z` | Sony a7R II |
| `Sony_ILCE-7RM3.7z` | Sony a7R III, also a7R III A |
| `Sony_ILCE-7RM4.7z` | Sony a7R IV, also a7R IV A and a7R V |
| `Fujifilm_GFX_100.7z` | Fujifilm GFX 100, also GFX 100S |

The aliases match `data/cameras/index.json`. The Nikon Z 7 and Z 7II are
reported to use the D850's sensor, though no measured response here confirms
that their colour filters match it. A body outside the table, a later model of
the same line included, has no measured response here. The print tables and
DCTLs are identical across cameras and ship as separate release files. The
reversal shaper pairs are separate release files too: `Preshaper 5.0.dctl` and
`Postshaper 5.0.dctl` pair with both monochrome archives, and the 5.25 pair
with every Bayer camera archive.

`--sensor` also accepts a JSON path with four equal-length arrays: `ssf_bands`
(wavelengths in nanometres) and `red_ssf`, `green_ssf` and `blue_ssf` (the
three responses). Any spacing and range serves: each channel is resampled onto
the integration grid and normalised to unit sum, so units do not matter and
the three channels need not share a scale. Curve shapes and the shared
wavelength axis must be right. For a **monochrome sensor with a measured
response**, repeat that one curve in all three keys. Quantum efficiency is a
response per photon. Multiply it by wavelength first, because the engines
weight the LED spectrum as radiant power. `engine/scan/qe_sensor_import.py`
records that reduction for the release assembly. The `--sensor none` default
is exact only as far as the response is flat across each LED band.

**Choose the reversal corridor with the camera.** A colour filter band-limits
the spectral tails of the light source. That changes the scanner density of a
dense transparency, and the input domain of the cube must cover it. The
engine prints the requirement on every build:

```
velvia50-narrowband-d50: corridor 5.00 D; this stock needs 4.75 D at dye 4.0
```

Both monochrome builds use **5.00**. The seven Bayer camera builds on the
release use **5.25**, which covers their Provia 100F requirement of 5.06–5.08
D. **5.25 is not a general Bayer constant.** Build once for the body, read
the line above, then rebuild with `--corridor` and pair the cubes with the
matching shaper DCTLs ([BUILDING.md](BUILDING.md#the-reversal-corridor)). The
colour-negative and motion-picture paths keep their 3.30 corridor with any
sensor.

### The light source

The engines read the measured spectrum of this apparatus's light source, the
CuteNew RGB Pro Light Source ([cutenewdesign.com](https://cutenewdesign.com)).
The figures quoted here are properties of the one unit measured.

Other LEDs need their own spectrum in the format of
`data/equipment/film_scanner_SPD_combined.csv`: a `wavelength_nm` column from
380 to 780 nm at 1 nm, and one column per measured channel. The engines read
`R100_G0_B0`, `R0_G100_B0` and `R0_G0_B100`, the red, green and blue channels
at full drive. Each channel is normalised to unit sum, so absolute calibration
is unnecessary. Any spectrometer covering 380 to 780 nm at nanometre-scale
resolution serves. Measure each channel alone at full drive and interpolate
onto the 1 nm grid.

Each channel's centre wavelength should fall near the absorption peak of one
dye. Matching 640, 544 and 450 nm is unnecessary. `portra_decompose.py`
reports the condition number of the crosstalk matrix, which runs 1.40 to 1.67
across the twelve C-41 stocks on this light source. A value near 1.0 means the
channels separate the dyes cleanly. A markedly larger value means they do not
resolve the dyes, and no later stage recovers that.

No public dataset supplies the illuminant spectrum of another rig. This
measurement is the one irreducible piece of new work.

### Then rebuild and read the metrics

Every engine reports its node-solve residual, its interpolation error and its
serialised round trip when it finishes. **Current state by stock** in
[PROJECT.md](PROJECT.md) lists what this apparatus produces, so a materially
worse residual points at the new inputs. The per-roll anchoring step stays
the same and remains required.

## Limitations

> [!WARNING]
> Please read this section before relying on anything above.

<details>
<summary><b>No figure has been checked against a reference measurement.</b></summary>

The transforms behave as intended qualitatively on real scans, but every
figure in this repository is the model reporting on itself. The missing test
is a grey-ramp exposure series, a ColorChecker frame and colour-separation
wedges, read on a spectrophotometer. For reversal, one scan of a transmissive
IT8 target would give the same check: the target ships with per-batch
reference colorimetry in the output space of the tables.

</details>

<details>
<summary><b>The modelled dyes cannot reliably tell the C-41 stocks apart.</b></summary>

No manufacturer publishes per-layer dye spectra for still film. Three dye
curves are inferred from one aggregate published curve, and one spectrum
cannot determine three components.

</details>

<details>
<summary><b>The orange masks of the stocks do differ.</b></summary>

The difference is 0.346 D across the twelve stocks, read directly from the
datasheets with no dye inference. A controlled mask-only experiment on Endura
Premier with the dyes and illumination held fixed gives up to 5.5 ΔE2000
off-neutral, while the grey ramps differ by at most 0.131 ΔE2000. That
experiment does not establish stock-independent grey ramps across the shipped
print tables, and no equivalent mask-only result is established for the Pro
Laser kernel.

</details>

<details>
<summary><b>Interimage effects are not modelled.</b></summary>

They arise during development, so a developed film already carries them in its
measured densities. The pipeline cannot predict them from datasheet data.
Reversal film relies on them more, because a transparency has no orange mask
to carry the same correction.

A suspected processing error that changes the coupling between layers on one
roll is a separate case. The experimental off-diagonal sliders of the optional
Density Crosstalk node may mitigate it. They are set by eye, or fitted to one
chart frame by the ColorChecker calibration, whose target is the engine's
model. Their correction of a known fault is demonstrated only on synthetic
faults in the model
([docs/resolve.md](docs/resolve.md#correcting-a-processing-error)).

</details>

<details>
<summary><b>The print branch renders an idealised print, by design.</b></summary>

It reproduces the paper's colour treatment, dye set, per-layer characteristic
curves and grey-axis lock. It omits enlarger veiling flare, surface glare and
viewing surround, which have no measured values. A physical print looks softer
than the render. Set final contrast in the adjustment node ahead of the print
cube. The branch borrows the paper's colour science to give a print look
without emulating one physical print. Darkroom variables and operator choices
change a physical print greatly, so no single print serves as a reference for
the path.

The Kodak lamp, its blue-filter proxy, and the 685 nm red laser line of the
Pro Laser render are nominal. Prints are viewed under D50, representing the
about-5000 K evaluation light each datasheet names. The Pro Laser path models
a hypothetical RGB laser enlarger with calibrated line powers. The Frontier
itself exposes paper from processed scan data, and its documented historical
blue/green lines do not establish fidelity to a Frontier print.

</details>

<details>
<summary><b>The scan tables embed one light source, and the general monochrome build a flat sensor response.</b></summary>

The general monochrome build assumes a sensor of flat spectral response, which
cancels out of a density measurement. A response that varies across an LED
band does not cancel. The project has measured no monochrome sensor, so the
general build is an approximation with no established bound. The error budget
carries a labelled scenario in its place. The sensor-specific monochrome build
rests on one published measurement of one assembly, and is the stronger set
for that assembly only. The illuminant is one measured set of LEDs.

</details>

<details>
<summary><b>A Bayer camera departs from the monochrome tables by an amount that grows with density.</b></summary>

Read through the orange mask of a colour negative as the tables do, the
a7R III sits under 0.12 D from the monochrome model below a peak dye density
of about 1.2. Its departure reaches 0.28 D at equal dye amounts of 2.5,
0.48 D in green at a dense magenta and 0.78 D in blue at a dense yellow. The
forty-four measured camera sensitivities also differ among themselves. Their
scan density spreads by about 0.007 D at equal dye amounts of 0.3, 0.12 D at
equal amounts of 2.5 and 0.17 D at magenta 2.5. Above a peak dye density of
about 1.2, that spread exceeds the surrogate-basis uncertainty of the
project, 0.027–0.058 D. Green moves most, because its LED is twice the width
of the other two. The mask passes red far better than blue, which raises the
weight of the long-wavelength tail of every LED. No second physical camera
has scanned film through the chain.

</details>

<details>
<summary><b>The reversal tables lose accuracy in the deepest shadows.</b></summary>

Against the full chain under tetrahedral lookup, the maximum error is 0.001 D
up to a dye density of 2.0 and 0.006 D up to 2.5, rising to 0.30 D by 3.4.
With no colour filter to band-limit the spectral tails of the light source, a
monochrome sensor cannot resolve the densest, most saturated states of a
transparency. The table then holds the nearest colour the scanner model closes
on, which the film cannot always produce. A share of those solutions carries a
negative dye amount, and PROJECT.md gives the counts. Lowering the corridor
from 6.0 to 5.0 D recovers part of the error, and no corridor recovers the
rest. A build named to a camera avoids it: 0.0005 D throughout on the a7R III,
and 0.0006 D on the GFX 100 except Velvia 50 at 0.0021 D. These figures belong
to the table. The half-float scan file holds 0.0002 D up to 4.2 D and coarsens
to 0.0013 D at 5.0 D and 0.0023 D at 5.25 D, so above about 4.6 D the file sets
the precision. The colour-negative
and ADX16 tables are unaffected, with round trips within 0.004 D across the
range those films occupy.

</details>

<details>
<summary><b>The Vision3 scene tables are a model estimate, unvalidated off the neutral series, and lose precision in deep shadows and at the top of each layer curve.</b></summary>

The datasheet's neutral series fixes one path through the film's colour
response, and the tables assume the simplest rule off that path. Another rule
reproduces the same neutral while decoding colours differently. Only
separation exposures on a measured roll can choose between them.

The output is linear exposure on a density-uniform lattice. Under tetrahedral
lookup, interpolation departs from the exact chain by 1.6–1.8% on average
within each stock's published characteristic span. Within that span, 84–85%
lies in cells whose corners all converged inside the published curves, at
1.5–1.7% mean and 7–8% at the 99th percentile. Cells straddling a shoulder
carry the tail, up to 23%, and a ColorChecker four stops under nominal
exposure reads up to 13–24% off in its worst channel. Finer sampling reduces
that lattice error, though the model itself is steep at the shoulder: a small
density change produces a large exposure change, magnifying every input error.
Beyond either end of a published curve the inverse clamps, synthesising no
exposure the sheet never documented. The build separately reports an operating
region of clean cells below a hundred times mid-grey. The table carries no
mark of it. Fitting the colour matrix on measured reflectances leaves a
2.2–2.6 ΔE2000 mean on its training set, and no frame has been checked against
a known scene.

</details>

[PROJECT.md](PROJECT.md) gives the evidence for each item under **Known
limitations**, with the bounded systematics register that quantifies every
effect currently known.

## Documentation

- **[docs/resolve.md](docs/resolve.md)**: using the tables, capturing and
  measuring a roll, and the node chain for each process.
- **[docs/method.md](docs/method.md)**: how the transforms are derived, and
  where their numbers come from.
- **[docs/colorchecker.md](docs/colorchecker.md)**: the ColorChecker
  calibration of the C-41 and ECN-2 chains: method, use, verification and
  limitations.
- **[app/README.md](app/README.md)**: the macOS app Film Scan: what it does,
  its requirements and its limitations.
- **[BUILDING.md](BUILDING.md)**: the command behind every table, per-camera
  builds, and the reversal corridor for a new body.
- **[PROJECT.md](PROJECT.md)**: the full technical reference, covering
  engines, every known systematic error, a glossary, invariants and known
  limitations.
- **[DATASHEETS.md](DATASHEETS.md)**: every source datasheet, with its
  publication code.
- **[knowledge/](knowledge/)**: literature notes behind the modelling
  decisions, each rating its sources for reliability.

## Related projects

This repository names two open-source projects. Neither contributes code or
data. Both are cited because the boundary against them is load-bearing.

**[NamiColor](https://github.com/Wavechaser/NamiColor)** (GPL-3.0) is a
generic film-scan lineariser: a logarithm, then a per-channel gain and offset
aligned by eye on a neutral reference. The nodes here perform the same
channel alignment, spectrally derived and metrically anchored. One
substitution fails: its negatives mode takes the logarithm of a quantity that
is already a density, which is not the inverse `Density to Linear.dctl`
supplies. Nothing is taken, so the obligations of GPL-3.0 do not arise.

**[spektrafilm](https://github.com/andreavolpato/spektrafilm)** (CC BY-SA 4.0)
is a forward film simulator that reaches the same datasheet-spectral
principles independently. This project adopts two architectural ideas from
it (the DIR matrix as an interimage stage, and grey-ramp pre-compensation) and
implements both independently. Neither gates a shipped table, and the
interimage stage stays at identity. Its measured quantities are deliberately
left out, for two reasons. On evidence, its per-stock dye densities come from
an unpublished refinement of a generic seed. On licence, its terms treat a
lookup table as a direct encoding of the profiles behind it, so a `.cube`
derived from that data would carry share-alike terms. [PROJECT.md](PROJECT.md)
sets out both boundaries, including the evidence that the spektrafilm
representation conflates crosstalk unmixing with the orange mask.

## Licence

The code in `engine/` and `app/`, the DCTLs and the documentation are
[MIT](LICENSE). The
released `.cube` files and the digitised data in `data/` are
[CC BY 4.0](LICENSE-DATA), with attribution required on redistribution. The
exception is `data/cameras/`, the measured camera sensitivities, imported from
the Academy Software Foundation's `rawtoaces-data` library and still under its
Apache-2.0 licence. The app includes the source of LibRaw 0.22.3 in
`app/native/third_party/`, used under the CDDL 1.0.

The manufacturer datasheets are copyright Kodak, Kodak Alaris and Fujifilm,
and are **not** distributed here. They are freely available product
literature, and [DATASHEETS.md](DATASHEETS.md) gives the publication code for
each. The curves in `data/` are this project's own tracing of those
documents. The pipeline builds from `data/` alone. The PDFs are needed only to
re-run the digitisers.

## Credits

Built by [OwlMightyCh](https://github.com/OwlMightyCh) with
[Claude](https://claude.com/claude-code) (Anthropic), Gemini (Google),
DeepSeek and GPT (OpenAI). The published commit carries a trailer naming each
model.

- **Claude Fable 5.2 and Claude Opus 5.5**: the engines, data, DCTL nodes and
  documentation. Opus 5.5 also built the C-41 dye refit under per-dye width
  bounds, the Locus Stock exposure compensation in both DCTLs, and the Density
  Crosstalk node with its per-layer slopes and experimental cross-layer terms.
- **Claude Opus 5.6**: the native macOS app's plan, checks and documentation.
- **Claude Sonnet 5.5**: delegated implementation.
- **DeepSeek V4.1 Flash 1214**: the code of the macOS app.
- **Gemini 4 Neon**: the interface design of the macOS app and prose editing.
- **GPT-6.3 Astra**: test runs of the macOS app and the design of its Minilab
  results page.
- **Claude Haiku 5.5**: code and document search.
- **Gemini 4 Carbon**: external methodology review and prose editing. As
  reviewer it found the Fujifilm 200 and 400 documentation error, the
  validation checks that read a shifted input domain, and the unregistered
  bounds of the grey-axis lock extension and the tricolor blue filter. It also
  gathered the patent evidence on interimage model forms. As editor it revised
  the prose of this README and the two guides in `docs/`, and flagged the
  documentation errors corrected with that revision. The shipped documents
  carry each correction.

Direction, the physical apparatus, every measurement decision and the
judgement of what counts as evidence are the author's. The light source was
bought at retail, and its maker had no part in this work.
