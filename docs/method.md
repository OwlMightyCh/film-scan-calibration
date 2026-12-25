# Method: how the transforms are derived

This document sets out what the pipeline does to a scan and why, and states
where its numbers come from. It is the argument for trusting the tables.
[resolve.md](resolve.md) is the operational counterpart covering the node
chains in DaVinci Resolve, and [PROJECT.md](../PROJECT.md) is the exhaustive
technical reference.

[The pipeline, and what distinguishes it](#the-pipeline-and-what-distinguishes-it) · [Why a negative is printed onto paper](#why-a-negative-is-printed-onto-paper) · [The motion picture negative's two routes](#the-motion-picture-negatives-two-routes) · [Provenance of the numbers](#provenance-of-the-numbers)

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
    E -->|motion picture negative| D2["<b>Density cube</b><br/>scanner density to ADX16 codes<br/>over Academy Printing Density"]
    E -->|slide film| D3["<b>Density cube</b><br/>scanner density to<br/>CIE XYZ under D50"]
    D1 --> F["<b>Print emulation</b><br/>expose the negative onto RA-4 paper,<br/>view the print under D50"]
    D2 --> S["<b>ACES timeline</b><br/>Academy decode of ADX16,<br/>printer-light trims; ready to view"]
    D3 --> G["<b>Colorimetric</b><br/>the transparency as seen<br/>on a D50 light table"]
    F --> H["Display P3 / P3-PQ"]
    G --> H
```

A secondary route for motion picture negative, omitted from the figure, decodes
the same scan through the stock's dyes and characteristic curves to the scene,
delivering scene-linear DaVinci Wide Gamut for graded work. Both Vision3 routes
are set out under
[The motion picture negative's two routes](#the-motion-picture-negatives-two-routes).
Three properties distinguish this method from a curve-based workflow.

### Narrowband illumination

Three sequential exposures illuminate the film under red, green and blue
light-emitting diodes at 640, 544 and 450 nm, with spectral widths of 15, 32
and 15 nm at half maximum. Conventional scanners illuminate the frame with
white light and separate channels at the sensor: each sensor channel integrates
light through all three dye layers, and later processing must undo the
resulting crosstalk. Under narrowband illumination, each exposure interrogates
the film near a single wavelength where one dye dominates, keeping crosstalk
small at measurement. A consequence described under
[Limitations](../README.md#limitations) follows: because each exposure samples
one wavelength, the sensor's spectral sensitivity enters nearly as a
per-channel constant and largely cancels.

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
    N["negative<br/>image dye + unreacted<br/>coloured coupler"] --> L["exposing light<br/>Kodak papers: 3200 K lamp through<br/>red, green, blue filters<br/>Pro Laser: 473/532/685 nm lasers"]
    L --> P["RA-4 paper<br/>own sensitivity + H&D curves"]
    P --> V["print viewed<br/>under D50"] --> S["Display P3"]
```

Papers pair with films as in a laboratory: **Kodak negatives print onto Kodak
Endura Premier or the lower-contrast Kodak Portra Endura, Fujifilm negatives
onto Fujicolor Pro Laser.** The two Kodak papers use their datasheets' tricolor
method: three exposures from a 3200 K tungsten lamp through red, green and blue
filters, with the three exposures balanced so a mid-grey negative prints
neutral. Pro Laser is a laser-exposure paper, exposed at the Frontier's
documented 473 nm and 532 nm lines plus a 685 nm red chosen for the render,
using calibrated line powers. This models a hypothetical RGB laser enlarger. A
Frontier exposes from processed scan data, and its print fidelity is unmeasured
here.

**Fujifilm negatives have a second route, a digital minilab print of the camera scan
(beta).** A digital minilab scans the negative in three narrow bands and exposes
the paper from that data. The route does the same with this project's scanner: it
reads the negative through the measured RGB light and the camera's sensitivity,
puts the three channels on one grey scale and forms Crystal Archive dyes with one
curve per channel. The dyes are the Type CA trace, read from a raster chart in the
sheet; the other paper charts are vector drawings. The tone is borrowed from Pro
Laser, so the greys of the tables agree within 0.02 L\*. The colours are
calmer: 0.84 to 0.90 times the chroma of Pro Laser. One set of tables serves every
Bayer camera under this light. A second set (`_MinilabSP3000_`) scans with the light
of a Frontier SP-3000 chart in place of the project's own. Its colours are slightly
calmer still, 0.78 to 0.80 times the chroma of Pro Laser. That chart has no verified
origin. Its curves stand on a faint level floor. The route assumes that this floor is
background and subtracts it, which no measurement confirms. Left in, it moves colours
by 2.3 to 2.7 ΔE2000 on average and lowers chroma to 0.87 to 0.89 times. The paper's own sensitivity and Fujifilm's own
colour processing are not modelled, so the route does not claim to match a
Fujifilm minilab. A [ColorChecker frame](colorchecker.md#minilab-matrix) on the
roll can add a colour matrix.

The usable density window depends on the paper, negative and calibrated
exposure kernel: approximately 0.84 OD for Portra 400 on Endura Premier, 1.33 OD
on Portra Endura and 0.96 OD for Fujifilm 400 on Pro Laser. The Print Adjustment
node exposes enlarger exposure and printer-light colour balance as controls
whose defaults leave the image unchanged. Veiling flare is a build setting of
the print engine, zero in the shipped tables, with no node control.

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

## The motion picture negative's two routes

Kodak Vision3 is a colour negative with the same coloured couplers and orange
colouration as still negative stocks. In practice it is scanned far more often
than printed, though Kodak documents both workflows. Two routes read the scan,
forking at one node.

The ADX16 route is the primary path. One shared table maps the family to ADX16
code values (SMPTE ST 2065-3) over Academy Printing Density, the quantity a
motion picture printer sees through the negative, before entering the Academy
decode with per-channel printer-light trims. Decoded in an ACES timeline, a
datasheet-exposed 18% grey lands at 0.18, and the ACES output transform renders
the image. Because that decode assumes a reference film the stock does not
match, its accuracy bound is scored against the scene-referred route as a model
reference. Resolve's built-in "LMT Kodak 2383 Print Film Emulation" may
optionally follow the decode for a print-through look.

The scene-referred route is the secondary, per-stock path for graded work. Like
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
