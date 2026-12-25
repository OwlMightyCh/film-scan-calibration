# Image dyes across C-41, ECN-2 and E-6: chemistry, measured peaks, and the surrogate basis

Collected 2026-08-16. This project decomposes every C-41 stock onto a warped
Vision3 basis: it models the dyes of a **still colour negative** process using
the dyes of a **motion-picture** process as surrogate. Register entry 8
records the consequence – every stock's fitted cyan sits well to the red of
the basis cyan – and names no mechanism for it. This note assembles the
literature on how the three processes form their dyes and where those dyes
absorb, alongside the repository's own data on the same question.

**Headline finding: the red-shift is not a cyan phenomenon.** All thirty-six
fitted displacements across the twelve-stock fleet, three dyes each, are
positive without exception under either the fitted shift parameter or the
derived peak shift (§4a, from the current fit records). Cyan carries the
largest shift, while magenta and yellow shift in the same direction on every
stock. The shared positive shifts describe a systematic relationship between
this surrogate basis and these fitted targets. They do not identify its
chemical cause: no null model establishes that stock-specific chemistry would
scatter around zero, since the stocks share design constraints, the fits share
one basis and one set of bounds, and Fujifilm 200 and 400 share a chart. Nor
do the fitted maxima independently identify the physical dye spectra (§4c).

**Second finding: the reversal dye data has an external check.** Independent
absorption maxima for E-6 dyes, measured after extracting and
chromatographically separating the dyes from real film, agree with this
project's digitised Kodak reversal peaks to within a few nanometres. This is
the first corroboration from an independent **laboratory measurement** that
any part of this pipeline has received. PROJECT.md records a separate external
check of a different kind, qualitative and uninstrumented, in the darkroom
convergence of Portra 160 and Portra 400.

---

## 0. Provenance and confidence

| Tier | Source | Status |
|---|---|---|
| **A, verified primary** | Silva, Parola, Oliveira, Lavédrine and Ramos, "Contributions to the Characterization of Chromogenic Dyes in Color Slides", *Heritage* 5(4):3946–3969 (2022) | Fetched in full. Dyes physically extracted from film and separated; λmax measured by HPLC-DAD |
| **A, verified primary** | Chatterjee, Trumpy and Ruedel, "Digital Unfading of Chromogenic Film Informed by Its Spectral Densities", *Heritage* 6(4):3418–3428 (2023) | Fetched in full |
| **A, verified primary** | US6296994B1, "Photographic elements for colorimetrically accurate recording intended for scanning", Eastman Kodak, filed 1999-03-01, granted 2001-10-02 | Fetched via Google Patents; quotations verbatim |
| **A, verified primary** | Coupler-chemistry patent literature on pyrazolone and pyrazolotriazole magenta couplers | Fetched |
| **A, peer-reviewed review, secondary on the chemistry it surveys** | P. Bergthaller, "Couplers in colour photography – chemistry and function, Part 2", *The Imaging Science Journal* 50(3):187–230 (2002) | Obtained and read in full; quoted figures checked against the page image (Sources) |
| **A, peer-reviewed review** | A. Plutino, "Color systems for motion picture film digitization: a critical review", *Color Research and Application* 49(6):609–617 (2024) | Obtained and read in full |
| **B, secondary** | General statements on differential dark fading of chromogenic dyes | Consistent across archival-sector sources; no single primary obtained |
| **Model calculation from repository data** | The fitted parameters, digitised peaks and support limits reported in §4 | Read from the shipped film data records; the fleet summaries on 2026-09-23 (§4 states the fields and expression), retained experiments on the dates each section gives |

---

## 1. How the image dyes are formed, and why the developer is part of them

Colour film forms no dye until development. Each emulsion layer holds a
**coupler** alongside the silver halide. In a masked negative, the cyan and
magenta layers' couplers are themselves coloured (the masking couplers of
`orange-mask-and-the-scanning-workflow.md`), so "colourless" describes the
image-forming reaction alone. During colour development, the developing agent
– an aromatic primary amine of the p-phenylenediamine class – reduces exposed
silver halide and oxidises at that site. The oxidised developer then reacts
with the coupler in the same layer, and that coupling reaction creates the
dye.

The consequence that matters here is structural. The dye is the **reaction
product of the developer and the coupler**, building the developer's molecule
into the chromophore. In the literature, the yellow and magenta dyes are
**azomethine** dyes formed from acylacetanilide and pyrazolone-class couplers
respectively. The cyan dyes are **indoaniline** dyes formed from phenols and
naphthols.

This makes the developing agent identified in
`process-chemistry-c41-ecn2-e6.md` a chemical fact about the dye set and not
merely a processing detail:

| Process | Developing agent | Dye set |
|---|---|---|
| C-41 | CD-4 | still colour negative |
| ECN-2 | CD-3 | motion-picture colour negative |
| E-6 | CD-3 | colour reversal |

**A tempting inference must be resisted.** It is natural to propose that the
C-41 to Vision3 red-shift follows from CD-4 against CD-3. The repository's own
data shows that the developer alone does not determine the spectrum: ECN-2 and
E-6 share CD-3, yet their cyan absorption maxima differ by roughly 26 nm (§3).
That observation does not isolate the contribution of CD-3 against CD-4 in the
C-41 to ECN-2 comparison, and it does not rank developer against coupler. No
controlled comparison obtained here does.

Bergthaller (2002) confirms this directly. The review attributes hue
throughout to coupler structure and gives its worked figures for couplers. A
CD-4 dye from a diacylaminophenol coupler shows "a main absorption band at
λmax = 690 nm", while "the absorption maximum of the CD-3 dye hardly exceeds
645 nm" for a pyrazolo[5,1-c](1,2,4)triazole coupler. **Those two figures are
not a controlled comparison**: the couplers differ alongside the developers,
so the pair must not be read as a CD-3 against CD-4 offset. The review also
notes that a given coupler's maximum "can be shifted to at least
650 nm" by formulation additives alone, placing an additional floor under how
precisely any developer-attributable shift could be resolved.

The developing agent is part of the chromophore and must contribute something,
yet no source obtained here isolates its contribution. Coupler selection is a
sufficient mechanism for cross-process differences of the size observed,
without the data to say it is the dominant one.

---

## 2. Coupler classes and unwanted absorption (tier A)

The three dyes are not equally well behaved, and the differences are by
design.

- **Yellow**, from acylacetanilide couplers, is spectrally the cleanest of the
  three and explains why yellow layers are generally left unmasked.
- **Magenta**, historically from **5-pyrazolone** couplers, carries a
  well-documented secondary absorption. The patent literature states that
  "pyrazolones have shortcomings with respect to color reproduction in that
  unwanted absorption around 430 nm causes color turbidity". The
  yellow-coloured masking coupler in the green layer exists to cancel that
  unwanted blue absorption.
- **Pyrazolotriazole** magenta couplers were introduced to remove it. They
  "have significantly lower unwanted absorption of blue and red light and… a
  narrower dye absorption bandwidth" than pyrazolone alternatives.
