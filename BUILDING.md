# Building the cubes

Every LUT under `builds/` is produced by a script in `engine/`. This file
records the command behind each one, the flags that change what is produced,
and the check that confirms a build is correct; `PROJECT.md` holds the method
and the reasoning. Run every command from the repository root. Each engine
self-reports its accuracy metrics on stdout, and those lines are the
deliverable of a build: a build is not finished until they have been read.

## The engines

| Engine | Produces | Cubes |
|---|---|---|
| `engine/c41/c41_statusm_engine.py` | C-41 scanner density to Status M density | 12 |
| `engine/c41/endura_print_engine.py` | Kodak negative printed on Endura Premier or Portra Endura (SDR) | 14 |
| `engine/c41/minilab_print_engine.py` | Fujifilm negative through the digital minilab route on Crystal Archive (SDR), two scanner lights | 10 |
| `engine/reversal/reversal_transform.py` | reversal scanner density to D50 XYZ colorimetric density | 4 |
| `engine/ecn2/print2393_engine.py` | Vision3 scanner density printed on Vision Premier 2393, to Display P3, the primary route; also writes its `Printer Lights 2393.dctl` | 1 |
| `engine/ecn2/adx_engine.py` | Vision3 scanner density to ADX16 and ADX10 over Academy Printing Density | 2 |
| `engine/ecn2/v3_scene_engine.py` | Vision3 scanner density to scene-linear DaVinci Wide Gamut, per stock | 4 |

Those forty-six are the cubes recorded in `builds/cube_manifest.json`.

## C-41 negative: scanner density to Status M

One engine, parameterised by `--stock`. Twelve stocks, one cube each, written
to `builds/monochrome/c41/<Prefix>_StatusM.cube`. `<Prefix>` is the stock's
`cube_prefix` in `engine/c41/portra_stocks.py`, which defaults to its
`file_prefix`: Superia Premium 400 writes `Premium400`, and every other stock
uses its data-file prefix. The print cubes take the same prefix.

```
for s in portra400 portra160 ektar100 gold200 ultramax400 proimage100 \
         portra800 fujifilm400 fujifilm200 fujicolor100 superiapremium400 pro400h; do
  python3 engine/c41/c41_statusm_engine.py --stock "$s"
done
```

`--dye-json` and `--out-cube` override the dye data and the destination for a
basis-sensitivity ensemble run; the engine refuses either one alone, so an
ensemble build can never land on top of a canonical cube.

The engine reads the stock's traced D-min spectrum as well as its dye set: the
roll anchor divides the base and orange mask out of the frame in integrated
density, so the cube inverts the LEDs as seen through the mask, and the
self-report prints the centroid shift the mask imposes on each LED together
with a neutral-axis closure that reads the full traced midscale with the bare
LEDs and anchors it the way the DCTL does. That closure is the fit's own
Status M residual when everything is consistent. Four further lines: `corridor`
reads the sheet's neutral series (three Status M records solved together
through the spectral base) and the equal-dye heuristic box into scan density
against the corridor, neither being the film's gamut; `neutral offset` is the
image-dye Status M departure of that series from the diagonal at k = 0.22,
which the cube SUBTRACTS so the series meets the diagonal there (the print engines
add it back and check the header), with the share of lattice nodes that clip
at zero because a channel's image-dye density sits under the offset; the `LUT
65^3` line and the serialised-artefact line print the probe under both lookups,
tetrahedral first (the scheme the Resolve setup requires), the serialised
figure over the samples above the output floor with the floor share beside
it; and the
`quality-control tap` line gives the image-dye reading, the full reading a
densitometer sees, and how far adding integrated D-min misses it.

Fujifilm 200 and Fujifilm 400 share a dye set but not their characteristic
curves. The curves set each stock's neutral offset, so the two cubes differ by
at most 0.011 D, and the manifest records a separate hash for each.

## C-41 print emulation: negative to RA-4 paper

Each print cube chains **after** the matching `<Prefix>_StatusM.cube`, whose
output domain is its input domain. The pairing rule is fixed, Kodak negatives
on Kodak material and Fujifilm negatives on the minilab route, and `argparse` rejects
any other combination. The Kodak engine prints on two Kodak materials:

- `--paper endura_premier` (the default) writes
  `<Prefix>_EnduraPremier_DisplayP3.cube`, Display P3 only;
- `--paper portra_endura`, the lower-contrast paper, writes
  `<Prefix>_PortraEndura_DisplayP3.cube`, Display P3 only.

Every material is viewed under D50, the about-5000 K evaluation
light its sheet names, adapted by CAT02 to the D65 display white; each cube's
`VIEW` header line says so.

```
for p in endura_premier portra_endura; do
  for s in portra400 portra160 ektar100 gold200 ultramax400 proimage100 \
           portra800; do
    python3 engine/c41/endura_print_engine.py --stock "$s" --paper "$p"
  done
