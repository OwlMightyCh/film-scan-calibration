# Method: how the transforms are derived

This document sets out what the pipeline does to a scan and why, and states
where its numbers come from. It is the argument for trusting the tables.
[resolve.md](resolve.md) is the operational counterpart covering the node
chains in DaVinci Resolve, and [PROJECT.md](../PROJECT.md) is the exhaustive
technical reference.

[The pipeline, and what distinguishes it](#the-pipeline-and-what-distinguishes-it) · [The scanning apparatus](#the-scanning-apparatus) · [Why a negative is printed onto paper](#why-a-negative-is-printed-onto-paper) · [The motion picture negative's three routes](#the-motion-picture-negatives-three-routes) · [Provenance of the numbers](#provenance-of-the-numbers)

---

## Background: how a colour negative forms an image

Six ideas are assumed below. Readers who work with film densitometry may
proceed to [the pipeline itself](#the-pipeline-and-what-distinguishes-it).

<details>
<summary><b>Three layers, three dyes · Density · The characteristic curve · Spectral dye density · The orange colouration · Densitometric standards</b></summary>

**Three layers, three dyes.** Colour film carries three light-sensitive
emulsion layers, sensitised to blue, green and red light. Development converts
the latent image in each layer into a dye: yellow in the blue-sensitive layer,
magenta in the green-sensitive, cyan in the red-sensitive. Each dye absorbs the
colour of light its layer recorded, making the record a negative.

**Density.** Optical density is the base-ten logarithm of the reciprocal of
transmittance: a density of 1.0 passes one tenth of the incident light, and 2.0
passes one hundredth. Density serves as the working unit throughout because dye
absorptions add in density and manufacturers publish their measurements in it.

**The characteristic curve.** Density plotted against log exposure, the H&D
curve after Hurter and Driffield, describes how a stock converts light into
dye. Each of the three layers has its own curve. The curves published in
datasheets are the primary input to this project.

**Spectral dye density.** No dye absorbs only its intended colour. A
datasheet's spectral dye density chart records how strongly the dyes absorb at
every visible wavelength. Reversal and motion-picture sheets give one curve per
dye. Still-film colour negative sheets give only the combined density of a
mid-grey and of the unexposed base, from which this project infers the three
dye curves. Overlap between the dye curves is central to what follows.

**The orange colouration.** A processed colour negative looks orange even where
it received no exposure. That tint is a deliberate design feature, explained
under [Why a negative is printed onto paper](#why-a-negative-is-printed-onto-paper),
and understanding it is the single most consequential piece of background for
this pipeline.

**Densitometric standards.** Because a density reading depends on the spectral
sensitivity of the measuring instrument, densities are quoted against named
standards. **Status M** is the standard for colour negative material and
appears on C-41 datasheets. **Academy Printing Density** (SMPTE ST 2065-2)
describes what a motion picture printer sees through the negative. **CIE XYZ**
describes colour as a human observer measures it, fitting reversal film, which
is viewed directly.

</details>

---

## The pipeline, and what distinguishes it

```mermaid
flowchart TD
    A["<b>Camera scan</b><br/>3 exposures under narrowband<br/>R / G / B LEDs, 640 / 544 / 450 nm"] --> B
    B["<b>Roll anchor</b><br/>measure this roll's clear base,<br/>divide it out"] --> C
    C["<b>Shaper</b><br/>linear to density, into a<br/>fixed 0–1 corridor"] --> E{film type}
    E -->|colour negative| D1["<b>Density cube</b><br/>scanner density to<br/>Status M density"]
    E -->|motion picture negative| D2["<b>Printer lights</b><br/>exposure and balance along<br/>the stock's neutral series"]
    E -->|slide film| D3["<b>Density cube</b><br/>scanner density to<br/>CIE XYZ under D50"]
    D1 --> F["<b>Print emulation</b><br/>expose the negative onto RA-4 paper,<br/>view the print under D50"]
    D2 --> S["<b>Print emulation</b><br/>expose the negative onto 2393<br/>print film, project the print"]
    S --> H
    D3 --> G["<b>Colorimetric</b><br/>the transparency as seen<br/>on a D50 light table"]
    F --> H["Display P3 / P3-PQ"]
    G --> H
```

Two further routes for motion picture negative are omitted from the figure. One
maps the scan to ADX16 or ADX10 for an ACES timeline. The other decodes it through the
stock's dyes and characteristic curves to the scene, delivering scene-linear
DaVinci Wide Gamut for graded work. The three Vision3 routes
are set out under
[The motion picture negative's three routes](#the-motion-picture-negatives-three-routes).
Three properties distinguish this method from a curve-based workflow.

### Narrowband illumination

Three sequential exposures illuminate the film under red, green and blue
light-emitting diodes at 640, 544 and 450 nm, with spectral widths of 15, 32
and 15 nm at half maximum. Conventional scanners illuminate the frame with
white light and separate channels at the sensor: each sensor channel integrates
light through all three dye layers, and later processing must undo the
resulting crosstalk. Under narrowband illumination, each exposure interrogates
the film near a single wavelength where one dye dominates, keeping crosstalk
small at measurement. Because each exposure samples a narrow band, the sensor's
spectral sensitivity enters nearly as a per-channel constant and largely
cancels. [The scanning apparatus](#the-scanning-apparatus) sets out what
remains.

Narrowband illumination is the only constraint the method places on an
apparatus. The engines integrate whatever spectrum is supplied, so the
wavelengths themselves are not prescribed. A broadband source lies outside the
design, and no part of this pipeline models one.

The three LEDs fire one at a time, and each exposure contributes only its
matching sensor channel. Lighting all three at once would mix their light again
at the sensor because camera colour filters overlap in passband. On a Sony
ILCE-7RM3A with an empty gate, the blue LED alone gives the green channel 0.30
of the blue channel's signal, and the red LED gives it 0.16. One exposure under
all three LEDs would therefore require a per-camera, per-illuminant unmixing
matrix that amplifies noise. Sequential capture leaves that unwanted signal in
the two discarded channels, removing any unmixing step.

### A defined destination

Each transform ends at an externally defined destination matched to the
process: Status M density for colour negatives, CIE XYZ for reversal film, and
ADX16 over Academy Printing Density for motion picture negatives. Motion
picture negatives also carry a second, scene-referred destination: the scene
exposure recorded by their characteristic curves, delivered as scene-linear
DaVinci Wide Gamut. Every grade therefore begins from a defined quantity, and
any intermediate value compares directly against the manufacturer's published
curves.

### No stage inspects the image

Every operation applies either a fixed physical constant or a measurement taken
from the roll itself, where the per-roll anchor reads unexposed film base.
Nothing performs automatic neutralisation, automatic exposure, or any estimate
drawn from picture content. A reference target photographed on the roll under a
declared illuminant counts as a measurement and may set a per-roll parameter,
which is then recorded and held fixed across the frames it governs. The
optional ColorChecker calibration ([colorchecker.md](colorchecker.md)) reads
such a target and returns a candidate correction, scored against the engine's
own model of the chart. **No stage
neutralises the illumination under which the photograph was made.** Tungsten
light stays warm, and changing light across a roll survives intact. A colour
cast can be removed in the grade, whereas a cast stripped by an automatic
estimator cannot be restored. What survives is the illumination as rendered by
this film and paper, a photographic record of the light source. Whether that
rendering matches the physical illuminant is a separate claim, unverified on
film (PROJECT.md, Known limitations).

---

## The scanning apparatus

Each engine that reads a scan integrates the product of the illuminant spectrum
and the sensor's spectral response. Its other inputs belong to the film and to
published standards, so a different apparatus changes these two terms alone.

### A monochrome camera

A monochrome sensor has no colour filter, so one response curve serves all
three exposures. Its overall level cancels, because density is a ratio of two
integrals: a constant response moves no modelled density by more than
2 × 10⁻¹⁶ D. Its spectral shape does not cancel. The curve stays inside both
integrals, weighted by the emission of each LED, so its variation across each
LED band, tails included, reaches the density.

The **general monochrome build** assumes a flat response (`--sensor none`, the
default), and no measurement bounds that assumption for any camera. A response
tilting by 1% per 10 nm, a scenario measured on no sensor, costs under 0.008 D
up to a dye density of 1.8.

A **sensor-specific monochrome build** replaces the assumption with a measured
response of the camera assembly. The release carries one, for the QHYCCD
QHY600M-PH (IMX455 detector and camera window), from Ofek et al. 2023, PASP
135, 065001, Table 3. `data/sensors/` holds the reduced curve and its
provenance. On the Portra 400 dye set, its modelled scan density differs from
the general build by at most 0.017 D at equal dye amounts of 0.3, 1.2 and 2.5,
and by 0.034 D at magenta 2.5. Three limits apply:

- The measurement describes one unit, with no lens.
- Another camera with the same sensor designation, a converted colour body
  included, has its own window and filter stack. It needs its own measured
  response.
- The curve is a quantum efficiency converted to a response per unit radiant
  power. The conversion assumes that the LED file records radiant power, and
  the export unit of that file is unconfirmed (PROJECT.md register #9).

### A Bayer camera

A colour filter breaks the cancellation, because the three channels do not
share one curve. The departure from the monochrome tables grows with density
([Limitations](../README.md#limitations)), and naming the camera at build time
removes it. `data/cameras/` holds measured sensitivities for forty-four
interchangeable-lens bodies, imported from the Academy Software Foundation's
`rawtoaces-data` library. [BUILDING.md](../BUILDING.md#per-camera-builds) lists
each one as `--sensor` expects it.

`--sensor` also accepts a JSON path with four equal-length arrays: `ssf_bands`
(wavelengths in nanometres) and `red_ssf`, `green_ssf` and `blue_ssf` (the
three responses). Any spacing and range serves: each channel is resampled onto
the integration grid and normalised to unit sum, so units do not matter and
the three channels need not share a scale. Curve shapes and the shared
wavelength axis must be right. For a monochrome sensor with a measured
response, repeat that one curve in all three keys. Quantum efficiency is a
response per photon. Multiply it by wavelength first, because the engines
weight the LED spectrum as radiant power.

A colour filter also changes the scanner density of a dense transparency, so
the reversal corridor follows the camera
([BUILDING.md](../BUILDING.md#the-reversal-corridor)). The colour-negative and
motion-picture paths keep their 3.30 corridor with any sensor.

### The light source

The engines read the measured spectrum of one unit of the CuteNew RGB Pro Light
Source ([cutenewdesign.com](https://cutenewdesign.com)). Other LEDs need their
own spectrum in the format of `data/equipment/film_scanner_SPD_combined.csv`: a
`wavelength_nm` column from 380 to 780 nm at 1 nm, and one column per measured
channel. The engines read `R100_G0_B0`, `R0_G100_B0` and `R0_G0_B100`, the red,
green and blue channels at full drive. Each channel is normalised to unit sum,
so absolute calibration is unnecessary. Any spectrometer covering that range at
nanometre-scale resolution serves. Measure each channel alone at full drive and
interpolate onto the 1 nm grid.

Each channel's centre wavelength should fall near the absorption peak of one
dye. Matching 640, 544 and 450 nm is unnecessary. `portra_decompose.py`
reports the condition number of the crosstalk matrix, which runs 1.40 to 1.67
across the twelve C-41 stocks on this light source. A value near 1.0 means the
channels separate the dyes cleanly. A markedly larger value means they do not
resolve the dyes, and no later stage recovers that.

After a rebuild, compare the metrics each engine prints with **Current state by
stock** in [PROJECT.md](../PROJECT.md): a materially worse residual points at
the new inputs. The per-roll anchor stays the same and remains required.

---

## Why a negative is printed onto paper

A still colour negative is an intermediate product engineered to print onto a
specific photographic paper. Treating it as an inverted positive discards that
design. Motion picture negative is the opposite case, treated in the next
section.

### The orange colouration arises from the couplers

During development, a coupler in each layer reacts with oxidised developer at
the latent image to form dye. Real dyes carry unwanted absorptions: cyan dye
absorbs some green and blue light, and magenta dye absorbs some blue. Left
uncorrected, those absorptions distort printed colours and vary with image
content, so no fixed printing filter can remove them. Colour negative film
corrects this with **coloured couplers**: before reacting, the magenta-forming
and cyan-forming couplers are coloured yellow and pink. Where image dye forms,
development consumes the coupler and removes its tint. The orange cast on a
processed frame is the coupler that never reacted.

This mechanism is self-adjusting. Wherever image dye and its unwanted
absorption are absent, surviving coupler supplies the missing absorption, so
image dye plus surviving coupler sum to a nearly constant unwanted absorption
across exposures. The printing stage then removes a constant through print
filtration or per-channel D-min subtraction. The orange cast is therefore a
**positive** image, densest where the least image dye formed and thinning as
exposure rises. Cancellation is close for magenta in blue on Vision3, while
cyan leaves a measured remainder. `knowledge/orange-mask-and-the-scanning-workflow.md`
documents the mechanism, following Hanson's 1950 paper on colour correction
with coloured couplers.

### Simulating the darkroom

This project completes the correction as a laboratory would: it reconstructs
the negative's dye amounts, passes the paper's exposing light through them,
exposes and develops a model of RA-4 photographic paper, and views the print
under D50 (the about-5000 K evaluation light named in each paper datasheet),
with the eye adapted to display white.

Two details follow from the physics. Because the per-roll anchor divides the
unexposed base out of the frame, the scanner reads the negative's dyes through
its orange colouration, so the modelled scanner sees the LEDs filtered by the
film's base spectrum. Likewise, the paper's three published characteristic
curves are integral densities of one neutral exposure series. The engine
converts them on that series into per-layer dye amounts as a function of
exposure, then renders each colour by looking up every layer at its own
exposure. Reading one channel's curve as if it measured one layer would
misattribute unwanted absorptions from the other layers on every saturated
colour while still matching neutrals.

```mermaid
flowchart LR
    N["negative<br/>image dye + unreacted<br/>coloured coupler"] --> L["exposing light<br/>Kodak papers: 3200 K lamp through<br/>red, green, blue filters"]
    L --> P["RA-4 paper<br/>own sensitivity + H&D curves"]
    P --> V["print viewed<br/>under D50"] --> S["Display P3"]
```

Papers pair with films as in a laboratory: **Kodak negatives print onto Kodak
Endura Premier or the lower-contrast Kodak Portra Endura, Fujifilm negatives
onto Fujicolor Crystal Archive.** The two Kodak papers use their datasheets' tricolor
method: three exposures from a 3200 K tungsten lamp through red, green and blue
filters, with the three exposures balanced so a mid-grey negative prints
neutral.

**Fujifilm negatives print as in a digital minilab.** A digital minilab scans the negative in three narrow bands and exposes
the paper from that data. The route does the same with this project's scanner: it
reads the negative through the measured RGB light and the camera's sensitivity,
puts the three channels on one grey scale and forms Crystal Archive dyes with one
curve per channel. The dyes are the Type CA trace, read from a raster chart in the
sheet; the other paper charts are vector drawings. The tone is that of Crystal
Archive DP II, a paper made for Fujifilm's minilabs: the greys take the lightness of
a straight print of the negative on it, from the characteristic curves its bulletin
prints under laser exposure. What tone a Frontier's software sets is not public.
One set of tables serves every
Bayer camera under this light. A second set (`_MinilabSP3000_`) scans with the light
of a Frontier SP-3000 chart in place of the project's own. Its colours are slightly
calmer, 0.90 to 0.95 times the chroma of the first set. That chart has no verified
origin. Its curves stand on a faint level floor. The route assumes that this floor is
background and subtracts it, which no measurement confirms. Left in, it moves colours
by 2.4 to 2.9 ΔE2000 on average and lowers chroma to 0.86 to 0.89 times. The paper's own sensitivity and Fujifilm's own
colour processing are not modelled, so the route does not claim to match a
Fujifilm minilab. A [ColorChecker frame](colorchecker.md#colour-matrix-node-3) on the
roll can add a colour matrix.

The usable density window depends on the paper, negative and calibrated
exposure kernel: approximately 0.84 OD for Portra 400 on Endura Premier, 1.33 OD
on Portra Endura and 1.19 OD for Fujifilm 400 on the minilab table. The Print Adjustment
node exposes enlarger exposure and printer-light colour balance as controls
that start at zero, and contrast as a Gamma that starts at 1.00. Veiling flare is a build setting of
the print engine, zero in the shipped tables, with no node control.

The Print Shadows node is the last one before the print table. It eases the deep shadows of the
negative into the range that the paper still separates, because the paper's curve removes shadow
detail that no later correction can restore. Its curve takes the idea of the toe that ACEScct adds to ACEScc: a
logarithmic curve that joins a straight line in linear light with equal value and slope. The join and the
strengths are this project's own. The node is a display rendering choice, judged by eye, and
no paper behaves this way ([resolve.md](resolve.md#deep-shadows-on-a-display)).
`knowledge/idealised-print-on-a-display.md` holds the measurements and the sources.

The print table then subtracts the light that the paper's deepest black still reflects, about half a
percent of white. The subtraction fades out by mid-grey, so mid-grey and the lighter tones stay as the paper
gives them. The display's black is used in full, and every grey that the
paper separates stays separate. In a saturated dark colour, a channel below the paper's black is
clipped to zero and loses its tone. This too is a choice for a display. A print cannot show it.

The simulation targets the paper's colour treatment alone and renders an
idealised print: the enlarger adds no veiling flare, the paper curves come from
flare-free densitometry, and no surface glare or viewing surround is included.
Each omitted effect softens a physical print, none has a measured value, and
the adjustment controls stand in for them. Rendered contrast therefore sits
above that of a print in the hand, making contrast reduction at the adjustment
node ordinary use. The pairing carries no obligation: print emulation is a
look, and crossing papers, substituting another print-emulation LUT, or
grading directly from density forfeits only the claim to represent a specific
paper.

---

## The motion picture negative's three routes

Kodak Vision3 is a colour negative with the same coloured couplers and orange
colouration as still negative stocks. In practice it is scanned far more often
than printed, though Kodak documents both workflows. Three routes read the scan,
forking after the first node.

### The print route, the first choice

The print route does for Vision3 what the paper tables do for still negatives: it
makes the positive the negative was designed for. The model exposes the negative
onto KODAK VISION Premier Color Print Film 2393 through three printer beams, forms
the print's three dyes from its published curves, and projects the result. One
table serves the four stocks of one camera, and no ACES stage follows.

**An exact match to a real 2393 print is not the primary aim.** The data sheet
gives the starting point: the print's tone scale, its colour and the way its
dyes mix. A display is seen under other conditions than a cinema screen, and a good
picture on it needs adjustments that no print has:

- **Brightness.** The SDR print shows 18% grey at 18% of white, as the paper tables
  do. The HDR print keeps the darker laboratory aim of the data sheet, and the
  `Lamp` control sets the brightness of the projector.
- **Shadows.** Print film stops separating deep shadows before the negative does.
  The printer-lights node eases them into the range the print still separates.
- **Black.** The densest print still passes some of the projector's light. The last
  node subtracts that light and fades the correction out by mid-grey. It scales the
  three channels together, so the print's own colour stays.
- **Balance.** A trim acts as a change of exposure along the stock's neutral series.
  It fades out towards the unexposed film, which needs no correction.

`Shadows` and `Black` at 0 give the model of the print without the last two
adjustments of tone. What the data sheet leaves open, the printer's lamp and
filters above all, is assumed (PROJECT.md, Known limitations).

### The ADX16 route

The ADX16 route leads into an ACES timeline. One shared table maps the family to ADX16
code values (SMPTE ST 2065-3) over Academy Printing Density, the quantity a
motion picture printer sees through the negative. A second table carries the same
densities as ADX10 code values, and the picture is the same. The printer-lights node
then sets balance and exposure, the Academy decode brings the image into ACES, and the
ACES output transform renders it. No print film is simulated.

- **Exposure.** The three layers of Vision3 do not rise equally with exposure. One
  density on all channels would turn an overexposed frame green-cyan. The node moves
  each channel along the stock's own neutral series instead, so a corrected frame keeps
  its colours and the unexposed film stays close to black.
- **Balance.** A trim acts as a change of exposure on the same series. It shrinks
  towards the unexposed film, where a part of it is left.
- **Brightness.** A datasheet-exposed 18% grey decodes to 0.18 in ACES, which the ACES
  output transform shows at about 10% of display white. `Grey Lift` adds the stops that
  show it at 18%, and its Off setting leaves the grey at 0.18.
- **Shadows.** The ACES output transform squeezes the deep shadows. `Shadows` can open
  them before it, a choice by eye.

The Academy decode assumes a reference film the stock does not match, so the route's
accuracy bound is scored against the scene-referred route as a model reference. The
exposure correction is checked on the model only: no measured exposure bracket of
Vision3 exists. Resolve's built-in "LMT Kodak 2383 Print Film Emulation" may optionally
follow the decode for a print-through look.

### The scene-referred route

The scene-referred route is the per-stock path for graded work. Like
a digital intermediate, it estimates the relative scene exposure implied by
each stock's characteristic curves under its nominal balance illuminant. Off
the neutral series, that estimate rests on an assumption the published data
cannot test, and no frame has been checked against a known scene (PROJECT.md,
Known limitations).

```mermaid
flowchart LR
    N["scanner density"] --> U["dye amounts<br/>the stock's own traced set"]
    U --> C["log exposure<br/>each layer's characteristic<br/>curve, inverted"]
    C --> L["relative exposure<br/>about the datasheet's<br/>midscale neutral"]
    L --> M["XYZ (D65)<br/>fitted 3×3 under the<br/>stock's balance illuminant"] --> S["DaVinci Wide Gamut,<br/>linear"]
```

Each stock's scene table unmixes scanner density into the three image-dye
amounts using that stock's traced dye set, reading the LEDs through its traced
orange mask as left by the per-roll anchor. The ADX16 table instead reads
through the family-average mask and subtracts the mask's printing density
exactly as defined by the standard. Next, an amount-versus-exposure lookup maps
each dye amount back to the log exposure received by its layer. Because the
datasheet's three characteristic curves are integral densities of one neutral
exposure series, with each channel carrying unwanted absorptions from the other
two layers, the engine solves all three curves jointly: at every exposure, the
three dye amounts reproduce all three published densities, matching the
manufacturer's neutral. Exposure is scaled relative to the datasheet's midscale
neutral so that a published neutral decodes to 0.18 reflectance. A
three-by-three matrix, fitted across some 3,300 measured reflectances under the
stock's balance illuminant, then maps the three layer exposures to CIE XYZ and
DaVinci Wide Gamut. The balance illuminant is D55 for daylight stocks and
3200 K tungsten for tungsten stocks: tungsten stock shot under tungsten decodes
neutral without trim, while daylight stock shot under tungsten stays warm, as
recorded on film.

Two properties of the pipeline as a whole hold here in full. Nothing inspects
the picture: the mid-grey anchor is the datasheet's midscale neutral, and the
datasheet's camera-stops origin is reported beside it as a cross-check only,
the two differing by a uniform exposure offset per stock and never by a colour
cast. The datasheet's two charts of that neutral disagree, and the table
follows the characteristic series while the spectrum decodes off neutral by an
amount PROJECT.md registers. Published data defines the film's behaviour: the
tables diverge across stocks through their separately published characteristic
curves and spectral sensitivities, whereas the dyes agree across the family, as
PROJECT.md documents.

---

## Provenance of the numbers

This project measures the apparatus and takes the film from published spectra.
Reading a known target through the whole chain is more adaptive and needs no
literature, yet yields one fused number with no way to attribute an error.
Separating the two allows naming and bounding a systematic error.

Manufacturers publish characteristic curves and spectral dye-density charts as
*vector artwork* inside PDF datasheets. This project extracts the path geometry
of the drawn lines in preference to sampling pixels from rendered images,
calibrating axes to approximately 0.001 in log exposure and 0.02 nm in
wavelength. Because high precision is readily misled by framing errors, path
extraction is only the third of four steps:

1. **Forensics.** Report how each chart is drawn and what its axes state.
2. **Render the chart and examine it.** Some facts appear on the chart as
   words only.
3. **Extract** the path geometry.
4. **Overlay the result back onto the printed ink.** If the extracted curve
   lands on the drawn line, then frame detection, axis origin, axis step and
   sampling are simultaneously confirmed.

Step 4 carries more weight than any goodness-of-fit statistic. Evenly spaced
gridlines fit *any* origin and *any* step with zero residual, so a clean fit
demonstrates nothing. The ink overlay catches axis errors, and three distinct
axis errors in this project are visible to it and to nothing else.

> [!IMPORTANT]
> One rule governs all of the above: **a value that nobody measured never
> enters a fit as if it had been measured.** Where a spectral curve ends, its
> shape is not extrapolated, as extrapolating a plausible tail is the standard
> route to a confident wrong answer. Every engine must still account for bands
> outside measured support. It does so either as a bracket carrying the two
> admissible extremes through the chain with their spread recorded, or as a
> single labelled prior whose alternatives have been measured end to end. Every
> such sample is marked in the data file so a reader can exclude it
> (PROJECT.md, hard constraint 1). Tone curves are the one deliberate
> exception: the engines continue a characteristic curve's terminal slope
> beyond its digitised span, and the shipped print cubes engage that extension
> on none of the printable window (PROJECT.md, register entry 16). The Vision3
> scene tables, which invert a characteristic curve, do not extend it at all:
> the inverse lookup clamps at both ends of each stock's traced span, so no
> exposure beyond the published curve is ever synthesised.

---

[resolve.md](resolve.md) describes how DaVinci Resolve applies the tables these
decisions produce. [PROJECT.md](../PROJECT.md) catalogues every parameter and
every systematic error currently known.