- **Cyan**, from phenols and naphthols, absorbs furthest into the red, and its
  peak placement varies most between product families (§3).

Bergthaller (2002) puts the magenta figures at 545 nm for anilinopyrazolones
against 555 nm for acylaminopyrazolones, and describes the pyrazolotriazole
side absorption at about 440 nm as "although present… neglible". He goes
further: "the exclusive introduction of pyrazolotriazole type magenta couplers
into colour negative film could make yellow masking couplers dispensable."

**A consequence for this project, and it is measurable.** A stock built on
pyrazolotriazole magenta needs less yellow masking coupler than one built on
pyrazolone magenta, so two stocks may differ in mask strength as well as in
dye shape. The datasheets leave each stock's coupler class undisclosed; they
publish D-min, from which mask strength reads directly. §4f reports that
measurement: a stock-dependent input that owes nothing to the surrogate fit
and varies substantially across the fleet.

**Vintage caveat.** Bergthaller's review covers coupler development to about
2000, whereas this fleet models its stocks from their current datasheet
editions (or the final datasheet for discontinued Pro 400H). When the review
states which coupler class a film "uses", it describes the state of the art
two decades ago and must not be attributed to any stock shipping today. This
note uses the review to name mechanisms and predict what is measurable, never
as a fact about a current emulsion.

---

## 3. Where the dyes actually absorb

### 3a. Independently measured E-6 maxima (tier A)

Silva et al. (2022) extracted dyes from the borders of two slide films,
separated them by preparative thin-layer chromatography, and measured
absorption maxima by HPLC with diode-array detection.

| Film | Process | Cyan | Magenta | Yellow |
|---|---|---|---|---|
| Kodak Ektachrome 160T (EPT) | E-6 | 663 nm | 551 nm | 442 nm |
| Fujichrome Provia 400X (RXP) | E-6 | 651 nm | 546 and 551 nm | 451 nm |

Silva et al. found **two distinct magenta dyes** in Provia 400X, a detail no
datasheet discloses. A three-component decomposition can still represent that
layer if the two species keep a fixed concentration ratio over the modelled
conditions, with one magenta basis spectrum standing for their weighted sum; a
fourth independent component is needed only where the ratio varies. Silva's
maxima describe extracted dyes measured in solution by diode-array detection
at a stated 4 nm resolution.

### 3b. Comparison with this project's digitised peaks

The repository's reversal peak wavelengths, traced from manufacturer charts:

| Stock | Cyan | Magenta | Yellow |
|---|---|---|---|
| Ektachrome E100 | 658.8 nm | 549.9 nm | 444.0 nm |
| Provia 100F | 657.4 nm | 542.6 nm | 442.8 nm |
| Velvia 100 | 661.7 nm | 553.0 nm | 445.6 nm |
| Velvia 50 | 659.6 nm | 544.4 nm | 447.4 nm |

Against Silva's measured Kodak E-6 values of 663 / 551 / 442, the project's
Ektachrome E100 tracing agrees to **4.2 nm in cyan, 1.1 nm in magenta and
2.0 nm in yellow**.

These are different Kodak emulsions, so exact agreement is not expected.
Silva's values also measure dye **in solution** after extraction, whereas
datasheet curves measure dye **in gelatin**: solvatochromic shifts of a few
nanometres between the two are ordinary, and Silva's detector resolution is
4 nm. No uncertainty budget combines those terms, so the agreement is reported
as an observation and not as a residual within a stated tolerance.

It serves as a plausibility check on the reversal tracing from an independent
laboratory measurement of other emulsions and other measurement media. It
neither calibrates this project's wavelength axis nor validates the E100
reconstruction.

### 3c. The cross-process picture

Adding the Vision3 basis peaks recorded in every C-41 fit audit:

| Dye set | Process | Cyan | Magenta | Yellow |
|---|---|---|---|---|
| Vision3 basis | ECN-2 (CD-3) | **685.0 nm** | 539.0 nm | 448.0 nm |
| Kodak E-6, digitised | E-6 (CD-3) | 658.8 nm | 549.9 nm | 444.0 nm |
| Kodak E-6, measured by Silva | E-6 (CD-3) | 663 nm | 551 nm | 442 nm |

The ECN-2 cyan sits roughly **26 nm to the red** of the E-6 cyan despite the
shared developing agent, while its magenta sits about 11 nm to the **blue**.
The directions differ per dye. Developer identity alone therefore does not
determine the spectrum; this comparison leaves the CD-3 against CD-4
contribution unquantified and does not rank developer against coupler (§1).

There is a design reason to expect exactly this. A reversal film is viewed
directly, so its dyes must look correct to the eye. A negative is an
intermediate whose dyes need only modulate the exposure of a print material,
allowing its cyan to sit wherever the print material's red sensitivity lies.
US6296994B1 states that freedom in its limiting case for scanned film: "the
color negative elements are intended exclusively for scanning… Thus the actual
hue of the image dye produced is of no importance."

**Bergthaller (2002) states the mechanism outright**, and it is more specific
than the general argument above. Writing of cyan couplers, at journal page
208:

> "Dyes from 2,5-diacylaminophenol type couplers such as (32) (Fig. 17) exhibit
> a very high level of stability to reduction, but their main absorption band
> hardly exceeds λmax = 660 nm. Since the spectral sensitization of colour paper
> had been fitted to that of naphthol couplers (peak sensitivity at 690 nm) and
> changes in the photographic design of colour paper were out of question, cyan
> couplers designed for new colour negative films had to be adapted in their
> structures, to exhibit absorption maxima, λmax, of about 690 nm."

So the cyan peak of a colour negative film is **set by the red sensitisation
of the paper it must print onto**, fixed at 690 nm and closed to change.
Having no print stage to satisfy, reversal film kept the 2,5-diacylaminophenol
couplers at ≤660 nm. Bergthaller notes that those couplers have "been in
constant use as cyan couplers in colour reversal film for more than 20 years",
and adds elsewhere that for a reversal coupler "an absorption maximum of the
cyan dye not exceeding 660 nm might be acceptable".

Two comparisons follow, with different outcomes:

- **Reversal.** Literature ≤660 nm; Silva's measured values 651 and 663 nm;
  this project's digitised peaks 657.4–661.7 nm. All three agree.
- **Colour negative.** Literature "about 690 nm"; this project's shipped C-41
  cyan model peaks 699.0–713.3 nm (§4c). **These do not agree on ten
  stocks, and the disagreement is a property of the better optimum.** In the
  2026-08-16 single-start population, a fixed start of the same fit landed 8
  to 13 nm less red (691.8–708.2 nm) and would have read as agreement with
  Bergthaller's design target. The seeded multistart reaches strictly lower
  residuals and places the fitted peak beyond the 700 nm grid edge on every
  stock except Fujicolor 100 and Pro 400H, which land at 699.0 and 699.9 nm.
  On ten stocks the shipped cyan is still rising at the 700 nm edge of the
  output grid; the fitted peak is an extrapolation there, making the
  discrepancy as likely an extrapolation artefact on the surrogate's flank as
  a statement about the dye. Read §4c before using either figure.