done
```

The minilab engine is the route of the five Fujifilm stocks. One
run without `--stock` writes all ten: `<Prefix>_Minilab_DisplayP3.cube` with this
project's scanner and `<Prefix>_MinilabSP3000_DisplayP3.cube` with the SP-3000
light. `--scanner own` or `--scanner sp3000` writes one of the two:

```
python3 engine/c41/minilab_print_engine.py
```

The build stops when the Status M cube carries another neutral offset, or when
raising one input channel does not raise the same channel of the print most:
the greys stay neutral even with two scanner bands or two dyes swapped. The
self-report prints the residual of the neutral solve, the chroma of the grey
ramp, the stock's published neutral series through the route, the share of nodes outside Display P3 and the interpolation error.
Its greys take the tone of Crystal Archive DP II through `PrintEmulationEngine`, so
rebuild it after any change to `endura_print_engine.py`, to
`data/papers/CrystalArchiveDPII_paper.json` or to a Fujifilm stock. That tone print
exposes the paper at 473, 532 and 685 nm, because the paper's provenance records
laser exposure, and balances the line powers as the Endura engine does its bands.

Outputs of both engines land in `builds/print/DisplayP3/`. Each cube subtracts its
paper's black in linear light, fading out by mid-grey. `paper black subtracted` prints the amount `b`, which the
`BLACK` header line repeats, and the share of nodes that gain a channel at 0 (1.4 to 3.1%). The
Endura engine exposes each Kodak material by the datasheets' tricolor method: a 3200 K
lamp through WRATTEN No. 25, 99 and 47B. The 47B proxy is No. 98 less No. 2B,
and a censored filter-chart point takes the lower end of its interval. The
engine balances the three band weights so that the lock needs equal
per-layer offsets at K_MID. The first header line of each Endura cube and the
build's `EXPOSURE` line give the lamp, the proxy and the band weights.
`tricolor band balance` prints the spread of the lock's offsets and the
balancing passes used (seven to nine on every Kodak stock). The balancing
stops once the spread is at or below 1e-11 logE, and the build stops with an
error if 30 passes do not reach it. The
engine refuses to run against a Status M cube whose header carries a
different neutral offset from its own. `neutral locus` reports the offset
added back to the input and how the sheet's neutral series prints through
the lock over k = 0.22 ± 0.12 and over the whole calibration span (its own
curvature, never fitted), then the sheet's midscale-neutral spectrum placed at
Y = 0.18 by a common offset, the other end of the neutral bracket.
`balanced-encoding floor loss` measures what the Status M cube's floor
clipped, exact render before against after the clip on a uniform dye probe:
the share below the floor, the mean on that share and the maximum. Two more
lines carry the print model's health. `paper tables`
reports the neutral-scale Status A solve that turns the paper's three
characteristic curves into per-layer amount tables (it closes to machine
precision on Portra Endura and within 1.2e-5 D on Endura Premier, where eight
far-toe samples clip at zero amount) and how much of the lattice runs off those tables.
`print-viewing support` names the band the viewing colorimetry integrates
(400–700 nm). `black` prints the deepest neutral the dyes reach, the
equal-density master's black, whether a roll-off is required, enabled and
applied, and the rendered black with its du′v′. `grey-axis lock
over the printable window` reports, per layer, the mean of the lock's
correction and its range. The mean is a constant per-layer offset, which is
what enlarger filtration applies to first order. The range is the departure
from a constant offset that the lock absorbs on the neutral axis. A fixed
filter spectrum can itself vary with the negative's density, so the range
alone does not exclude a physical pack. A range that grows after an edit is
the signal to look for.

## Print Adjustment DCTL

`Print Adjustment.dctl` is generated, because its Locus Stock
menu carries a table of each stock's neutral series. Regenerate it after any
change to a stock's datasheet data, dye set or `neutral_locus.py`, and after
the print cubes are rebuilt:

```
python3 engine/c41/locus_follow_dctl.py            # named Locus Stock menu
python3 engine/c41/locus_follow_dctl.py --slider   # numbered slider, if Resolve refuses the menu
```

It needs the Status M cubes under `builds/monochrome/c41/`, the DisplayP3
print cubes under `builds/print/DisplayP3/` and a C
compiler (`cc`). The run checks each stock's neutral offset against every
Status M cube header, simplifies each series until the complete transform
stays within 0.1 ΔE2000 of the full series, inputs moved by Density
Crosstalk's per-layer slopes included, writes the file, compiles it as C and tests the compiled file.
Each ΔE2000 check runs through every Display P3 cube the stock prints on:
Endura Premier and Portra Endura for Kodak stocks, the two minilab tables for
Fujifilm stocks. The worst paper counts. It
stops with `ACCEPTANCE FAILED` and the failing checks when the emitted file
misses its double-precision reference by more than 1e-5 k, departs from the
full series by more than 0.1 ΔE2000, differs from the plain transform with
the stock Off or in Literal mode, changes the input at the defaults, jumps at
a knot, or fails to invert. Section 5e feeds the file inputs already moved
by a per-layer slope, with the stock Off and on every stock: the file must
match its reference there, and also on a deterministic set across each
stock's three steepest segments. With the master at identity the file must
pass such an input through bit for bit. The `SIMPLIFICATION` table lists
knots kept, the tolerance reached, the curve error and the steepest segment
per stock. The bracket table (reported, not
enforced) gives mean/max ΔE2000 on true exposure brackets ±1 to ±3 stops for
the plain transform, a straight-line fit, the emitted curve and the
exact-locus reference; `!` marks a miss of mean 1 / max 2, `*` a Gain beyond
the ±0.2 slider. The full report lands in
`builds/_forensics/locus_follow/report.json`. When the archived roll caches
of the unpublished roll study exist, real-frame pixels join the validation
set; without them the run uses the synthetic inputs alone.

## Density Crosstalk DCTL

`Density Crosstalk.dctl` is an optional node on the negative.
Its diagonal sets a slope per dye layer; its off-diagonal sliders are an
experimental correction for a suspected processing error that couples the
dye layers. It is generated, because its Layer Basis menu carries each
stock's dye matrix. A second copy of the same file carries the colour matrix of a
ColorChecker calibration ([docs/colorchecker.md](docs/colorchecker.md)).
Regenerate the file after any change to a stock's dye set:

```
python3 engine/c41/crosstalk_dctl.py            # named Layer Basis menu
python3 engine/c41/crosstalk_dctl.py --slider   # numbered slider, if Resolve refuses the menu
```

The `--slider` run overwrites the menu file; run the menu build last. The run
needs a C compiler (`cc`). It writes
the file, compiles it as C and tests the compiled file. It stops with
`ACCEPTANCE FAILED` and the failing checks when a stock's dye matrix differs
from the print engine's or has a 2-norm condition number above 2, when the
defaults change the input, when the emitted file misses its double-precision
reference by more than 1e-5 k, when a diagonal matrix differs from an
independent layer-slope implementation by more than 1e-6 k, when Hold
Neutral moves a diagonal input by more than 1e-6 k, when the inverse matrix
fails to undo the forward pass, or when the menu and slider builds differ.
The full report lands in `builds/_forensics/crosstalk/report.json`.

## Print Shadows DCTL

`Print Shadows.dctl` is hand-written. Its three strengths come from the stocks'
neutral series and the print cubes, with the paper's black added back from the cube header. Check it after any change to either:

```
python3 engine/c41/print_shadows_check.py
```

The run takes about 10 s. It needs the DisplayP3 print cubes under
`builds/print/DisplayP3/` and a C compiler (`cc`). It solves the strength of every stock
and paper and compares the medians with the file, compiles the file and tests it, and
measures the lifted shadows through the print cubes. It exits 1 on a failed check. After a
cube change that moves a median, enter the new value in the file and in PROJECT.md, and
judge the picture again.

## Printer Lights ADX DCTL

`Printer Lights ADX.dctl` is generated, because its Locus Stock
menu carries a table of each Vision3 stock's neutral series. Regenerate it
after any change to the Vision3 data or the scene engine, and after the
ADX16 cubes are rebuilt, the per-camera cubes included:

```
python3 engine/ecn2/printer_lights_dctl.py            # named Locus Stock menu
python3 engine/ecn2/printer_lights_dctl.py --slider   # numbered slider, if Resolve refuses the menu
```

It needs `builds/monochrome/ecn2/Vision3 to ADX16.cube`, at least one
per-camera build under `builds/<Body>/` with its ECN-2 cube, and a C compiler
(`cc`). The run
scans each stock's neutral series through the monochrome cube into a
4001-point table and keeps the knots that hold each channel within 0.0005 D. It
also solves each stock's grey trims, the per-channel APD trims that place the
stock's mid-grey at AP0 0.18 on each channel through the decode, and the stops of its Grey
Lift, and writes them into the file. It then
writes the file, compiles it as C and tests the compiled file. It stops with
`ACCEPTANCE FAILED` and the failing checks when the emitted file misses its
double-precision reference by more than 1e-5 D, gives ADX10 and ADX16 densities more than
1e-5 D apart, departs from the full series
by more than 0.3 ΔE2000 between their ends, differs from the plain printer-light
transform with the stock Off, changes the input with the stock Off and Exposure and
trims at 0, places a stock's mid-grey more than 1e-4 off AP0 0.18 with Grey Lift Off,
misses the gain of a Grey Lift by more than 1e-4 stops, jumps at a knot, or fails to reverse (+Exposure then −Exposure, the grey trims taken
off). The run also stops when a rising channel falls, or when Shadows moves a tone
above 1 stop under mid-grey. The
grey-placement lines (reported) give each stock's grey trims and the decoded
grey without them, and for each per-camera build the difference from its own
grey trims. The cross-sensor check also
stops the run. For each per-camera build it takes the largest difference between a
move on the shared series and the same move on the series of that camera's cube,
between the ends of both, over −3 to +4 stops of Exposure and Grey Lift together, trims of 0.1 D and
Shadows 1 and 2; the limit is 0.0025 D. Each per-camera build is checked through the
sensor file its tables stamp, found in `data/cameras/` or `data/sensors/`; a folder
whose sensor file lies in neither is named and skipped. A per-camera build without
its ECN-2 cube fails the run, and so does an empty set. The bracket table (reported, not
enforced) gives mean/max ΔE2000 on the ColorChecker at ±1 to ±3 stops for
equal printer lights, a gain in ACES and Exposure; `!` marks a miss of mean 1 /
max 2. The full report lands in
`builds/_forensics/printer_lights_adx/report.json`, with the broad
reflectance sets, the differences beyond the ends of the series, and the
comparison with each stock's own-dye APD and with Annex C.

## ECN-2 negative

Three routes from the same input point (normalised scanner density, D-min
excluded, OD/3.30).

### The 2393 print

```
python3 engine/ecn2/print2393_engine.py [--sensor <camera>]
```

One run writes two files into the scanner's `ecn2/` folder: `Vision3 to 2393
Print.cube` and `Printer Lights 2393.dctl`. The DCTL holds each stock's neutral
series as that scanner reads it, so the two files form a pair. The run needs a C
compiler (`cc`). It compiles the DCTL, compares it with the engine over 150 settings
and stops with `ACCEPTANCE FAILED` above 1e-5 or when a rising channel falls.

Read these lines of the report:

- **The sheet against itself**: the print's gradient at the laboratory aim beside
  Kodak's 2.80, and the visual density of that aim beside 1.0. The chain uses neither.
- **File against the exact chain**: the error of the table.
- **One cube + trims vs this stock's own dyes printed direct**: the cost of one table for
  four stocks.
- **HDR toe rate** and **SDR film base**: the black of each stock. The run stops when
  the SDR base falls below the amount that `Print Black SDR.dctl` subtracts.
- **Highlight tint, one assumption changed at a time**: the spread that the data sheet
  leaves open.

`Projector Lamp PQ.dctl` and `Print Black SDR.dctl` are hand-written and serve every
camera. Their black amounts equal `BLACK` and `BLACK_SDR` of the engine.

### ADX16 and the scene

The ADX16 route leads into an ACES timeline: one run writes a single
stock-blind cube in two encodings, `Vision3 to ADX16.cube` and `Vision3 to ADX10.cube`, on the shared family-average dye basis, landing the scan on
ADX16 (SMPTE ST 2065-3) code values over Academy Printing Density as the entry
into the Academy decode `ADX16_to_ACES`. The run stops when the two differ by more than
2e-5 D. `--out-cube` writes the ADX16 cube alone. PROJECT.md carries the route's
accuracy bound.

```
python3 engine/ecn2/adx_engine.py [--sensor <camera>] [--out-cube P]
python3 engine/ecn2/adx_validate.py [--sensor <camera>]
```

The validator samples BOTH delivered cubes, the ADX16 cube and each stock's
scene cube, with the tetrahedral lookup the Resolve setup requires, checks
each cube's header against the requested stock and sensor and its eight
corners against their nodes under both lookups, and scores the decoded ADX
result against the scene cube's; the exact engine without its cube is printed
beside the scene cube as a diagnostic, and a trilinear line for the
ColorChecker set only. Read its dE2000 lines. In Resolve the ADX16 cube is followed by "Printer
Lights ADX.dctl", then decoded with input colour space ADX (16-bit); the
DCTL header carries the chain and the trim semantics. The ADX16 engine prints
a neutral-axis check per stock, read with the bare LEDs and anchored as the
DCTL does, and a family-mask bound per stock; read both after any change to
the mask or the dyes.

The scene-linear route is the secondary, scene-referred path, per stock
(characteristic curves and spectral sensitivities differ where the ADX16
synthesis is stock-blind), each cube ending in scene-linear DaVinci Wide
Gamut (D65):

```
for s in 50D 250D 200T 500T; do
  python3 engine/ecn2/v3_scene_engine.py --stock "$s"
