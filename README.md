# Film Scan Calibration

Colour transforms for camera-scanned film, derived from manufacturer
datasheets. No curve is adjusted by eye.

[Sample results](#sample-results) · [What this does](#what-this-does) · [Watch the films](#watch-the-films) · [How it works](#how-it-works) · [What is provided](#what-is-provided) · [Using the tables](#using-the-tables) · [Scanning a roll](#scanning-a-roll) · [Regenerating the tables](#regenerating-the-tables) · [Building for another apparatus](#building-for-another-apparatus) · [Limitations](#limitations) · [Documentation](#documentation) · [Related projects](#related-projects) · [Licence](#licence) · [Credits](#credits)

## What this does

The colour of a camera scan depends on the light source, the sensor and, on
colour negative film, the orange mask. The usual remedy is a set of
per-channel curves, adjusted until a known grey renders grey. This project
models the optical behaviour of the film from published spectral data and
lands the result on a defined colorimetric standard. A script generates every
transform from datasheet measurements, and no stage inspects the photograph.

What is published is a method, with one rig worked through as the example. With
the measurements of another rig, the same engines build the equivalent tables.

> [!IMPORTANT]
> **The tables that read a scan are built for one light source and for named
> cameras**: a monochrome camera, or one of seven Bayer bodies
> ([Which build to download](#which-build-to-download)). On any other Bayer
> camera, the general monochrome build is an approximation that degrades in
> dense tones. The print tables take Status M density as input and suit any
> camera.
>
> This is a research pipeline, developed on one apparatus: a Sony a7R III
> over a CuteNew RGB Pro Light Source, a narrowband RGB LED panel. The maker
> is named only so readers can reproduce the setup. It has no affiliation
> with or sponsorship of this project. No output has been checked against a
> physical reference measurement. Read [Limitations](#limitations) before
> relying on any figure here.

### Common questions

<details>
<summary><b>How does this differ from adjusting curves until a grey renders grey?</b></summary>

Many transforms neutralise the same grey patch while disagreeing everywhere
else. Here, published spectral data fixes the transform before any frame is
examined, and every frame on a roll receives the same one. The light a frame
was shot in survives into the output. The film
[From light to print](https://owlmightych.github.io/film-scan-calibration/#from-light-to-print)
shows the reasoning, and [docs/method.md](docs/method.md) gives it in full.

</details>

<details>
<summary><b>Is narrowband illumination a requirement?</b></summary>

Yes. It is the only constraint the method places on an apparatus. The
wavelengths themselves are not prescribed
([docs/method.md](docs/method.md#narrowband-illumination)).

</details>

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

## How it works

A scan enters as linear data. It leaves on a defined density standard or, for
Vision3, decoded to the scene through the stock's own characteristic curves.
The only measurement taken from the roll is the density of its clear film
base.

<img src="docs/figures/c41-node-plate.jpg" alt="Ten panels of one frame at successive stages: two negatives and six dark positives in small panels, then the bright print and the delivered frame in large ones." width="100%">

*One frame after each stage of the colour negative chain. Panels 5 to 7 are the
roll's [ColorChecker calibration](docs/colorchecker.md), and panel 8 is `Print Shadows`.
[docs/resolve.md](docs/resolve.md#what-each-node-does) reads it node by node,
and [docs/method.md](docs/method.md) explains why each stage exists.*

## What is provided

Forty-five DaVinci Resolve `.cube` tables on a 65³ grid, covering three
processes. A script in `engine/` regenerates each one from the data in `data/`,
and none has been adjusted by hand.

- **Colour negative (C-41)**, twelve stocks: Portra 400, Portra 160, Ektar 100,
  Gold 200, Ultra Max 400, Pro Image 100, Portra 800, Fujifilm 400, Fujifilm
  200, Fujicolor 100, Superia Premium 400 and Pro 400H. Each lands on Status M
  density and on an RA-4 print emulation in standard dynamic range. Kodak
  stocks print on Endura Premier or on the lower-contrast Portra Endura.
  Fujifilm stocks print on Fujicolor Crystal Archive as in a digital minilab,
  with this project's light or that of an SP-3000 scanner chart of unverified
  origin.
- **Reversal (E-6)**: Velvia 100, Velvia 50, Provia 100F and Ektachrome
  E100/100D, landing on colorimetric D50 XYZ.
- **Motion picture (ECN-2)**: Kodak Vision3 50D, 250D, 200T and 500T. One
  shared table lands the family on ADX16 code values (SMPTE ST 2065-3), as the
  entry to an ACES timeline. A secondary table per stock gives a model estimate
  of the scene in linear DaVinci Wide Gamut
  ([the two routes](docs/method.md#the-motion-picture-negatives-two-routes)).

The DCTL nodes of the Resolve chain accompany the tables, along with two
raw-to-EXR converters and an optional
[ColorChecker calibration](docs/colorchecker.md) for the C-41 print and ECN-2
ADX16 chains.

### Which build to download

Twenty-one of the tables read a scan, so they depend on the camera. The release
carries them in nine builds, one archive each:

- **A monochrome camera**: `monochrome.7z`, the general build, which assumes a
  flat spectral response. The QHYCCD QHY600M-PH has its own archive, built from
  a published measurement, and takes that one.
- **A Bayer camera**: one archive each for the Canon EOS R5 and R5 Mark II, the
  Nikon D850, the Sony a7R II, a7R III and a7R IV, and the Fujifilm GFX 100.
  [docs/resolve.md](docs/resolve.md#installing-the-tables) lists the file names
  and the sibling bodies each one serves.

The twenty-four print tables and the DCTLs are the same for every camera.

## Using the tables

Grading material that is already converted and anchored needs only DaVinci
Resolve.

1. From the [latest release](../../releases/latest), download the `.dctl`
   files, the archive for the camera, and the print tables.
2. Copy the `.cube` and `.dctl` files into Resolve's LUT folder, and set the
   project's 3D lookup table interpolation to **Tetrahedral**.
   [Installing the tables](docs/resolve.md#installing-the-tables) gives every
   setting, including those an HDR grade depends on.
3. Build the node chain for the film process, following
   [docs/resolve.md](docs/resolve.md#resolve-node-chains).

## Scanning a roll

Each frame is three exposures: the light source fires its red, green and blue
channels one at a time, giving three raw files per frame in that order. Fix
aperture, ISO and LED drive level for the roll, and capture its clear film base
first. One program then converts the roll and anchors it to that base:

```bash
python3 engine/scan/raw_to_exr.py          # Bayer and pixel-shift raw files
python3 engine/scan/mono_to_exr.py         # a sensor with no colour filter array
```

Each asks for what it needs and writes linear EXR files that Resolve imports
unmodified. [docs/resolve.md](docs/resolve.md#scanning-a-roll) gives the full
procedure.

**[Film Scan](app/README.md)**, the project's macOS app, does the work of the
Bayer converter and of the ColorChecker calibration in one window, with no
Python. It needs a Mac with Apple silicon on macOS 15 or later. Its download is
on [its own release](https://github.com/OwlMightyCh/film-scan-calibration/releases/tag/app-v0.4.9).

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

An apparatus consists of a light source whose narrowband red, green and blue
channels fire one at a time, a camera focused on the film, and a holder that
keeps the film flat. Only the twenty-one tables that read a scan need
rebuilding, from two inputs:

- **The spectrum of the light source**, one measurement per channel. No public
  dataset supplies it for another rig.
- **The sensitivity of a Bayer camera.** `data/cameras/` holds measured
  sensitivities for forty-four bodies from Canon, Nikon, Sony, Fujifilm and
  Panasonic, and naming one is the whole change:

```bash
python3 engine/c41/c41_statusm_engine.py --stock portra400 --sensor Nikon_Z_f
```

[docs/method.md](docs/method.md#the-scanning-apparatus) explains how each input
enters the tables and gives the file formats.
[BUILDING.md](BUILDING.md#per-camera-builds) lists every body and the commands
for a full camera build, including the
[reversal corridor](BUILDING.md#the-reversal-corridor), which each new body
needs determined.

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

It reproduces the paper's colour treatment and omits enlarger flare, surface
glare and viewing surround, which have no measured values. A physical print
looks softer than the render, so set final contrast in the adjustment node
ahead of the print cube. The minilab tables take their tone from a straight
print on Crystal Archive DP II. A Frontier exposes paper from processed scan
data, and the tone and colour its software sets are not public.

</details>

<details>
<summary><b>The scan tables embed one light source, and the general monochrome build a flat sensor response.</b></summary>

The illuminant is one measured set of LEDs. The project has measured no
monochrome sensor, so the general build is an approximation with no
established bound. The sensor-specific build rests on one published
measurement of one assembly, and is the stronger set for that assembly only.

</details>

<details>
<summary><b>A Bayer camera departs from the monochrome tables by an amount that grows with density.</b></summary>

On a colour negative, the a7R III sits under 0.12 D from the monochrome model
below a peak dye density of about 1.2, and up to 0.78 D away in blue at a dense
yellow. The forty-four measured sensitivities also differ among themselves, by
about 0.007 D in a light tone and up to 0.17 D at a dense magenta. No second
physical camera has scanned film through the chain.

</details>

<details>
<summary><b>The reversal tables lose accuracy in the deepest shadows.</b></summary>

On the general monochrome build, the maximum error is 0.001 D up to a dye
density of 2.0 and 0.006 D up to 2.5, rising to 0.30 D by 3.4. A build named to
a Bayer camera avoids it: 0.0005 D throughout on the a7R III. The
colour-negative and ADX16 tables are unaffected.

</details>

<details>
<summary><b>The Vision3 scene tables are a model estimate, unvalidated off the neutral series, and lose precision in deep shadows and at the top of each layer curve.</b></summary>

The datasheet's neutral series fixes one path through the film's colour
response, and the tables assume the simplest rule off that path. Only
separation exposures on a measured roll can test it. Interpolation departs from
the exact chain by 1.6–1.8% on average within the published curves, by up to
23% at a shoulder, and by up to 13–24% in the worst channel four stops under
nominal exposure. No frame has been checked against a known scene.

</details>

## Documentation

- **[docs/resolve.md](docs/resolve.md)**: using the tables, capturing and
  measuring a roll, and the node chain for each process.
- **[docs/method.md](docs/method.md)**: how the transforms are derived, how the
  light source and camera enter them, and where their numbers come from.
- **[docs/colorchecker.md](docs/colorchecker.md)**: the ColorChecker
  calibration of the C-41 and ECN-2 chains.
- **[app/README.md](app/README.md)**: the macOS app Film Scan.
- **[BUILDING.md](BUILDING.md)**: the command behind every table, per-camera
  builds, and the reversal corridor for a new body.
- **[PROJECT.md](PROJECT.md)**: the full technical reference, with every known
  systematic error and a glossary.
- **[DATASHEETS.md](DATASHEETS.md)**: every source datasheet, with its
  publication code.
- **[knowledge/](knowledge/)**: literature notes behind the modelling
  decisions, each rating its sources for reliability.

## Related projects

Neither project contributes code or data.

**[NamiColor](https://github.com/Wavechaser/NamiColor)** (GPL-3.0) is a
generic film-scan lineariser: a logarithm, then a per-channel gain and offset
aligned by eye on a neutral reference. The nodes here perform the same
channel alignment, spectrally derived and metrically anchored. Its negatives
mode cannot replace `Density to Linear.dctl`, because it takes the logarithm of
a quantity that is already a density.

**[spektrafilm](https://github.com/andreavolpato/spektrafilm)** (CC BY-SA 4.0)
is a forward film simulator that reaches the same datasheet-spectral
principles independently. This project implements two of its architectural
ideas independently: the DIR matrix as an interimage stage, left at identity,
and grey-ramp pre-compensation. Its measured quantities are deliberately left
out. Its per-stock dye densities come from an unpublished refinement of a
generic seed, and its terms would place a `.cube` derived from that data under
share-alike.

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