The negative comparison supports the DIRECTION of §4a's red-shift: with no
knowledge of coupler chemistry, a nine-parameter warp of an ECN-2 basis moves
every C-41 cyan toward and past the 690 nm target named by the chemistry. It
does not corroborate the fitted peak values, which sit beyond the output grid
as extrapolations on ten stocks (§4c), and it does not validate the
model-dependent per-layer split. Chemistry here supplies a plausible mechanism
for the shift; it measures nothing.

---

## 4. What the repository's own data says

On 2026-09-23, the fleet summaries in §4a and §4c read the twelve current fit
records (fitted parameters, peak shifts and pinned bounds) and the shipped
cyan dye curves. Each model peak equals the recorded 685 nm basis peak plus
the stored displacement, while the sampled argmax comes from the stored 1 nm
grid. Experiments retained in §4b, §4d, §4d-bis and §4d-ter carry their own
dates and populations; figures from the 2026-08-16 single-start population
carry explicit labels and do not mix into the current fleet summaries.

### 4a. Every fitted shift is positive

Fitted shift **parameters**, in nanometres, from each stock's fit record. The
warp is `basis(p + (λ − p)/w − s)`, whose peak lands at `p + s·w`, so these
are not peak displacements:

| Statistic | Cyan | Magenta | Yellow |
|---|---|---|---|
| Mean | +21.25 | +5.22 | +6.02 |
| Minimum | +12.33 | +2.46 | +4.43 |
| Maximum | +25.00 (bound) | +9.24 | +7.87 |
| Negative values | none | none | none |

The derived peak displacements, also from the fit record, are the quantity to
use for any cross-stock comparison:

| Statistic | Cyan | Magenta | Yellow |
|---|---|---|---|
| Mean | +22.58 | +4.62 | +6.42 |
| Minimum | +13.96 | +2.17 | +3.90 |
| Maximum | +28.27 | +8.08 | +8.63 |
| Negative values | none | none | none |

**Several stocks move their cyan peak FURTHER than the 25 nm the bound
nominally permits**: the peak lands at `p + s·w`, and `wC` rests on the 1.15
ceiling for five stocks (Ektar 100, Gold 200, Portra 400, Superia Premium
400, Ultra Max 400).

Two of the twelve pin `sC` at +25.00 – Fujifilm 200 and 400, which share one
chart – while Pro 400H rests free at +15.53 with no parameter on a bound
(§4d-ter). Pro Image 100 sits free of the bound at +24.9996 and reaches
28.27 nm. Ektar 100, Ultra Max 400, Portra 400 and Portra 800 exceed 25 nm
through width alone. Fujifilm 200 and 400 form the opposite exception: they
pin `sC` while `wC` rests on 0.85, moving their peaks only 21.25 nm.

The smallest displacement in the fleet is Fujicolor 100's at 13.96 nm, then
Pro 400H's at 14.88 nm. Seven of the twelve records carry at least one
pinned parameter, a cyan shift or a cyan width in every case; the magenta and
yellow widths run on 0.5–2.0, a range no stock reaches. See PROJECT.md
register entry 12.

**Thirty-six shifts out of thirty-six are positive.** Register entry 8
describes this for cyan alone. Magenta and yellow show smaller shifts in the
same unanimous direction, so the register understates the effect: the whole
C-41 dye set, cyan included, sits to the red of the Vision3 basis.

### 4b. Tracing error cannot explain it

A wavelength-axis calibration difference between the raster-traced Vision3
sheets and the vector-traced Kodak C-41 sheets is the obvious competing
explanation. The repository already contains the control that bounds this.
Ektachrome E100's `cross_validation` block compares the **vector** E100 chart
against the **independently traced raster** 100D chart for the same emulsion.
It reports a best-fit lateral shift of **0.5 nm in cyan, 1.0 nm in magenta and
1.5 nm in yellow**, at RMSE 0.0063–0.0113 D.

That is the same vector-against-raster comparison on the same digitising
machinery, and it lands within 1.5 nm. A mean cyan peak displacement of 22.58 nm is an
order of magnitude larger. **What the control excludes is a common, large
raster-against-vector axis offset.** It calibrates that one pair of charts
without independently calibrating each Vision3 raster or each C-41 sheet, so a
sheet-specific axis or tracing error remains possible and needs its own
control. Fit uncertainty (§4c) and chart-axis uncertainty remain separate
terms here.

This control leaves a second digitisation-side term unbounded. PROJECT.md
register entry 14 records that interior columns of the Vision3 trace
substitute a tracker prediction for a measurement on 0.4–5.2% of columns for
most curves and up to 22.9% on one; the ink-hit overlay misses this
substitution because a crossing supplies the neighbouring curve's ink. That
term sits on the basis side of exactly this fit.

### 4c. The fitted cyan peak is not resolved by the data

For ten of the twelve C-41 stocks, the shipped cyan argmax lands exactly on
700 nm, the last point of the output grid; Fujicolor 100's lands at 698 nm and
Pro 400H's at 699 nm. Adding `peak_shift_nm` to the 685 nm basis peak places
the modelled peaks at 699.0–713.3 nm, with **ten beyond the grid entirely** and
Fujicolor 100's and Pro 400H's at 699.0 and 699.9 nm. On ten stocks the fitted
cyan curve is still rising at 700 nm, leaving the peak unrepresented in the
shipped curve. These figures describe
the fitted model; no isolated dye maximum was measured.

The multistart's optima make this pattern near-universal. In the 2026-08-16
single-start population, a fixed start of the same fit placed the modelled
peaks at 691.8–708.2 nm, with three beyond the grid and seven still rising.
Across that population's multistart record, the strictly better-fitting
optimum on every stock was the one that sat further outside the measured data.
For Ektar 100, the 700 nm grid edge already lies 15.1 nm beyond the 684.9 nm
limit of that sheet's measured support.

Three Vision3 stocks with published layers give a known answer (PROJECT.md
register entry 8, known-answer test of the cyan peak). Fitted on the other
three Vision3 sets, their cyan peaks land within one trace pixel of the
published maximum when the support reaches 700 nm. Cut at 670 or 680 nm, so
that the published peak lies 3–15 nm beyond the support, the fitted peaks move
−3.7 to +7.3 nm, and the aggregate RMSE does not change enough to show it.

A fitted peak wavelength at the edge of the grid extrapolates from the curve's
flank and must not be quoted as a physical property of the emulsion. Register
entry 8 warns about this under-determination when a stock pins more than one
bound.

### 4d. Stored support and the guarded 700 nm grid

**Current implementation.** The fit intersects chart audit support with
stored-array support, clamps both limits, rejects missing audit metadata for
canonical runs, and prints the fitted interval separately. Raising the grid
therefore cannot silently admit zero-filled samples through the audited fit
mask. The experiment below describes an unguarded extension and motivates the
existing guard; it is not a current defect.