done
```

The engine prints the Status M of the stock's traced Minimum Density curve
against the characteristic curves' floor (two charts, one quantity) and the
floor's solved dye amounts, which every table subtracts so that an anchored
scan of 0 is the curves' unexposed film, the share of each Status M channel's weight that the midscale
trace does not cover (a warning above 5%: that channel's anchor is a
partial-band density, 500T red), its matrix-fit residuals with the weighted
residual of the constrained solve beside that of an unconstrained fit
rescaled by row (the build asserts the constrained one is never higher), the
neutral amount tables' closure on all
three characteristic curves before monotone selection and through the final
tables, the neutral-axis exposure ramp, the corridor
requirement, a LUT-versus-exact-chain probe under both lookups,
tetrahedral (the scheme the Resolve setup requires, and the figure the docs
quote) and trilinear beside it, the tetrahedral figure split
by lattice cell (clean cells, whose eight corners all solved within the
published curves, against cells touching a table's end clamp or an unsolved
node), binned by exact-chain luminance, closed with a declared operating
region, a ColorChecker exposure sweep (the same colours at −4 to +2 stops,
retained where the exact inverse is unclamped and the scan lies inside the
cube: worst-channel error of the delivered lookup and how far a doubling of
exposure fails to double its output; read it for the shadows the uniform
dye-box probe under-samples), and an endpoint assertion that the inverse
lookup clamps
at both ends of every table. The ColorChecker "full chain" line is a plumbing
check only, forward and inverse sharing machinery; the D-min comparison is the
check against the sheet, and the table closure is a consistency check on the
solve, since it closes on the curves it was solved from. The tungsten stocks are fitted under a 3200 K blackbody scene
illuminant, the daylight stocks under D55, both Bradford-adapted to D65.
Outputs of both routes land in `builds/monochrome/ecn2/`.

## Reversal: scanner density to D50 XYZ

Four builds, selected by a positional name.

```
for b in velvia100-narrowband-d50 velvia50-narrowband-d50 \
         provia100f-narrowband-d50 ektachrome-narrowband-d50; do
  python3 engine/reversal/reversal_transform.py "$b"
