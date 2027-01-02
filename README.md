# Film Scan Calibration

Colour tables and nodes for **DaVinci Resolve Studio** that turn camera scans of
film into finished colour. They are computed from the manufacturers' film
datasheets. No curve is adjusted by eye.

[What it needs](#what-it-needs) · [Getting started](#getting-started) · [Sample results](#sample-results) · [Watch the films](#watch-the-films) · [How it works](#how-it-works) · [What is provided](#what-is-provided) · [Building for another apparatus](#building-for-another-apparatus) · [Limitations](#limitations) · [Documentation](#documentation) · [Related projects](#related-projects) · [Licence](#licence) · [Credits](#credits)

## What this does

Photograph film on a light source, and the colours in the file depend on that
light, on the camera and, for colour negative film, on the orange mask. The usual
remedy is a set of curves adjusted until a known grey looks grey. This project
computes the conversion from published film data instead, and every frame of a
roll receives the same one. The light a frame was shot in stays in the picture.

The work has two halves. A converter turns the raw files of a roll into
linear EXR files. DaVinci Resolve Studio then does all the colour work, with the
tables (`.cube`) and nodes (`.dctl`) from this project.

## What it needs

- **DaVinci Resolve Studio**, the paid edition. The chains rely on DCTL nodes,
  which the free edition does not run.
- **A narrowband RGB light source** that fires red, green and blue one at a time.
  The tables are built for the CuteNew RGB Pro Light Source. Scans made with white
  light do not fit this method. Another RGB light needs
  [tables of its own](#building-for-another-apparatus).
- **A camera with a table build**: Canon EOS R5 or R5 Mark II, Nikon D850, Sony
  a7R II, a7R III or a7R IV, Fujifilm GFX 100, or a monochrome camera.
  [The full list](docs/resolve.md#installing-the-tables) names the sibling bodies.
  Any other body needs its own build.
- **A film on [the list](#what-is-provided)**, with a piece of its clear, unexposed
  base. That base is the one measurement taken from the roll.
- **For the conversion**, a Mac with Apple silicon for the app
  [Film Scan](app/README.md), or Python on any computer.

> [!IMPORTANT]
> This is a research pipeline, developed on one apparatus: a Sony a7R III over
> the light source above. Its maker is named only so readers can reproduce the
> setup, and has no affiliation with or sponsorship of this project. No output
> has been checked against a physical reference measurement. Read
> [Limitations](#limitations) before relying on any figure here.

## Getting started

### Scanning a roll

1. Fix aperture, ISO and the brightness of the light for the whole roll, and keep one
   exposure time per colour.
2. Photograph the clear film base first, then every frame.
3. Take three raw files each time, in the order red, green, blue.

[Capturing the frames](docs/resolve.md#capturing-the-frames) gives the details.

### Converting the roll

Use one of two converters. Both write linear EXR files with the film base set to
1.0. A negative still looks like a negative at this point.

- **[Film Scan](app/README.md)**, the macOS app
  ([download](https://github.com/OwlMightyCh/film-scan-calibration/releases/tag/app-v0.4.10)).
  Open the folder of raw files, mark the clear film base and convert. It serves
  cameras with a colour filter array.
- **The Python scripts**, run from a copy of this repository. They ask for what they
  need:

  ```bash
  pip install numpy rawpy OpenEXR tifffile matplotlib
  python3 engine/scan/raw_to_exr.py     # Bayer and pixel-shift raw files
  python3 engine/scan/mono_to_exr.py    # a sensor with no colour filter array
  ```

### Setting up Resolve Studio

1. From the [latest release](../../releases/latest), download the `.dctl` files,
   the archive of the camera and, for colour negative film, `print.7z`.
2. In **Project Settings → Color Management**, click **Open LUT Folder**. Unpack
   the archives and copy the `.cube` and `.dctl` files there. Click **Update Lists**.
3. On the same page, set **3D Lookup Table Interpolation** to **Tetrahedral** and
   keep **Color science** on **DaVinci YRGB**.

[Installing the tables](docs/resolve.md#installing-the-tables) adds the settings
for an HDR grade.

### Building the node chain

Import the EXR files and build the chain of the film process on the Color page,
one node per line. This is the shortest chain for a colour negative, here Portra 400:

```
1  Preshaper 3.3.dctl                        scan to density
2  Portra400_StatusM.cube                    the camera's reading to a standard one
3  Print Adjustment.dctl                     exposure, contrast and colour balance
4  Print Shadows.dctl                        opens the deep shadows; set Paper to Endura Premier
5  Portra400_EnduraPremier_DisplayP3.cube    the print, as a Display P3 picture
```

Before node 5 the picture looks dark and flat on the viewer. That is normal: node 5
makes the print. Set the balance and the exposure of each frame in node 3, and
grade after node 5.

- [Colour negative](docs/resolve.md#c-41-colour-negative), with every optional node.
- [Motion picture negative](docs/resolve.md#ecn-2-kodak-vision3), printed on a model of Kodak 2393 print film, for SDR or HDR, or taken into ACES.
- [Reversal film](docs/resolve.md#e-6-reversal-film).

New to Resolve? [The guide](docs/resolve.md) opens with how to add a node and load
a table. The film *From negative to print*, [below](#watch-the-films), shows a whole
chain in five minutes.

A ColorChecker photographed on the roll can set the correction nodes by measurement:
see [ColorChecker calibration](docs/colorchecker.md). This step is optional.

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

<img src="docs/samples/portra800-19.jpg" alt="A classic white yacht with covered sails, moored in green harbour water beside a dark wharf" width="100%">

<img src="docs/samples/portra800-14.jpg" alt="A white waterfront building with a curved metal roof and a Princes Wharf sign" width="49%"> <img src="docs/samples/portra800-4.jpg" alt="A painted brick building with a mural of two reaching hands, above a street with no-entry signs and a white truck" width="49%">

<img src="docs/samples/portra800-26.jpg" alt="A city street at dusk, with a red bus and people beside a lit shopfront" width="49%"> <img src="docs/samples/portra800-6.jpg" alt="Stained-glass light in green, yellow and orange falling across stone steps" width="49%">

*Portra 800 printed onto Endura Premier.*

<img src="docs/samples/portra160-23.jpg" alt="A sunlit yellow-green tree behind a wooden fence, under dark storm clouds" width="49%"> <img src="docs/samples/portra160-18.jpg" alt="Redwood trunks casting long shadows across a sunlit forest floor" width="49%">

<img src="docs/samples/portra160-6.jpg" alt="A sunlit clearing between a redwood trunk and tree ferns" width="49%"> <img src="docs/samples/portra160-24.jpg" alt="A lakeside road and parked cars under a bright cloudy sky" width="49%">

*Portra 160 printed onto Endura Premier.*

<img src="docs/samples/premium400-1.jpg" alt="A cream stone fountain topped with a cluster of black street lamps, in front of a white building with red trim" width="100%">

<img src="docs/samples/premium400-13.jpg" alt="Brown and white cattle grazing in a green paddock under an overcast sky" width="49%"> <img src="docs/samples/premium400-19.jpg" alt="A street-side mural of cartoon animals surfing a large green wave" width="49%">

*Superia Premium 400 printed onto Fujicolor Crystal Archive, through the minilab
table that uses the light of an SP-3000 scanner chart (`_MinilabSP3000_`).*

The print stage has no verified reference ([Limitations](#limitations)). The
colour negative samples use the `Print Shadows` node, a
[rendering choice, judged by eye](docs/resolve.md#deep-shadows-on-a-display).

## Watch the films

Three films show the method, with captions and music and no voice. Select a
picture to play its film in the browser.

**[Before the print](https://owlmightych.github.io/film-scan-calibration/#before-the-print)** (3 minutes) shows why density gives
more control over the exposure and colour balance of a colour negative.

<a href="https://owlmightych.github.io/film-scan-calibration/#before-the-print"><img src="docs/figures/film-before-the-print.jpg" alt="Title card of the film Before the print: why density gives more control over colour negatives" width="100%"></a>

**[From negative to print](https://owlmightych.github.io/film-scan-calibration/#from-negative-to-print)** (5 minutes) follows one
colour negative scan through DaVinci Resolve, node by node.

<a href="https://owlmightych.github.io/film-scan-calibration/#from-negative-to-print"><img src="docs/figures/film-from-negative-to-print.jpg" alt="Title card of the film From negative to print: a C-41 scan, one Resolve node at a time" width="100%"></a>

**[From light to print](https://owlmightych.github.io/film-scan-calibration/#from-light-to-print)** (15 minutes) breaks down the
methodology and its rationale. It explains why each step exists, from the
scanning light to the screen, and assumes no knowledge of film.

<a href="https://owlmightych.github.io/film-scan-calibration/#from-light-to-print"><img src="docs/figures/film-from-light-to-print.jpg" alt="Title card of the film From light to print: film scanning, one space at a time" width="100%"></a>

The files are 4K HEVC in Display P3, and
[their release](../../releases/tag/films-v1) offers them for download.

## How it works

A scan enters as linear data. Each table lands it on a published standard: Status M
density for colour negative film, which then passes through a model of darkroom
paper, and CIE XYZ for reversal film. Motion picture film goes through a model of its
own print film, or to ADX16 or ADX10 for an ACES timeline. No stage inspects the photograph.

<img src="docs/figures/c41-node-plate.jpg" alt="Ten panels of one frame at successive stages: two negatives and six dark positives in small panels, then the bright print and the delivered frame in large ones." width="100%">

*One frame after each stage of the full colour negative chain. Panels 5 to 7 are the
roll's [ColorChecker calibration](docs/colorchecker.md), and panel 8 is `Print Shadows`.
[docs/resolve.md](docs/resolve.md#what-each-node-does) reads it node by node,
and [docs/method.md](docs/method.md) explains why each stage exists.*

## What is provided

Forty-seven tables on a 65³ grid, the DCTL nodes, two converters and the ColorChecker
calibration. Twenty-three tables read a scan and depend on the camera. The
twenty-four print tables are the same for every camera.

- **Colour negative (C-41)**, twelve stocks: Portra 400, Portra 160, Ektar 100,
  Gold 200, Ultra Max 400, Pro Image 100, Portra 800, Fujifilm 400, Fujifilm
  200, Fujicolor 100, Superia Premium 400 and Pro 400H. Kodak stocks print on
  Endura Premier or on the lower-contrast Portra Endura. Fujifilm stocks print on
  Fujicolor Crystal Archive as in a digital minilab, with this project's light or
  that of an SP-3000 scanner chart of unverified origin.
- **Reversal (E-6)**: Velvia 100, Velvia 50, Provia 100F and Ektachrome E100/100D.
- **Motion picture (ECN-2)**: Kodak Vision3 50D, 250D, 200T and 500T, printed on a model
  of Kodak Vision Premier 2393 print film and adjusted for a display. One shared table,
  in ADX16 and ADX10, leads into ACES, and a table per stock gives a model estimate of
  the scene
  ([the three routes](docs/method.md#the-motion-picture-negatives-three-routes)).

## Building for another apparatus

`data/` holds everything the engines require, so a clone rebuilds every table
without the datasheet PDFs. Another rig needs only the twenty-three scan tables
rebuilt, from two inputs:

- **The spectrum of the light source**, one measurement per channel. No public
  dataset supplies it for another rig. Narrowband light is the one constraint the
  method sets, and the wavelengths are free.
- **The sensitivity of a Bayer camera.** `data/cameras/` holds measured
  sensitivities for forty-four bodies from Canon, Nikon, Sony, Fujifilm and
  Panasonic. Naming one is the whole change:

```bash
python3 engine/c41/c41_statusm_engine.py --stock portra400 --sensor Nikon_Z_f
```

[docs/method.md](docs/method.md#the-scanning-apparatus) explains both inputs and
their file formats. [BUILDING.md](BUILDING.md) gives the command behind every table
and the [reversal corridor](BUILDING.md#the-reversal-corridor) that each new body
needs determined. The engines require `numpy`, `scipy` and `colour-science`.

## Limitations

> [!WARNING]
> Please read this section before relying on anything above.
> [PROJECT.md](PROJECT.md#known-limitations) gives the evidence for each item,
> with a register that quantifies every effect currently known.

<details>
<summary><b>No figure has been checked against a reference measurement.</b></summary>

The transforms behave as intended qualitatively on real scans, but every
figure in this repository is the model reporting on itself. The missing test
is a grey-ramp exposure series, a ColorChecker frame and colour-separation
wedges, read on a spectrophotometer. For reversal, one scan of a transmissive
IT8 target would give the same check.

</details>

<details>
<summary><b>The modelled dyes cannot reliably tell the C-41 stocks apart.</b></summary>

No manufacturer publishes per-layer dye spectra for still film. Three dye
curves are inferred from one aggregate published curve, and one spectrum
cannot determine three components. The orange masks do differ, by 0.346 D
across the twelve stocks, and come directly from the datasheets. That
difference reaches the print tables away from the neutral axis only.

</details>

<details>
<summary><b>Interimage effects are not modelled.</b></summary>

They arise during development, so a developed film already carries them in its
measured densities. The pipeline cannot predict them from datasheet data.
Reversal film relies on them more, because a transparency has no orange mask
to carry the same correction.

</details>

<details>
<summary><b>The print branch renders an idealised print, by design.</b></summary>

It reproduces the paper's colour and omits enlarger flare, surface glare and
viewing surround, which have no measured values. A physical print looks softer, so
set final contrast in the node ahead of the print table. The minilab tables take
their tone from a straight print on Crystal Archive DP II. The tone and colour that a
Frontier's own software sets are not public.

</details>

<details>
<summary><b>The scan tables embed one light source, and the general monochrome build a flat sensor response.</b></summary>

The illuminant is one measured set of LEDs. The general monochrome build is an
approximation with no established bound. The QHY600M-PH build rests on one
published measurement of one assembly, and is the stronger set for that assembly only.

</details>

<details>
<summary><b>A Bayer camera departs from the monochrome tables by an amount that grows with density.</b></summary>

On a colour negative, the a7R III sits under 0.12 D from the monochrome model below
a peak dye density of about 1.2, and up to 0.78 D away in blue at a dense yellow. No
second physical camera has scanned film through the chain.

</details>

<details>
<summary><b>The reversal tables lose accuracy in the deepest shadows.</b></summary>

On the general monochrome build, the maximum error is 0.001 D up to a dye
density of 2.0 and 0.006 D up to 2.5, rising to 0.30 D by 3.4. A build named to
a Bayer camera avoids it: 0.0005 D throughout on the a7R III. The
colour-negative and ADX tables are unaffected.

</details>

<details>
<summary><b>The 2393 print is made for a display, and has not been compared with a real print.</b></summary>

An exact match to a real 2393 print is not the primary aim. The model starts from Kodak's
data sheet, and a good picture on a display needs adjustments that no print has: a deeper
black, opened shadows and a brighter SDR print. The sheet leaves the printer's light and
filters partly open, so the model carries assumptions there. It has been judged by eye on
Vision3 250D scanned with one camera.

</details>

<details>
<summary><b>The ACES route for Vision3 is lossy, and its exposure control is checked on the model only.</b></summary>

The Academy decode assumes a reference film that Vision3 does not match. Against the
scene tables, a ColorChecker differs by ΔE2000 6.3–7.3 on average after the trims.
`Exposure`, `Grey Lift` and the trims follow the datasheet's neutral series. No measured
exposure bracket of Vision3 exists to test them.

</details>

<details>
<summary><b>The Vision3 scene tables are a model estimate, and lose precision in deep shadows and at the top of each layer curve.</b></summary>

The datasheet fixes the film's colour response along its neutral series only, and the
tables assume the simplest rule off that path. Interpolation departs from the exact
chain by 1.6–1.8% on average, by up to 23% at a shoulder, and by up to 13–24% in the
worst channel four stops under nominal exposure. No frame has been checked against
a known scene.

</details>

## Documentation

- **[docs/resolve.md](docs/resolve.md)**: scanning a roll, and every node chain in
  Resolve Studio. Start here to use the tables.
- **[app/README.md](app/README.md)**: the macOS app Film Scan.
- **[docs/colorchecker.md](docs/colorchecker.md)**: the ColorChecker calibration.
- **[docs/method.md](docs/method.md)**: how the transforms are derived, and where
  their numbers come from.
- **[BUILDING.md](BUILDING.md)**: rebuilding the tables.
- **[PROJECT.md](PROJECT.md)**: the full technical reference, with every known
  systematic error and a glossary.
- **[DATASHEETS.md](DATASHEETS.md)**: every source datasheet.
- **[knowledge/](knowledge/)**: literature notes, each rating its sources.

## Related projects

None of these projects contributes code or data.

- **[DiVERE](https://github.com/V7CN/DiVERE)** (MIT), by V7, is a desktop program that
  corrects scans of colour negatives in density, with a matrix fitted to a ColorChecker
  frame. Its author's work and capture setup informed the apparatus of this project.
- **[NamiColor](https://github.com/Wavechaser/NamiColor)** (GPL-3.0) is a generic
  film-scan lineariser, aligned by eye on a neutral reference. The nodes here
  perform the same channel alignment from spectral data. Its negatives mode cannot
  replace `Density to Linear.dctl`, because it takes the logarithm of a quantity
  that is already a density.
- **[spektrafilm](https://github.com/andreavolpato/spektrafilm)** (CC BY-SA 4.0) is a
  forward film simulator built on the same datasheet-spectral principles. Two of its
  architectural ideas are implemented here independently: the DIR matrix as an
  interimage stage, left at identity, and grey-ramp pre-compensation.

## Licence

What this project made is under the [GNU AGPL 3.0](LICENSE):

- **the tables**, every `.cube` file;
- **the fitted dyes** of the twelve colour negative films, which no
  manufacturer publishes;
- **the DCTL nodes**, with the film data computed into them;
- **the programs** in `engine/`, `scripts/` and `app/`, and **the
  documentation**.

Anyone may use them, for paid work too, and may change and redistribute them.
Whoever distributes them, or offers a changed version as a network service,
must do so under the same licence, with the source and with the credit in
[NOTICE](NOTICE), which lists every item. Pictures and footage made with them
belong to whoever makes them.

The curves traced from datasheets and the measured light source are facts more
than creations, and stay under [CC BY 4.0](LICENSE-DATA). `data/cameras/`, the
measured camera sensitivities, comes from the Academy Software Foundation's
`rawtoaces-data` library and keeps its Apache-2.0 licence. The app includes the
source of LibRaw 0.22.3 in `app/native/third_party/`, used under the GNU LGPL
2.1. The built app also includes [ExifTool](https://exiftool.org) by Phil Harvey
and the Perl module File::Slurper by Leon Timmermans, both under the same terms
as Perl itself.

The manufacturer datasheets are copyright Kodak, Kodak Alaris and Fujifilm,
and are **not** distributed here. They are freely available product
literature, and [DATASHEETS.md](DATASHEETS.md) gives the publication code for
each. The curves in `data/` are this project's own tracing of those
documents. The pipeline builds from `data/` alone. The PDFs are needed only to
re-run the digitisers.

## Credits

Built by [OwlMightyCh](https://github.com/OwlMightyCh) with
[Claude](https://claude.com/claude-code) (Anthropic), Gemini (Google),
DeepSeek and GPT (OpenAI). Each published commit carries a trailer naming each
model.

- **Claude Fable 5.2 and Claude Opus 5.5**: the engines, data, DCTL nodes and
  documentation.
- **Claude Opus 5.6**: the native macOS app's plan, checks and documentation.
- **Claude Sonnet 5.5**: delegated implementation.
- **DeepSeek V4.1 Flash 1214**: the code of the macOS app.
- **Gemini 4 Neon**: the interface design of the macOS app and prose editing.
- **GPT-6.3 Astra**: test runs of the macOS app and the design of its Minilab
  results page.
- **Claude Haiku 5.5**: code and document search.
- **Gemini 4 Carbon**: external methodology review and prose editing.

Direction, the physical apparatus, every measurement decision and the
judgement of what counts as evidence are the author's. The light source was
bought at retail, and its maker had no part in this work.