The decomposition fit runs on a 400–700 nm grid at 1 nm. The support-based fit
mask can narrow that range and never extend it, making 700 nm a hard cap on
both the fit and the output.

Neither side of the fit requires that cap:

- The **Vision3 basis** traces to **798 nm**, with cyan still at 0.149 of peak
  at the far end. The endpoint itself is real ink after rolling back trailing
  predicted columns, though interior columns may hold tracked predictions; see
  register entry 14.
- The **Fujifilm sheets** are digitised well past 700 nm: Fujifilm 400 to
  717.7 nm, Fujicolor 100 to 719.1 nm, Superia Premium 400 to 719.2 nm, and
  Pro 400H and Fujifilm 200 similarly.

So the Fujifilm **sheets** trace 17 to 19 nm past 700 nm, in the band that
would constrain the cyan peak, while the basis holds measured values across
the same band.

**The canonical arrays do not carry it.** Every stock's datasheet record
stores its spectral arrays on a 400.0 to 700.0 nm grid at 1 nm (301 points)
without exception; every consumer reads that grid. Beside it, the five
Fujifilm-family files store the traced tail in a second full-support block
(400 nm to the traced end, null outside each curve's own trace), examined in
§4d-ter. The digitisation audit records the traced support limits for every
stock.

This produces a genuine mismatch. **The five Fujifilm-family stocks record an
upper support limit that lies beyond the end of their own stored array:**

| Stock | Array ends | Support limit | Beyond array by |
|---|---|---|---|
| Superia Premium 400 | 700.0 nm | 719.08 nm | +19.1 nm |
| Fujicolor 100 | 700.0 nm | 718.66 nm | +18.7 nm |
| Fujifilm 200 and 400 | 700.0 nm | 717.51 nm | +17.5 nm |
| Pro 400H | 700.0 nm | 716.88 nm | +16.9 nm |
| Portra 400 / 160 / 800, Ultra Max 400, Gold 200, Pro Image 100 | 700.0 nm | 699.5–700.0 nm | none, on or inside the array end |
| **Ektar 100** | 700.0 nm | 684.91 nm | none, correctly inside |

The fit builds its mask from the support limits, then intersects it with the
grid. Ektar is the case designed for this mechanism: its limit falls
**inside** the array and excludes the flat-held 685–700 nm tail. For the other
eleven stocks, intersecting with a 700 nm grid is the only thing keeping the
mask inside real data.

**Raising the cap therefore fabricates.** The project's resampler
**zero-fills** beyond the traced support. Extending the grid to each stock's
support limit appends up to 19 nm of zero density (perfectly clear film), and
the mask trusts the support limit and admits those points into the objective.
Against a basis whose cyan sits near maximum in that band, the target
collapses to zero while the model does not. The experiment uses a fit
population distinct from the shipped fits, so its RMSE column does not compare
with them. The result is unambiguous:

| Stock | RMSE at 700 nm | RMSE extended | Change | sC |
|---|---|---|---|---|
| Portra 400 | 0.01282 | 0.09328 | **+628 %** | +17.94 → −3.82 |
| Fujifilm 400 | 0.01793 | 0.13512 | **+654 %** | +25.00 → −11.35 |
| Pro 400H | 0.01091 | 0.13792 | **+1164 %** | +14.53 → −25.00 |
| Superia Premium 400 | 0.01961 | 0.23020 | **+1074 %** | +19.90 → −25.00 |
| Ektar 100 | 0.01226 | 0.01226 | **0.00 %** | +15.52 → +15.52 |

Every cyan shift inverts, the cyan width collapses onto the 0.85 floor, and
maximum absolute error reaches 0.92 D. Ektar 100 is an exact null control,
since its support limit of 684.9 nm is already inside the array, and its
perfect invariance confirms the harness only.

**The fit guard.** Before building the fit mask, the fit clamps both audit
support limits to the stored array's span, so the support limits can never
reach past stored data on any grid. A stock whose record carries no usable
audit refuses to run a canonical fit.

The experiment above leaves the support limits unclamped to measure what the
zero fill would cost. Under the guard, raising the grid alone changes nothing.
The measured tail enters only through the full-support block as extra residual
terms against measured samples: the shipped fits of the five Fujifilm-family
stocks admit it (§4d-ter), the seven Kodak sheets end at 700 nm, and the
unpublished fit-ensemble diagnostic follows the same objective. No fit evaluates the model on
zero-filled samples.

### 4d-bis. How much does the band buy, measured from inside 400–700 nm?

One measure of the band's influence pulls the top of the fitted band back
through real measured data from 700 nm to 670 nm and tracks the fitted cyan
shift. No fabricated point enters any of these fits.

| Stock | sC at 700 | at 690 | at 680 | at 670 | Swing |
|---|---|---|---|---|---|
| Fujifilm 400 and 200 | +25.00 | +25.00 | +25.00 | +25.00 | **0.00** |
| Superia Premium 400 | +19.90 | +19.80 | +18.24 | +17.94 | 1.96 |
| Ektar 100 | +15.52 | +15.52 | +14.00 | +12.16 | 3.36 |
| Portra 400 | +17.94 | +16.80 | +14.53 | +9.85 | 8.09 |
| Pro 400H | +14.53 | +14.17 | +13.99 | +25.00 | 11.01 |
| Fujicolor 100 | +7.14 | +5.55 | +0.52 | −8.53 | **15.67** |

The reddest few nanometres of the band strongly determine the fitted cyan
shift on some stocks – at 0.27 nm of shift per nm of band for Portra 400 and
0.52 nm/nm for Fujicolor 100 – and barely move it on others.

**Fujifilm 200 and 400, which pin the cyan shift bound, are completely
insensitive to the cut.** The table reports the 2026-08-16 single-start solve.
The shipped fits use a seeded multistart over the same bounds: two of the
twelve stocks pin `sC` at +25.00, and seven of the twelve rest on a bound of
one kind or another, as the fit records and PROJECT.md register entry 12
record.

Its design bounds what the cut establishes: it REMOVES measured data from
700 nm downward and leaves those two fits unmoved, showing insensitivity to
those deletions. It does not test what independently measured samples ABOVE
700 nm would do; §4d-ter runs that test by admitting the traced tail and finds
the Fujifilm 200/400 pin unchanged. Two further facts sit beside this result
without settling it. Two datasheets share the two stocks' dye chart
byte-for-byte, so the pair contributes one measurement – a limit on the DATA
and no demonstrated cause of the optimiser's bound hit. Moreover, two product
names sharing one chart is not proof that they share dye chemistry, only that
the sheets do not distinguish them.

The sweep establishes a broader, more useful point: for several stocks, the
fitted cyan shift is partly a property of **where the fitted band stops**.
That directly measures the under-determination in register entry 8 and
reinforces its rule that a pinned or extreme cyan shift is evidence about the
basis, never a property of the film.

**What the script reports.** Its stdout names the fitted range – the audit
span intersected with the stored array ("over the MEASURED support
399.8-700.0 nm (audit span intersected with the stored 400-700 nm array)" for
a Fujifilm-family stock) – distinguishing the fitted range from the digitised
range. Each stock's digitisation audit still records the wider digitised
support (to 719 nm on Superia Premium 400) as the record of the traced chart,
while the shipped dye tables carry the phrase "over the MEASURED support"
without a range.

### 4d-ter. The recovered tail in the objective

The five Fujifilm-family full-support blocks hold 16 to 19 traced samples
above 700 nm (four independent charts, with Fujifilm 200 and 400 sharing one).
Every traced sample is in the shipped objective: the tail enters as extra
residual terms, and the output curves stay on 400–700 nm. One fleet rule
admits the measured samples, so no stock's tail is kept or dropped for the
residual it costs. The measured aggregate reaches its red-region maximum at or
immediately before the band on every sheet: 694 nm on Fujicolor 100 (a local
maximum; the global one is the 454 nm yellow lobe), 696 on Pro 400H, 701 on
Fujifilm 200/400, and 705 on Superia Premium 400. The tail samples therefore
lie on the turnover and the descent.

The red cutoff's reach is measured by refitting on 400–700 nm alone under the
same basis, bounds and seeded starts. The tails also informed the width bounds
below, so this is a sensitivity and validates nothing:

| Stock | Shipped in-band / tail RMSE | 400–700 fit: tail RMSE | Cyan peak, shipped → 400–700 fit | sC, shipped → 400–700 fit | Largest dye move |
|---|---|---|---|---|---|
| Fujifilm 200 / 400 | 0.0119 / 0.0034 | 0.0043 | 706.3 → 706.3 nm | +25.00 pinned, stays | 0.0002 |
| Superia Premium 400 | 0.0196 / 0.0038 | 0.0070 | 707.6 → 707.9 nm | +19.67 → +19.90 | 0.0027 |
| Fujicolor 100 | 0.0216 / 0.0216 | 0.0491 | 699.0 → 702.4 nm | +12.33 → +15.13, cyan width pinned at 1.15 | 0.0214 |
| Pro 400H | 0.0105 / 0.0009 | 0.0017 | 699.9 → 700.0 nm | free, stays free | 0.0009 |

On four of the five sheets the cutoff barely moves the fit, and the 400–700
fit already lands within its in-band error of the tail; this identifies no
independent cyan component. On Fujicolor 100 the 400–700 fit overshoots the
tail by 0.045 D mean, placing cyan too far red. With the tail fitted, its
residual is 0.0216 D on the band and on the tail alike: the red flank falls
faster than the warped basis cyan can follow, a limit of the form at the
turnover.

The same tails set the per-dye width bounds uniformly across the fleet.
Magenta and yellow absorb inside the measured band, so their widths run on
0.5–2.0, a range no stock reaches. Held to 0.85–1.15, the magenta width pins
Pro 400H at 1.15 and moves its 400–700 fit into a second cyan basin (`sC`
pinned at +25.00, peak at 713.7 nm) that misses the tail by 0.0525 D. The cyan
width keeps 0.85–1.15 as an extrapolation guard: releasing it makes the
400–700 fits miss the tail further on the two stocks where the fit moves,
Superia Premium 400 (0.0070 → 0.0518 D) and Fujicolor 100 (0.0491 → 0.0700 D).

Fixed-shift profiles across the fleet (1 nm steps, tolerance crossings
bisected to 0.05 nm, excess against the unrestricted optimum; sampled
estimates) put the cyan peak within 0.4 nm on Fujifilm 200/400, 3–7 nm on
seven further stocks, and 12–16 nm on three (Portra 160, Portra 800, Pro Image
100) at 5% residual tolerance. Those same three stocks move 10–16 nm across
the four individual Vision3 stock bases and the family average, while the
other nine stay under 3 nm, showing ambiguity across every chart–basis
combination tested. Status M density of the reconstructed midscale spreads at
most 0.017 D (red) across any of those sets – closure of the sum across
reconstructed midscales.

The maximum deviation from the canonical conversion measures a different
statistic. Each member's dye set is inverted on identical scan densities: 343
dye-amount triplets over seven levels from 0 to 2.5, LEDs behind the stock's
D-min, unity sensor, the shipped engine's clip of −0.5 to 6.0, every input
counted. Status M on unequal-amount inputs deviates by up to 0.139 D in green
(Portra 160), 0.055–0.070 D on Portra 800, Pro Image 100 and Superia Premium
400, and 0.003–0.028 D on the rest. Equal-amount inputs (not a photographed
neutral, because the curves are independently normalised) deviate by
0.002–0.051 D. Dropping every input on which any member solves a negative
amount removes the saturated colours and lowers Portra 160 to 0.100 D. The
two statistics appear side by side.

### 4e. The red LED sits on the cyan flank for negatives, and near the peak for reversal

This project scans at 640 / 544 / 450 nm. Measured against the shipped
peak-normalised cyan curves:

| Stock | Cyan at 640 nm | Cyan peak |
|---|---|---|
| Portra 400 | 0.6616 | at or beyond 700 nm |
| Ektar 100 | 0.6711 | at or beyond 700 nm |
| Ektachrome E100 | 0.908 (of a 0.948 peak) | 658 nm |

(Read 2026-09-23 from the shipped peak-normalised cyan dye curves, the
multistart fits under the per-dye width bounds. The figure moves with the
model state, across 0.645–0.6616 on Portra 400 and 0.650–0.6713 on Ektar 100,
and must be re-read on each use.)

For the negative stocks, the red probe sits on the steep rising flank of the
cyan absorption, where the local slope is approximately **+0.008 per nm**. As
a first-order illustration, a rigid 10 nm translation of the curve moves the
modelled cyan density at the red LED by about 0.08 in peak-normalised units,
close to a tenth of peak. A 10 nm change in the fitted peak is not in general
a rigid translation, since the fitted shift, width and amplitude correlate.
Across the fleet, the fitted cyan peak displacement spans 13 nm (14.9–28.3 nm,
§4a).

For reversal, the same probe sits near the cyan maximum on a flat part of the
curve, where peak-position error has far smaller effect.

**This connects two facts the register keeps separate**: cyan is both the
least determined parameter of the C-41 fit and the dye whose flank the red
probe samples. Hardware availability and channel decoupling constrain the LED
choice, so this is no defect in LED selection. The local slope is an
illustrative derivative and no ranking. Because the real channel integrates a
finite LED band, the sensor response and the mask, testing whether cyan error
propagates more strongly than magenta or yellow error through the full inverse
requires matched perturbations of all three dyes through the integrated
scanner model and its inverse, over one valid population, reporting residuals,
conditioning and failed solves. This project has not made that measurement.

Independently, Chatterjee et al. (2023) chose narrowband capture at **672 /
544 / 447 nm** for multispectral film digitisation. Their green and blue
choices lie within 3 nm of this project's; their red sits 32 nm further into
the red.

### 4f. The orange mask is a directly traced, basis-independent source of variation between the stocks

Bergthaller (2002) states that pyrazolotriazole magenta couplers have
negligible side absorption and that "the exclusive introduction of
pyrazolotriazole type magenta couplers into colour negative film could make
yellow masking couplers dispensable". If contemporary stocks use different
magenta coupler classes, they should carry different amounts of yellow masking
coupler – a difference measurable from the published D-min spectra without any
basis assumption.

Measured from each stock's own datasheet record on 2026-08-23, using D-min at
440 nm minus D-min at 650 nm as a mask-strength proxy:

| Stock | D-min 440 | D-min 550 | D-min 650 | B − R | (B−R)/(G−R) |
|---|---|---|---|---|---|
| Fujicolor 100 | 0.7554 | 0.5567 | 0.1549 | **0.6005** | 1.495 |
| Superia Premium 400 | 0.8714 | 0.5800 | 0.2624 | 0.6090 | 1.918 |
| Portra 400 | 0.8179 | 0.6034 | 0.1952 | 0.6227 | 1.525 |
| Portra 160 | 0.8183 | 0.6188 | 0.1757 | 0.6426 | **1.450** |
| Ektar 100 | 0.8652 | 0.5983 | 0.2170 | 0.6482 | 1.700 |
| Pro Image 100 | 0.9673 | 0.6726 | 0.2769 | 0.6904 | 1.745 |
| Gold 200 | 0.9844 | 0.6361 | 0.2470 | 0.7374 | 1.895 |
| Ultra Max 400 | 0.9777 | 0.5880 | 0.2292 | 0.7485 | 2.086 |
| Portra 800 | 0.9941 | 0.5850 | 0.2188 | 0.7753 | **2.117** |
| Pro 400H | 1.0351 | 0.6996 | 0.2101 | 0.8250 | 1.685 |
| Fujifilm 200 and 400 | 1.0430 | 0.5848 | 0.0963 | **0.9467** | 1.938 |

**The spread is 0.346 D**, from 0.6005 to 0.9467. For orientation, beside the
other density-valued quantities this project reports:

| Quantity | Magnitude |
|---|---|
| Basis sensitivity of the dye decomposition | 0.027–0.058 D |
| Inter-stock distances between fitted dye sets | 0.021–0.219 D |
| C-41 process-control tolerance (Z-131) | ±0.03–0.09 D |
| **Mask-strength spread across the fleet** | **0.346 D** |

These four quantities share a unit and nothing else: a fleet-wide range of a
two-wavelength proxy, a sensitivity to a handful of alternative bases, a
spectral shape-distance statistic between fitted dye sets, and a
densitometer's control-strip limits measure different observables over
different populations. Their ratios do not measure discrimination, and no
"order of magnitude" follows from them (even the raw ratio of the proxy range
to the largest inter-stock dye distance is 0.346/0.219, about 1.6).

The table supports the heading's claim: the traced D-min spectra provide a
stock-dependent input independent of the surrogate dye fit, and their
two-wavelength proxy varies substantially across the fleet. Its contribution
to distinguishability, and any ranking of it against dye-set differences, must
be assessed in a common output metric on a common patch population; this
section makes no such ranking. §4f-bis takes the first step in the print
cube's own ΔE.

The shape varies alongside the scale: the ratio (B−R)/(G−R) runs from 1.450 on
Portra 160 to 2.117 on Portra 800, making the mask's spectral profile a
per-stock property within the limits of a three-wavelength shape ratio
(§4f-bis).

The ordering is broadly coherent with Bergthaller's account. The slower
professional Kodak stocks carry the weakest masks (Portra 400 at 0.623, Portra
160 at 0.643 and Ektar 100 at 0.648), while the consumer and older
formulations carry among the strongest (Gold 200 at 0.737, Ultra Max 400 at
0.749 and Fujifilm 200/400 at 0.947) – though Portra 800, professional yet
fast, sits at 0.775, above both Kodak consumer stocks. That pattern matches a
shift in premium films toward pyrazolotriazole magenta, requiring less yellow
masking coupler. **It is a consistency and no proof:** no datasheet names a
coupler class, and these data cannot close the inference from mask strength to
coupler chemistry.

**How far this reaches into the deliverables is a separate question, measured
in §4f-bis.** The print branch uses one engine in two forms: one for the seven
Kodak stocks on Endura Premier or Portra Endura, and one for the five Fujifilm
stocks on Fujicolor Pro Laser TYPE II. Each form accepts only its own stocks.
It builds the negative as `N(λ) = Dmin(λ) + Σ dye · DYE(λ)` and reads
`Dmin(λ)` from each stock's own digitised curves, so a strongly
stock-dependent term independent of the surrogate basis enters the print
branch. It does not follow that the shipped print cubes differ by anything
like 0.346 D.

The engine applies a full per-channel **grey-axis lock**, constructing a
monotone, intensity-dependent mapping per channel from raw to required log
exposure so that the model's neutral response follows one master curve over
the calibrated range. That gives more freedom than the fixed per-channel light
offsets of a printer's colour balance. Because it is a rendering and
calibration choice of the model, it should not be equated with printer
balancing and does not validate a real print's neutral scale. **The lock
absorbs the per-channel component of any mask difference along the neutral
axis by construction.**

What survives is the part a per-channel scalar cannot represent: the mask's
spectral shape *within* each of the paper's three sensitivity bands, and its
consequences away from the neutral axis. The shape variation measured above,
with (B−R)/(G−R) running from 1.450 to 2.117, is real and is exactly that kind
of term; §4f-bis measures its effect within the stated model experiment.

### 4f-bis. Measured: how much of the mask reaches a cube

Run 2026-08-16 on Endura Premier under the 3200 K kernel; this does not
measure the shipped Pro Laser kernel. The test constructs pairs of engines
differing **only** in the D-min spectrum. Performing the swap after
construction sends both engines through the identical code path, leaving the
negative's support and every other derived quantity untouched; the test then
re-solves the grey-axis lock against the new mask exactly as in a real build.
The paired engines share dyes, paper, illuminant and support handling
throughout, making any difference mask-attributable by construction.
Evaluation covers a 25³ grid (15 625 nodes) plus a 128-sample grey ramp.

**Null control.** Re-injecting a stock's own mask and re-solving the lock
reproduces the engine exactly: maximum linear-P3 difference **0.000e+00**.

| Mask swap (dyes held fixed) | Δ(B−R) | Δ shape ratio | neutral max ΔE | nodes > 1 ΔE | max ΔE |
|---|---|---|---|---|---|
| Fujicolor 100 → Fujifilm 400 mask | +0.346 | +0.443 | 0.036 | 20.4% | 5.50 |
| Portra 400 → Gold 200 mask | +0.115 | +0.368 | 0.101 | 12.7% | 3.62 |
| Ektar 100 → Pro 400H mask | +0.173 | +0.014 | 0.131 | 1.2% | 1.55 |
| Fujicolor 100 → Superia Premium 400 mask | +0.009 | +0.423 | 0.027 | 18.8% | 4.02 |

**The lock behaves as predicted on these mask swaps.** Across every pair, the
grey ramp differs by at most 0.131 ΔE2000. This result holds the dyes, paper
and illumination fixed; it does not establish identical neutral rendering
across the shipped stock presets. Whether an optical print balanced with fixed
printer lights achieves the same compensation across the scale remains
untested here; testing it would require a measured print or a fixed-trim model
on the same negative and paper. Equal Status A densities also differ from
visual neutrality, for which the engine offers a separate option.

**Off the neutral axis the mask survives.** For realistic stock pairs, 13–20%
of nodes exceed 1 ΔE2000, reaching 3.6–5.5 ΔE2000 at saturated colours.

**The contrast points to shape.** The last two rows are diagnostic pairs
chosen to separate the two. Ektar 100 → Pro 400H changes mask strength by
0.173 D with minimal change in the three-wavelength shape ratio, yielding 1.2%
of nodes above 1 ΔE and a maximum of 1.55. Fujicolor 100 → Superia Premium 400
changes strength by 0.009 D – **nineteen times less** – while changing the
ratio by as much as the extreme pair, yielding 18.8% and a maximum of 4.02.

Two limits keep this comparison suggestive. The two swaps sit on different
stock backgrounds, so they do not isolate shape from strength under controlled
conditions. Furthermore, (B−R)/(G−R) samples three wavelengths: it does not
establish whether two masks match or differ WITHIN each of the paper's
sensitivity bands, and scaling a non-flat spectrum still alters the
transmitted spectral weighting.

This matches the mechanism: a per-channel scalar lock compensates the mask's
overall level in each band and cannot compensate how mask density varies
**within** a band. That within-band profile reaches the print.

**Conclusion.** The orange mask provides a measured input difference between
stocks, independent of the inferred dye basis, spanning 0.346 D in the input
data. In this controlled Endura Premier experiment, mask swaps produce up to
5.50 ΔE2000 on saturated colours (the extreme pair; 1.55–4.02 on the other
three), while holding the grey ramp within 0.131 ΔE2000 on every pair.

These swaps form a controlled mask-only experiment inside a single engine and
measure the mechanism alone: three of the four cross a paper brand that the
pairing rule forbids, and no equivalent measurement exists for the Pro Laser
lock. The small neutral differences here do not establish the neutral response
of another kernel or stock preset.

Three caveats travel with this measurement:

- D-min measures the **whole** film base, comprising support tint and both the
  yellow and pink masking couplers. B − R is a proxy for total mask strength
  and does not isolate the yellow masking coupler. A spectrally neutral
  support cancels exactly in a two-wavelength difference; besides the
  couplers, non-neutral support tint and trace noise at the two wavelengths
  survive.
- **Fujifilm 200 and 400 are identical by construction**, sharing one dye
  chart, so they contribute one measurement and their extreme position should
  not be over-read.
- These published D-min values describe fresh film. Differential dye fading
  (§8) does not affect unexposed D-min in the same way it affects image dye,
  yet the masking couplers are themselves dyes and are not immune.

---

### 4f-ter. Cross terms of the loaded curves (measured 2026-12-06)

Each row is the change in the unwanted Status M channel for 1.5 D of the
peak-normalised curve over that stock's D-min, *measured here*. Support is
400–700 nm on the C-41 sets and 402–798 nm on Vision3. Vision3 rows are
traced; C-41 rows are surrogate fits.

| Stock | Cyan into green | Cyan into blue | Magenta into blue | Magenta into red | Yellow into green |
| :--- | ---: | ---: | ---: | ---: | ---: |
| Vision3 50D | 0.164 | 0.110 | 0.048 | 0.110 | 0.108 |
| Vision3 200T | 0.176 | 0.087 | 0.101 | 0.081 | 0.079 |
| Vision3 250D | 0.147 | 0.089 | 0.048 | 0.133 | 0.110 |
| Vision3 500T | 0.162 | 0.052 | 0.020 | 0.110 | 0.181 |
| Portra 160 | 0.093 | 0.163 | 0.029 | 0.110 | 0.136 |
| Portra 400 | 0.145 | 0.071 | 0.014 | 0.099 | 0.165 |
| Portra 800 | 0.142 | 0.069 | 0.021 | 0.096 | 0.190 |
| Ektar 100 | 0.144 | 0.067 | 0.020 | 0.101 | 0.158 |
| Gold 200 | 0.148 | 0.065 | 0.016 | 0.093 | 0.193 |
| Ultra Max 400 | 0.146 | 0.066 | 0.014 | 0.092 | 0.208 |
| Pro Image 100 | 0.129 | 0.077 | 0.017 | 0.102 | 0.153 |
| Fujifilm 200 / 400 | 0.059 | 0.302 | −0.001 | 0.082 | 0.243 |
| Fujicolor 100 | 0.177 | 0.058 | 0.007 | 0.102 | 0.173 |
| Superia Premium 400 | 0.158 | 0.063 | 0.056 | 0.145 | 0.094 |
| Pro 400H | 0.094 | 0.166 | 0.112 | 0.153 | 0.088 |

The figures describe the loaded curves under one reader, one background and
one amount. Broadband density is nonlinear, making these values finite
differences – neither local gradients nor background-independent coefficients.
They measure no mask consumption. Each C-41 row follows from the fit's
assumptions and cannot diagnose the chemistry those assumptions stand in for.

The cross terms follow the basis. Magenta into blue reads −0.001 to 0.112 on
the Vision3 basis, 0.008–0.168 parametric, 0.157–0.224 on E100, 0.255–0.305 on
Provia 100F, 0.192–0.260 on Velvia 50 and 0.057–0.258 on Velvia 100. They also
follow the reader. Vision3 magenta into blue reads 0.001–0.081 through the
scanner LEDs, 0.056–0.137 in APD and −0.027 to 0.046 in RP 180. Cyan into blue
moves the other way, 0.040–0.096 in APD and 0.120–0.179 in RP 180.
Cancellation therefore depends on the weighting, and this identifies no
intended print observer.

## 5. The modelling assumption, stated in the literature (tier A)

This project decomposes an aggregate spectral density into a weighted sum of
per-dye curves, assuming that densities add linearly. Chatterjee et al. (2023)
state this assumption and its justification explicitly:

> chromogenic, dye-based film "is a non-scattering material; hence, the
> Beer–Lambert law is deemed to be valid; the overall spectral density of the
> film is the sum of the spectral densities of the individual dyes with weights
> corresponding to their local concentrations"

The paper states no limit or breakdown condition. This gives a peer-reviewed
statement of the pipeline's core modelling assumption (which the repository
states without citation) and supports the geometry argument in
`densitometry-standards-and-density-metrics.md`.