done
```

Reversal is the only route whose density corridor is a build parameter (see
**The reversal corridor**). Before the sheet checks the build prints the
model-side self-report: `tail bracket` gives the D50 observer weight the
support-derived grid omits at each end and, on a neutral stack at dye 1.0,
2.0 and 2.5, how far each admissible tail policy (blocked or held below the
grid, held or clear above it) sits from the truncated observer the cube
ships, the bracket hard constraint 1 requires (register #2; on Provia the
cyan is measured to zero at the edge, so held and clear all but coincide
and the truncation sits outside the pair); `reachable nodes` carries the count of
reached nodes that close only with a negative dye amount, kept and counted
because convergence is not admissibility; `serialized` prints the LUT-versus-
exact-chain probe under BOTH lookups, tetrahedral (the scheme the Resolve
setup requires, and the figure the docs quote) and trilinear, since neither
bounds the other (one implementation for every engine, `engine/common/lut.py`),
and a second line for the corridor's corners and faces
over the samples the film reaches. Each build then ends with lines that are
checks against the sheet, independent of the model. `sheet closure` reads the
stock's traced characteristic curves, subtracts the sheet's D-min per channel
in integrated density and solves the three curves together into dye amounts
through the Status A responsivities: read the residual (machine precision),
the amount floor (a negative amount means the traced dyes cannot form the
sheet's neutral) and the count of rises with exposure. `sheet neutral on the
D50 table` is that series' a\*/b\* through the cube's own observer; it is not
zero on any stock, and PROJECT.md register #19 says what is known about why.
`base surrogate re-read` reads the surrogate base back through the Status A
responsivities and must reproduce the sheet's D-min triplet (within 0.001 D
on every stock); `base term` then gives the roll anchor's integrated D-min
subtraction error under that one surrogate tint, a sensitivity and never a
bound over other base spectra (register #17). The `written cube on
the sheet neutral` line is plumbing only.

## Per-camera builds

`--sensor` presumes a particular camera in front of the film. The default,
`none`, is a unity response at every wavelength, which makes the scanner
weights the illuminant alone; that is the canonical monochrome build, and
naming a body is strictly opt-in. Five engines accept it:
`c41_statusm_engine.py`, `reversal_transform.py`, `print2393_engine.py`,
`adx_engine.py` and `v3_scene_engine.py`. The RA-4 print engines do **not** and need not: their
input domain is normalised Status M density, which the scan cube has already
delivered, so a print cube is independent of the capture sensor, and a
per-camera fleet is twenty-three cubes.

The value is a bare name resolved against `data/cameras/`, so
`data/cameras/Fujifilm_GFX_100_ssf.json` is named as `Fujifilm_GFX_100`. A
value containing a path separator or ending in `.json` is taken as given.

### Bodies held

Forty-four, named as `--sensor` expects them. Several stand in for a sibling
sold under another name, and `data/cameras/index.json` records those aliases
in full.

**Canon**, twenty-one: `Canon_Digital_Rebel_XTi` (EOS 400D, Kiss Digital X),
`Canon_EOS_5D`, `Canon_EOS_5D_Mark_II`, `Canon_EOS_5D_Mark_III`,
`Canon_EOS_5D_Mark_IV`, `Canon_EOS_5DS` (also 5DS R), `Canon_EOS_100D`
(Rebel SL1, Kiss X7), `Canon_EOS_200D` (Rebel SL2, Kiss X9),
`Canon_EOS_200D_II` (EOS 250D, Rebel SL3, Kiss X10), `Canon_EOS_600D`
(Rebel T3i, Kiss X5), `Canon_EOS-1D_X_Mark_II`, `Canon_EOS-1Ds_Mark_II`,
`Canon_EOS-1Ds_Mark_III`, `Canon_EOS_M`, `Canon_EOS_R`, `Canon_EOS_R5` (also
R5 C), `Canon_EOS_R5m2`, `Canon_EOS_R6`, `Canon_EOS_R6m2` (also EOS R8),
`Canon_EOS_R10` (also EOS R50) and `Canon_EOS_RP` (also EOS 6D Mark II).

**Nikon**, eleven: `Nikon_D70`, `Nikon_D200`, `Nikon_D700`, `Nikon_D3300`,
`Nikon_D5100`, `Nikon_D5300`, `Nikon_D7000`, `Nikon_D800E` (also D800),
`Nikon_D810`, `Nikon_D850` and `Nikon_Z_f` (also Z 6II).

**Sony**, ten: `Sony_ILCE-6400`, `Sony_ILCE-7M3`, `Sony_ILCE-7M4`,
`Sony_ILCE-7CM2`, `Sony_ILCE-7RM2`, `Sony_ILCE-7RM3` (also 7R III A),
`Sony_ILCE-7RM4` (also 7R IV A and 7R V), `Sony_ILCE-7SM2`, `Sony_ILCE-7SM3`
and `Sony_ILCE-9`.

**Fujifilm**, one: `Fujifilm_GFX_100` (also GFX 100S). The X-series bodies are
excluded because X-Trans has no 2×2 colour filter pattern.

**Panasonic**, one: `Panasonic_DC-GX9`.

A named sensor writes to `builds/<Body>/<route>/`, beside and never on top of
the canonical cube in `builds/monochrome/<route>/`, and stamps
`# sensor: <file>` into the header. A body named `monochrome`, `print`,
`anchors` or starting with `_` is refused, since it would write into a
reserved folder. A camera folder is excluded by `.gitignore` and deliberately
absent from `builds/cube_manifest.json`. The camera builds the release carries
ship as one archive per body (docs/resolve.md, *Installing the tables*). The manifest check
recognises a camera folder by the sensor its tables stamp, reports it as one
summary line, and does not fail on it (`--strict-orphans` restores the
per-cube listing and the failing exit).

