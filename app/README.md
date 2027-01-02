# Film Scan

Film Scan is the macOS app of the [Film Scan Calibration](../README.md)
project. In one window, it runs two jobs from that workflow. The converter
turns a roll of raw camera scans into linear EXR files anchored to the film
base. Calibration fits the project's DaVinci Resolve chain to a ColorChecker
Classic frame shot on the roll. The app does not invert, grade or render a
picture. That work happens in Resolve through the project's `.cube` tables and
DCTLs.

> [!IMPORTANT]
> **Film Scan is a tool for the Film Scan Calibration project.** An output
> roll is a linear record of the film: a negative stays a negative until the
> project's tables convert it in Resolve. The calibration result is a set of
> slider values for the project's DCTLs. Read the project's
> [README](../README.md) first:
> it explains the method, the tables and their limitations. The project is a
> research pipeline, developed on one apparatus, and no output has been checked
> against a physical reference measurement.

## Compatible film stocks

The converter does not depend on the film stock. It converts any colour
negative or reversal roll. The project ships tables only for the stocks below,
and calibration offers only the stocks marked Yes in its column.

| Process | Stocks | Conversion | Calibration |
|---|---|---|---|
| Colour negative (C-41) | Kodak Portra 400, Portra 160, Portra 800, Ektar 100, Gold 200, Ultra Max 400, Pro Image 100; Fujifilm 400, Fujifilm 200, Fujicolor 100, Superia Premium 400 | Yes | Yes |
| Colour negative (C-41) | Fujifilm Pro 400H | Yes | No |
| Motion picture (ECN-2) | Kodak Vision3 50D, 250D, 200T, 500T | Yes | Yes |
| Reversal (E-6) | Velvia 100, Velvia 50, Provia 100F, Ektachrome E100/100D | Yes | No |

- **Fujifilm Pro 400H** has no published spectral sensitivity data, which
  calibration needs. The project's tables for this stock still apply.
- **Reversal film** has no calibration route.
- **The C-41 calibration paper** follows the stock: Portra Endura and Endura Premier
  for a Kodak stock, the two Minilab print tables for a Fujifilm stock. ECN-2 calibration uses
  no print paper.

## Cameras and light source

The scans are trichrome captures. The light source fires its red, green and
blue channels one at a time, producing three raw files per frame.

**Conversion** reads raw files from a camera with a colour filter array:
single-shot captures (superpixel), pixel-shift composites and pixel-shift sets
with a longer second exposure. It is not tied to a particular camera body.
Files from a sensor with no colour filter array go through the project's
command-line converter
[`mono_to_exr.py`](../engine/scan/mono_to_exr.py).

**Calibration** needs one of the nine camera builds on the project's release:

- Canon EOS R5, R5 C
- Canon EOS R5 Mark II
- Fujifilm GFX 100, 100S
- Nikon D850
- Sony a7R II
- Sony a7R III
- Sony a7R IV, a7R V
- QHYCCD QHY600M-PH
- Monochrome (general)

C-41 calibration is offered on the seven Bayer bodies: its sheet model reads
the camera's spectral sensitivity from the project's camera data. The two
monochrome builds serve ECN-2 stocks only. On the general monochrome build the
ECN-2 route assumes a unity sensor response.

Calibration also requires the CuteNew RGB Pro Light Source, a narrowband RGB
LED panel. The project's camera tables are built for its measured spectrum.
The maker is named only so readers can reproduce the setup, and has no
affiliation with or sponsorship of this project. On first run, the app asks
for the camera and light source. With **Other light source**, conversion works
and calibration stays blocked.

## Conversion

Open a folder of raw captures. The workflow has five steps: **Setup**,
**Measure**, **Review**, **Convert** and **Done**.

- **Setup** takes the roll name, the film family (negative or reversal), the
  capture mode and the orientation (quarter turns and flips). On the contact
  sheet, the user marks the D-min frame, an optional D-max frame and an
  optional flat. The D-min frame shows clear film base: the developed clear
  leader of a reversal roll or the unexposed rebate of a negative. The flat is
  one set of three captures with no film in the gate.