---

## 6. Integral against analytical density (tier A)

The literature defines the vocabulary for this decomposition, and
`reading-datasheet-charts.md` and the PROJECT.md Invariants adopt it.

- **Integral density** is what a densitometer measures through the whole film:
  it blends the absorptions of all three dyes at every wavelength.
- **Analytical density** is the density attributable to each dye separately,
  proportional to the amount of that dye.

US6296994B1 describes the standard conversion between them and confirms the
matrix treatment as the accepted method: "a second set of speeds was generated
by taking the Status M densitometry and transforming it to analytical
densities using a 3×3 matrix treatment appropriate for the image dye set". It
also records the limitation this project encounters, that "the degree of
overlaps of sensitivity of the red, green and blue recording emulsion units
apparently can lead to problems in accurately portraying the unit responsivity
from integral densitometry", and warns that Status M and Status A "may have no
distinct meaning" when image dyes depart from the hues used in optical
printing.

**This project's decomposition is an integral-to-analytical conversion in
which the dye set is unknown and assumed.** Naming it this way simplifies
descriptions of the surrogate basis and connects the work to an existing
literature.

One qualification applies to the "matrix treatment": spectral response
channels relate linearly before the logarithm, whereas a matrix applied
directly between density triplets is a material- and range-dependent
approximation unless further conditions establish it (the Academy note, §4,
states the counterexample). Because the decomposition here is spectral, this
qualification governs comparisons with matrix conversions and leaves the fit
itself untouched.