```
S=Fujifilm_GFX_100
for b in velvia100-narrowband-d50 velvia50-narrowband-d50 \
         provia100f-narrowband-d50 ektachrome-narrowband-d50; do
  python3 engine/reversal/reversal_transform.py "$b" --sensor "$S"
done
for s in portra400 portra160 ektar100 gold200 ultramax400 proimage100 \
         portra800 fujifilm400 fujifilm200 fujicolor100 superiapremium400 pro400h; do
  python3 engine/c41/c41_statusm_engine.py --stock "$s" --sensor "$S"
done
for s in 50D 250D 200T 500T; do
  python3 engine/ecn2/v3_scene_engine.py --stock "$s" --sensor "$S"
done
python3 engine/ecn2/adx_engine.py --sensor "$S"
python3 engine/ecn2/print2393_engine.py --sensor "$S"
```

### A measured monochrome assembly

A sensor-specific monochrome build names a response file under
`data/sensors/` by its path. The release carries one, for the QHYCCD
QHY600M-PH. `engine/scan/qe_sensor_import.py` reduces the published
quantum-efficiency table to that file and converts it to a response per unit
radiant power; `--check` compares the file on disk with the reduction
(`data/sensors/README.md`). The response has no colour filter, so the
reversal tables take the monochrome corridor, passed explicitly:

```
S=data/sensors/QHYCCD_QHY600M-PH_ssf.json
for b in velvia100-narrowband-d50 velvia50-narrowband-d50 \
         provia100f-narrowband-d50 ektachrome-narrowband-d50; do
  python3 engine/reversal/reversal_transform.py "$b" --sensor "$S" --corridor 5.00
done
```

The C-41 and ECN-2 loops above run unchanged with that `S`. The build writes
to `builds/QHYCCD_QHY600M-PH/` and pairs with the 5.0 shapers.

A named-sensor build is regenerated from the same engines as the monochrome
set, so a change to any engine that consumes `PHI` stales it alongside the
monochrome cubes: rerun the loops above whenever the manifest check reports
CHANGED on the corresponding monochrome cube.

## The reversal corridor

The corridor is the density range the reversal cube spans. It is an explicit
build parameter and is **not** inferred from a stock's physical dye Dmax. Cube
input and output are both scaled by it, so it must match the shaper DCTL pair
in force.
A wider corridor is numerical headroom for the lattice, nothing more: it says
nothing about whether the scanner reads those densities linearly or above
its stray light, which only a transmission wedge can establish.
`resolve_corridor` decides which value applies:

| `--sensor` | corridor |
|---|---|
| `none` | the config value carried on each `BuildConfig` |
| any named camera | `BAYER_CORRIDOR_DEFAULT` |
| either, with `--corridor` given | the explicit value, which wins outright |