- **Measure** places a box on each marked frame for the user to confirm.
- **Review** shows the anchor measurement and its warnings. The app skips this
  step when every anchor is clean. Turning off the setting **Skip when anchors
  are clean** disables the skip.
- **Convert** writes one linear EXR file (half-float, ZIP-compressed) per
  frame. The converter multiplies each channel of every frame by
  10<sup>D-min</sup>, so the film base reads 1.0 in every file.
- **Done** lists the written frames and provides **Reveal in Finder**. On a
  negative roll, **Calibrate this roll** opens the roll in Calibration.

By default, the app writes the roll to `~/Pictures/Linear scan/<roll>/`, with
the anchor record `<roll>.json` beside the frames. When the folder already
holds a conversion, the app asks how to proceed. **Keep both** is the default
and writes the new frames under another name. **Replace** overwrites the
earlier frames.

## Calibration

Calibration is optional. Its slider values are a candidate correction for
the frame they were fitted to: they depend on the roll's anchor, the chart's
light and exposure, the scanner and the stock model. Check them on a second
frame before other frames use them. Open an anchored EXR roll that
holds a ColorChecker Classic frame. The workflow has
three steps: **Setup**, **Run** and **Results**.

- **Setup** takes the chart frame, the four corners of the chart grid, the
  stock and the camera.
- **Run** fits the chart patches through the project's Resolve chain.
- **Results** lists the slider values to set in Resolve. An ECN-2 roll gets
  Trim R, G and B for the project's `Printer Lights ADX.dctl`, with the Locus Stock,
  Exposure and Grey Lift they were fitted at. The info button of a node
  shows its instructions and defaults. **Diagnostics** holds the fit, the flags
  and the model notes.

An ECN-2 roll gets one node, **Printer Lights ADX**, directly after the
`Vision3 to ADX16` or `Vision3 to ADX10` table. Set its Encoding to the table in use: the
trims are densities and serve both. Set Locus Stock, Exposure and Grey Lift to the listed
values, enter the three trims, then correct the exposure of each frame with Exposure.
The app fits at Grey Lift ACES 2. For a project with an ACES 1.0 output transform, fit with the
command-line tool and `--grey-lift aces1`.

A C-41 roll gets three nodes, in this order after the Status M table:

1. **Density Crosstalk**: three slopes from the five lightest greys. They set
   the tone and colour balance of the roll.
2. **Print Adjustment**: Gamma, Gain R, G and B and Locus Stock. Gamma starts at
   1.00 for every stock. A film with more
   contrast than the project's model of it can get a lower Gamma, and the page
   says so. Start every frame of the roll from that Gamma. A shadow on the chart
   looks the same, so check that its light is even.
3. **Density Crosstalk** again, with the colour matrix: six values that move the
   colours towards the published colours of a real chart. This node is
   optional. Leave it out for a correction of the greys alone.

The project's `Print Shadows.dctl` follows these nodes, directly before the print
table. Set its Paper to the paper of that table. It opens the deep shadows for a
display and needs no calibration, so the page lists no value for it and its scores and
previews leave it out.

The **Gamma** slider sets the contrast of a shot. Gain R, G and B follow it, so
the greys stay balanced without another run. **Matrix strength** scales the
matrix from 100% down to 0%. At 0% the third node is left out. The matrix
belongs to its own roll. It aims at the chart's colours in daylight, so use a
chart frame in daylight. The scores compare the plain table and the matrix with
the published colours. When the chart cannot give a matrix, the page says why
and the first two nodes stay valid.

**Print table** chooses the table that the matrix is for. Each table has its own
matrix, and a switch needs no new run. For a Kodak stock the choice is Portra Endura or
Endura Premier, which has more contrast. For a Fujifilm stock it is the project's own scanner
(`_Minilab_`) or the light of an SP-3000 scanner chart (`_MinilabSP3000_`),
whose colours are slightly calmer. The origin of that chart is unverified.

When a slope reaches its limit, the page warns that the values may be unreliable.
Copying still works. Glare or a shadow on the chart can cause this. A chart frame
in even light corrects it.