---

## 7. Interimage and the scanning case (tier A)

US6296994B1 supports, from Kodak's side, the position PROJECT.md reaches for
the scene engine's interimage matrix. It describes traditional colour
correction as achieved "through interlayer interimage effects generally
produced by colored masking couplers and development inhibitor releasing
couplers".
For elements intended for scanning, it states that "the color correction that
was formally performed chemically can be done with higher effectiveness by
mathematical transformations
of the electronic signals". Films of that invention carry "less than 0.02…
millimole/m² of colored masking coupler" and "no colored masking coupler is
required".

Two points follow for this project.

1. Interimage and masking are alternatives to signal-domain correction. A
   developed negative already carries its interimage effect in the measured
   densities, which is the argument recorded in
   `interimage-effects-and-stock-differentiation.md` §5.4.
2. The patent describes films designed **without** a mask for scanning. Every
   stock in this fleet is a conventional masked negative, so that design case
   lies outside this fleet while clarifying what the mask is for.

---

## 8. Dye fading (tier B)

Chromogenic dyes fade selectively in dark storage. In their samples of
late-1970s Kodak material, Chatterjee et al. observe "yellow and cyan dyes
substantially faded, while the magenta dye is always well-preserved"; their
§2.2.2 also describes substantial differences between samples, one of which
retains its yellow. That study examines selected historical samples. Here, the
archival-sector generalisation that cyan and yellow fade before magenta
carries tier B confidence: fading behaviour depends on stock and storage
conditions, and this project establishes no per-stock rate.