A Bayer CFA concentrates each channel's weight where its own dye is dense, so
the same dye stack reads deeper than it does under a unity response, which is
why a named camera takes a wider corridor than the monochrome build. The
default is **not** a general Bayer constant: every body has to be measured the
same way.

### Determining the corridor for a new camera

Every reversal build prints the corridor in force and what the stock requires:

```
<build>: corridor 5.25 D; this stock needs 5.08 D at dye 4.0
```

The requirement is the peak scanner density the stock puts out anywhere in
the dye 0 to 4.0 box, probed over its corners, faces and a coarse interior
lattice: an off-neutral stack can read
deeper in a single channel than a neutral one. The procedure:

1. Build all four stocks with the new `--sensor` and record the requirement
   each one prints.
2. Take the maximum over the four. The corridor is that value rounded up to
   the next 0.25 D step, which is what the engine suggests in its own warning
   line when a corridor clips.
3. Confirm a shaper pair exists for that value among the shaper DCTLs. If not, add
   a matching `Preshaper X` and `Postshaper X`.
4. Rebuild all four at the chosen value, so the whole fleet shares one
   corridor and one shaper pair.

Choose the **smallest** step that clips nothing: a wider corridor clips
nothing either, but at a fixed 65 cubed grid it spends node spacing for
headroom no stock uses. The serialised RMSE printed by the self-check will not
settle this question, since it draws uniform samples over the dye box and the
corner where a slightly narrow corridor clips is a vanishing fraction of such
a draw; judge the corridor by the printed requirement.