The app writes `report.html`, `report.json` and `matrix.json` to
`<roll>/colorchecker_calibration/`, and `matrix_premier.json` for a Kodak stock or
`matrix_sp3000.json` for a Fujifilm stock. A result of an earlier version keeps its own
Gamma and tables: run its chart again for the present ones. For an ECN-2 result of version 0.4.10 or
earlier, the page asks for a new run and offers no values. For a C-41 roll,
`report.html` also states how strongly the film separates colours against the
project's model. It is information only, and no value depends on it.
The project's
[ColorChecker calibration](../docs/colorchecker.md)
page describes the method, its verification and its limitations.

## Requirements

- A Mac with Apple silicon running macOS 15 or later.
- DaVinci Resolve Studio, the paid edition, for the work after the app. The
  project's nodes are DCTLs, which the free edition does not run.
- The project's `.cube` tables and DCTLs from its
  [release](https://github.com/OwlMightyCh/film-scan-calibration/releases/latest).

Download `Film-Scan-0.4.11.zip` from the
[app's release](https://github.com/OwlMightyCh/film-scan-calibration/releases/tag/app-v0.4.11),
unzip it and move **Film Scan** to Applications. The app is not notarised by
Apple. On first launch macOS blocks it: open **System Settings > Privacy &
Security** and choose **Open Anyway**. The app needs no Terminal, Homebrew or
Python. To build it from source,
see [docs/building.md](docs/building.md).

## Limitations

<details>
<summary><b>The calibration is tested on a few scanned rolls.</b></summary>

The C-41 calibration is tested on two Portra 160 rolls and one roll each of
Portra 800, Gold 200, Fujifilm 400 and Fujifilm 200, all scanned with a Sony a7R III. The
Gold 200 and Fujifilm 200 chart frames reach a slope limit, so their values may be
unreliable. The ECN-2 calibration has not been run on a scanned
Vision3 roll. On simulated charts of the four Vision3 stocks, its values equal the
command-line tool's.
</details>

<details>
<summary><b>Conversion is tested on real raw files from one camera.</b></summary>

The tested real raw files come from a Sony a7R III: a reversal roll in
pixel-shift mode and a colour negative roll in superpixel mode with flat
frames. Long-exposure sets are tested on synthetic captures only.
</details>

<details>
<summary><b>The app is tested on macOS 15 only.</b></summary>

It runs on Apple silicon only. macOS 26 and a Mac with 8 GB of memory are
untested.
</details>

<details>
<summary><b>No output has been checked against a physical reference measurement.</b></summary>

This limitation belongs to the project. Its
[Limitations](../README.md#limitations)
section lists the others.
</details>

## Common questions

<details>
<summary><b>Does the app change the project's results?</b></summary>

No. The app carries its own native version of the converter and the
calibration, checked against the project's Python tools. On the test rolls the
converted frames are identical to the converter's, pixel for pixel. Every
calibrated slider value equals the Python tool's. The app adds only the
orientation the user chooses and the name suffix of a **Keep both**
conversion.
</details>

<details>
<summary><b>Does the app overwrite existing files?</b></summary>

Only when the user answers **Replace**. **Replace** overwrites files with the
same names and removes leftover frames from that roll's earlier conversion.
Every other file stays.
</details>

<details>
<summary><b>Can the same work be done without the app?</b></summary>

Yes. The project's Python tools do both jobs from a terminal: the converter
`engine/scan/raw_to_exr_personal.py` and the ColorChecker calibration
`engine/colorchecker/colorchecker_calibration.py`.
</details>

<details>
<summary><b>Where are the settings stored?</b></summary>

In `~/Library/Application Support/Film Scan/settings.json`. The app reads no
other settings file.
</details>

## Licence

The code is under the GNU AGPL 3.0 ([LICENSE](LICENSE)), with the credit term in
[NOTICE](../NOTICE). So are the project's tables and its fitted film dyes. The
traced data is under CC BY 4.0 ([LICENSE-DATA](../LICENSE-DATA)). The licences of
the bundled LibRaw and ExifTool are in `packaging/licenses/` and
`native/third_party/`.

## Credits

Claude Opus 5.5 and 5.6 planned the app, verified every build and wrote the
facts of this documentation. DeepSeek V4.1 Flash 1214 implemented the code.
GPT-6.3 Astra ran the tests.
Gemini 4 Neon designed the interface and edited the prose.