The relevance here is a scope boundary. Every curve in the project's data
describes **fresh** film as published by the manufacturer, while any real scan
captures film that has aged since exposure. None of this project's transforms
model ageing, and no figure held here bounds the change in freshly processed
material.

Chatterjee et al. provides the reference for modelling it through per-dye
scalar fading factors solved against a known neutral. Their §2.2 adopts scalar
fading of fixed spectral shapes as an assumption, and their density-addition
approximation provides no independent empirical validation of this project's
spectral model.

Neither paper gives a quantitative fading rate per dye.

---

## 9. Open questions and material not found

- **No measured λmax for any C-41 or ECN-2 dye was located.** Silva et al.
  covers E-6 only. The cross-process comparison in §3c therefore rests on
  datasheet tracing for the negative processes and on laboratory measurement
  only for reversal.
- **The magnitude of the CD-3 against CD-4 spectral difference is
  unquantified.** No source obtained gives absorption maxima for the same
  coupler developed in both agents – the measurement needed to settle §1.
- **Which magenta coupler class each stock uses is not published.** Tracing
  D-min per stock does not identify that class, and §4f infers only a
  consistency. Attributing its variation to a particular chemistry would require
  a chemical method like that of Silva et al., applied to current C-41 stock.
- **Whether the measured off-axis mask difference is CORRECT is untested.**
  §4f-bis establishes that the mask reaches the print cubes and measures its
  magnitude; whether the resulting colours match a real print remains
  unestablished. Because digitised datasheet values drive the D-min spectra,
  the difference is no better than those traces. A validation roll remains the
  only route to confirmation, and the R/G/B separation wedges cover the
  saturated colours where the effect concentrates.