## Verifying a build

The check is the cube manifest, which hashes numeric payloads only, so a
changed header comment does not register as drift:

```
python3 scripts/cube_audit.py manifest --check builds/cube_manifest.json
```

A change is correct when it reports CHANGED on exactly the cubes it should
have moved and MATCH on every other. Re-record only once the CHANGED set is
the intended one, and never to make an unexplained difference go away. The
sweep for unrecorded cubes reports each as ORPHAN, except per-apparatus builds
under `builds/<Body>/<route>/` whose headers stamp a named sensor, which
appear as one summary line per camera folder without failing the check
(`--strict-orphans` lists and fails them too). The swept directory is the deepest one containing every recorded path,
printed as `orphan sweep: <dir>`; `--root DIR` widens it.

Every table built from a negative's dyes carries a dye stamp in its header: the
dye policy, the dye file and that file's hash. The three dye-derived DCTLs open
with one such stamp per dye file they read. `python3 scripts/cube_audit.py
dye-policy` checks every stamp, DCTLs and camera folders included, which the
manifest does not record. The
print engines refuse a Status M cube whose stamp differs from their own.

`FILM_CLIPPED_DYE=1` clips negative dye density at zero in every consumer of the
negative's dyes. It is a comparison scenario, never a release setting, and it
stamps its tables `clipped`. Run a whole chain under one setting. Pass
`--out-cube` to the Status M and ADX16 engines. The print and scene engines
write to their canonical paths, so read those two in process.

Alongside the manifest, read the metric lines each engine prints.
`cube_audit.py` also offers `validate`, `sample` and `compare` subcommands for
inspecting a single cube or diffing two.