- **Mask consumption is still unmodelled off-neutral.** §4f-bis swaps a D-min,
  representing the mask at its maximum. How dye formation consumes the mask
  away from the neutral ratio remains the open systematic in
  `orange-mask-and-the-scanning-workflow.md` §5b, untouched by this experiment.
- Scarpace and Friederichs, "A method of determining spectral analytical dye
  densities", *Photogrammetric Engineering and Remote Sensing* 44:1293 (1978),
  determines unit spectral dye curves for three dyes from integral
  measurements at 16 to 19 wavelengths. This is the closest published analogue
  to this project's decomposition. NASA's record carries **no downloadable
  full text**, leaving it the one significant item still missing.

---

## Sources

- Silva, Parola, Oliveira, Lavédrine and Ramos, "Contributions to the Characterization of Chromogenic Dyes in Color Slides", *Heritage* 5(4):3946–3969, 2022 – https://doi.org/10.3390/heritage5040203 (tier A, fetched in full)
- Chatterjee, Trumpy and Ruedel, "Digital Unfading of Chromogenic Film Informed by Its Spectral Densities", *Heritage* 6(4):3418–3428, 2023 – https://doi.org/10.3390/heritage6040181 (tier A, fetched in full)
- US6296994B1, "Photographic elements for colorimetrically accurate recording intended for scanning", Eastman Kodak (Sowinski, Buitano, Link) – https://patents.google.com/patent/US6296994B1/en (tier A, fetched)
- US6787294B1, bicyclic pyrazolotriazole coupler with improved hue – https://patents.google.com/patent/US6787294B1/en (tier A, fetched)
- US5378587A, photographic material comprising a bicyclic pyrazolo coupler – https://patents.google.com/patent/US5378587A/en (tier A, fetched)
- US5972585, "Color negatives adapted for visual inspection", on masking couplers in reversal elements – https://image-ppubs.uspto.gov/dirsearch-public/print/downloadPdf/5972585 (tier A)
- Scarpace and Friederichs, "A method of determining spectral analytical dye densities", *Photogrammetric Engineering and Remote Sensing* 44:1293, 1978 – https://ntrs.nasa.gov/citations/19790026986 (abstract only, no full text available)
- P. Bergthaller, "Couplers in colour photography – chemistry and function, Part 2", *The Imaging Science Journal* 50(3):187–230, 2002 – doi:10.1080/13682199.2002.11784404 (tier A, obtained and read in full). **Scanned pages with an OCR text layer**: every figure quoted here was checked against the page image, and PDF page numbers run 185 behind journal pages
- A. Plutino, "Color systems for motion picture film digitization: a critical review", *Color Research and Application* 49(6):609–617, 2024 – https://doi.org/10.1002/col.22946 (tier A, obtained and read in full)
- National Film Preservation Foundation, colour dye fading – https://www.filmpreservation.org/preservation-basics/color-dye-fading (tier B)
