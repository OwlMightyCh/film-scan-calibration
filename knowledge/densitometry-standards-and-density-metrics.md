# Density metrics: Status M, printing density, APD, and measurement geometry

Collected 2026-08-16. This project treats three different density metrics as
fixed references: Status M for C-41, Academy Printing Density for ECN-2
(encoded as ADX16 under ST 2065-3, with SMPTE RP 180 retained as a
comparison), and Status A for the RA-4 paper inversion. This note records from
the standards themselves what they say and what they claim about their own
accuracy.

**Headline finding: SMPTE RP 180 states in its own introduction that Status M
"can only approximate printing densities for most materials".** The two metrics
this project uses for its two negative paths are not interchangeable, and the
standard that defines one of them says so explicitly.

A later section (§6) applies the distinction to printing. Kodak designs a
negative so that its three curves are parallel as the paper sees them. A
neutral that is equal in printing density reads unequal in Status M. Unequal
Status M slopes on a published neutral series are therefore expected. On the
print model's seven Endura Premier pairs, a move along the stock's own neutral
series is the closer analogue of an enlarger print-down, while an equal
Status M offset is the poorer one (a model closure; no print was measured).

A second result is a clean verification. The repository's RP 180 responsivity
table, whose provenance note recorded that it had never been checked against
the standard, **matches the published table exactly** at every wavelength.

---

## 0. Provenance and confidence

| Tier | Source | Status |
|---|---|---|
| **A, verified primary** | SMPTE RP 180-1999, *Spectral Conditions Defining Printing Density in Motion-Picture Negative and Intermediate Films*; SMPTE ST 2065-2:2012, *Academy Printing Density* | Both fetched in full from `pub.smpte.org`, including their numeric responsivity tables. Quotations below are verbatim |
| **A, verified primary** | Kodak publication Z-131, which sets the density status in which C-41 process control is read | Fetched; see `process-chemistry-c41-ecn2-e6.md` |
| **A, primary, tables compared** | ANSI/ISO 5-3-1995 (ANSI/NAPM IT2.18-1996), the public US adoption identifying itself as identical to ISO 5-3:1995 | Tables 3 (Status A) and 4 (Status M) compared numerically against the repository's transcriptions; the text was not otherwise read, and the 2009 edition was not obtained |
| **A, verified primary** | Kodak publication H-387, *KODAK Digital LAD Test Image: User's Guide and Digital Recorder Calibration and Aims* (December 2011) | Fetched in full (5 pages). Table VII and the sentence on Status M and printing density are quoted verbatim in §6 |
| **A, verified primary** | US 5,982,957 (Eastman Kodak; DeCaro and Shafer, 1999) and US 5,500,316 (Eastman Kodak; Bogdanowicz and DuMont, 1996) | Full text fetched from Google Patents. Background statements quoted verbatim in §6 and used only as the design rule (mechanism) |
| **B, secondary technical** | Phil Green, *Bringing one of the oldest international standards into the 21st century: ISO 5 densitometry*, London College of Communication, 2008 | A conference presentation. Reliable on the direction of ISO 5's revision; no substitute for ISO 5-3 itself |
| **B, reference literature** | General statements on the Callier effect in dye versus silver images | Consistent across sources and corroborated by a peer-reviewed statement that chromogenic film is non-scattering |

**ISO 5-3:2009 itself was not obtained.** It is a paid ISO standard. Its 1995
edition is public through the US adoption ANSI/ISO 5-3-1995 (ANSI/NAPM
IT2.18-1996, law.resource.org). In a numerical comparison of that document's
Tables 3 and 4 with the repository's Status A and Status M transcriptions,
every explicitly tabulated log-product entry matches (35 for Status A and 42
for Status M). The stored linear values also agree with those entries within
their six-decimal rounding (largest error below 5e-7).

That comparison does NOT cover several points, stated once here and relied on
below: whether the 2009 edition changed any value; the tails beyond the
explicit rows, which the tables define by a slope while the JSONs carry them
by extrapolation or by zero; and interpolation between rows. Every statement
below attributed to the TEXT of ISO 5-3 comes at second hand.

---

## 1. What a density metric is

A density is not a property of a sample alone. It is the sample's spectral
transmittance weighted by a defined spectral response and integrated:

```
D = −log₁₀ ( Σ_λ Π_λ · T_λ  /  Σ_λ Π_λ )
```

where `Π_λ` is the **spectral product**: the product of the instrument's
influx spectrum and its receiver sensitivity. Changing `Π` changes the number
even though the film has not changed. The named "statuses" are standardised
choices of `Π`, each shaped to maximise sensitivity to a particular class of
colorant.

For this reason, the metrics below cannot convert into one another exactly.
Every density figure in this project must therefore travel with the name of
its metric.

---

## 2. Status M and Status A (tables verified against the 1995 edition; 2009 text not obtained)

ISO 5-3, *Photography and graphic technology – Density measurements – Part 3:
Spectral conditions* (ISO 5-3:2009), defines both metrics.

- **Status M** is the metric for colour materials **intended for printing**,
  namely camera negatives. The C-41 datasheets publish in it, and Z-131
  specifies process control in it. It is this project's C-41 target.
- **Status A** is the metric for material **intended for direct viewing**,
  namely reversal film and prints. This project uses it in two places:
  inverting the RA-4 paper characteristic curves, and closing the reversal
  builds against their sheets' characteristic curves (PROJECT.md register
  #19). Kodak also quotes its LAD aim for print film in Status A. The reversal
  closure is the first place where the transcription's SHAPE bears on a
  result. Comparison against the 1995 edition verifies the explicit table
  entries, leaving the tails and the 2009 edition unverified (§7).

The distinction is one of intended use, and it also decides whether a film
carries an orange mask.

---

## 3. SMPTE RP 180: printing density (tier A, fetched in full)

SMPTE approved RP 180-1999 on 23 April 1999 as a revision of RP 180-1994. The
copy on `pub.smpte.org` carries the stamp **ARCHIVED DECEMBER 12, 2006**.

**What it defines.** Printing density is "the density of the negative as 'seen'
by the printer and print material". The scope clause reads: "This practice
defines the spectral conditions defining the printing density gammas of
motion-picture color negative and intermediate materials."

**What it says about Status M.** The introduction is unusually direct:

> "The ISO has defined status M density for the evaluation of color photographic
> materials intended for printing. Status M density measurements are widely and
> satisfactorily used in process control in motion-picture, amateur color
> negative, and reversal printing originals. However, given the large number of
> films in use, status M densities can only approximate printing densities for
> most materials."

and the scope adds that RP 180 "is not intended as a replacement for the status M
density spectral conditions given in ANSI/ISO 5-3".

**What it does not claim.** RP 180 is explicit that an exact printing-density
measure is unattainable: "Ideally, a measure of printing density would exactly
duplicate these properties. This is not possible in practice owing to the large
variety of printers and materials that exist. The practical goal in specifying a
printing density measure is to require that the printing density measurement
correctly specifies the printing **gammas** of typical motion-picture color
negative and intermediate materials." The metric is therefore designed to get
**contrast** right, and is not a claim about absolute colour.

**Structure of the table.** The standard tabulates responsivities from 360 to
740 nm at 10 nm intervals, "arbitrarily normalized to have unit response at
the peak sensitivity", with peaks at **R 670 nm, G 530 nm and B 430 nm**. In
use, zeroing the densitometer to a 100 % transmitting reference or to the
film's own D-min renormalises the table.

**Stated applications**, all three relevant here: calibrating film samples that
in turn calibrate film scanners; deriving "a transformation matrix to transform
status M density measurements to printing density"; and serving "as an aim point
for designing the spectral responses of film scanners".

### Verification of the repository's copy

The repository's RP 180 table records its provenance as transcribed from
RP 180 and extracted from an inline table in an unpublished printing-density
engine. Its provenance field also notes the check reported in full here.

Every one of the 37 wavelengths the file carries matches the published table
**exactly**, with zero mismatches across all three channels. The standard
additionally tabulates 370 nm and 740 nm, which the repository file omits;
both rows are zero in all three channels. The 740 nm omission has no effect,
since 730 nm is already zero in every channel.

Omitting 370 nm affects the out-of-grid integral check. The ADX16 build
resamples the table linearly onto a 1 nm grid to measure the share of each
channel's integral lying outside the engine grid. Without the zero row, that
resampling reads 0.0026 at 370 nm (between 0 at 360 nm and 0.0052 at 380 nm),
where the complete table has 0. Under that 1 nm sample-sum convention, the
omission inflates the blue integral by 0.061 %. The blue share below 400 nm
reads 3.461 % against 3.401 % from the complete table, and below the engine's
402 nm grid floor it reads 4.316 % against 4.258 % (*measured here*,
2026-09-09). Because the ADX16 build prints that share to three decimals in
percent, the omission IS visible at the build's own reporting precision, by
about 0.06 percentage points. It does not change the normalised in-grid RP 180
observer, since 370 nm lies below the grid, and it does not touch APD.

Quote the integration convention with any sub-400 nm percentage. The recorded
peak wavelengths of 670, 530 and 430 nm are correct.

---

## 4. SMPTE ST 2065-2: Academy Printing Density (tier A, fetched)

`academy-printing-density-and-the-adx-unbuild.md` records the derivation of the
APD responsivities, the ADX10 encoding, the original Academy specification
S-2008-002 with its Status M to APD matrices, and the Academy's ADX-to-ACES
transform. `aces-system-and-encodings.md` records the surrounding ACES system.

APD is the live standard in this family. It is a **different metric from
RP 180**, and the two must not be conflated.

- APD's responsivities are "based on the spectral sensitivities of contemporary
  motion picture print films such as those of the Kodak Vision family, of the
  Fujifilm Eterna family, and of Fujifilm F-CP", measured against a reference
  device defined as "the spectral power distribution of a Bell & Howell Model C
  printer lamp house with dichroic filters and the spectral transmittance of an
  Eastman Kodak Wratten Filter No. 2B".
- The standard tabulates APD from 360 to 730 nm at **2 nm** intervals, against
  RP 180's 10 nm, and tabulates the influx spectrum separately.
- It specifies density in the **diffuse** transmission geometry of ISO 5-2.
- Its bibliography cites RP 180 as archived.

ST 2065-2 carries its own warning about conversion, in note 3: "Conversions
between other density metric values (i.e. ISO Status M density, scanner density,
etc.) and APD values are possible…. Each type transformation will likely be
imperfect and care should be taken… to appropriately minimize the associated
residual errors."

The ECN-2 route lands on APD. The ADX16 table integrates the APD
responsivities of ST 2065-2:2012 (Tables A.1 and B.1, numerically identical to
the 2020 companion files, §7) and encodes the result under ST 2065-3 (§4b).
That build reads the RP 180 table only for the APD-versus-RP 180 comparison it
prints. The unpublished ECN-2 trace budget also carries RP 180 as a named
comparison beside its output space, the cube's own mask-relative APD. The
systematics register distinguishes the two responsivity sets by their
sub-400 nm blue content.

### 4a. Cineon printing density and ADX (tier A)

Plutino (2024) reviews the Cineon and Academy Density Exchange encodings as used
by contemporary scanners, and supplies several figures this project relies on
without a citation.

**Cineon printing density is not the same thing as RP 180.** Cineon printing
densities were "defined by the spectral sensitivities of the 5384 film print,
the spectral radiance of a printer (Bell & Howell Model C with a Wratten 2B UV
filter), and the 5248 negative film base density". Plutino's criticism is
pointed: "Cineon Printing Densities are based on film stocks that are no longer
manufactured, and the corresponding spectral sensitivities were never fully
specified."

RP 180, by contrast, publishes an explicit responsivity table and is
reproducible from the standard alone, which is what this project uses.
The Academy's own specification confirms the gap. S-2008-002 v1.1 contrasts APD
with RP 180 and with "the unpublished spectral responsivities that were the
basis of Eastman Kodak Cineon Printing Density (CPD)". Plutino takes the
statement that they "were never fully specified" from Patterson's draft
*Understanding Cineon* (2001).

RP 180 never names Cineon, but its introduction states the need it serves:
"definition of the metric used in computer data files for electronic
post-production of film". That purpose makes RP 180 look like the missing Cineon
table. The numbers do not support the reading.

**Model calculation 4a** (scratch script, 2026-12-31) builds printing density
from the sensitivities of a print film and the ST 2065-2 influx, which is the
same Model C lamp and Wratten 2B that Plutino names. The film sensitivities come
from a third-party digitisation. The film dyes are the Vision3 family. As a
control, VISION 2383 built this way reproduces APD to 0.001 D. Taking print film
5384 as the target:

| Metric | Colours after the greys are aligned, mean / max | Slope of the greys, R / G / B, relative |
|---|---|---|
| Status M | 0.006 / 0.033 D | 1.031 / 0.983 / 0.986 |
| APD | 0.008 / 0.039 D | 0.987 / 0.979 / 1.034 |
| RP 180 | 0.016 / 0.055 D | 0.979 / 0.967 / 1.054 |

RP 180 is the poorest substitute of the three. Its blue peak lies at 430 nm and
its green peak at 530 nm, where 5384 under this lamp peaks at 462 and 554 nm.

A second check uses a published quantity. Patterson prints a matrix from
Status M to the printing density of the Cineon file system, with the diagonal
1.020 / 0.893 / 0.971. The 5384 calculation gives 1.015 / 0.938 / 0.974, an RMS
difference of 0.023 D over the test colours. APD differs from the matrix by
0.046 D and RP 180 by 0.057 D, and both raise green where Kodak's matrix lowers
it. The agreement supports 5384 as the basis that Plutino reports. It does not
recover Kodak's responsivities. Patterson himself was unsure whether the Cineon
system applied the matrix.

Density data computed with RP 180 is therefore RP 180 density, and the name
"Cineon printing density" does not describe it.

PROJECT.md's glossary draws this distinction: the label "Cineon printing
density" denotes a metric defined by discontinued stocks, distinct from the
RP 180 table this repository holds. Here the RP 180 values serve as a
comparison reference beside the live Academy Printing Density target. Plutino's
criticism attaches to the Cineon definition and not to the RP 180 table.

**The Cineon encoding constants** appear in no shipped route (the
Cineon-container route is unpublished, and the live ECN-2 delivery is ADX16,
§4b). They are recorded here because the project's discussion of third-party
linearisers refers to the Cineon Film Log container:

- 10-bit log encoding over [0, 1023], one code value being **0.002 OD**.
- Reference black at code **95** and diffuse white at code **685**.
- An offset of 2.048 corresponding to roughly **3.72 log exposure**, about
  12.4 stops, for a film of gamma 0.55.

The 685/1023 diffuse-white placement is the standard Cineon convention, sourced
to Plutino (2024); it is the reference point any Cineon-container comparison
(PROJECT.md's NamiColor discussion) implies.

**APD's applicability**, from the same review: "APD are based on the spectral
sensitivities of contemporary motion picture film prints, so when working with
films from the early cinema or non-modern films, the tone reproduction may
present artifacts and errors… because the ADX system has been developed for film
production, not archiving." Scanner light sources "have been selected to have an
emission matching perfectly the APD curves, thus not being suitable for the
digitization of all the historical cinematographic materials."

**Scope of that caveat here.** Every stock on this project's APD route is a
Vision3 camera negative modelled from its current H-1 datasheet edition – the
class of material for which APD was designed. Kodak states that its
remjet-free AHU construction of the same four types does not alter
sensitometric performance. The historical-material concern therefore applies
less directly to the modelled fleet than to archival digitisation of early or
discontinued material.

What remains is the stock-specific conversion error that ST 2065-2's Note 3
states for every product (§4), which this scope statement does not remove.
Plutino's recommendation for archival cases, 16-bit linear digitisation
followed by post-processing, is not a recommendation against this project's
approach.

### 4b. SMPTE ST 2065-3: the ADX encoding (tier A, fetched)

ST 2065-3:2020, *Academy Density Exchange Encoding*, is the container the ECN-2
cube delivers into. Its Equation 1 encodes each channel as

```
ADX16 = k × (APD − APD_Dmin) × 8000 + 1520,    k = (1.00, 0.92, 0.95) for R, G, B
```

clipped to 16 bits, where `APD_Dmin` is "the measured Dmin of the sample".

Two points bear on the modelling.

- The subtraction acts on INTEGRATED printing densities – the same operation
  the roll anchor performs in linear light (see `reading-datasheet-charts.md`
  §4). The ADX16 engine therefore forms exactly `APD(mask + dye) − APD(mask)`
  from the traced Vision3 Minimum Density curve, with no spectral subtraction.
- The per-channel factors `k` are the standard's own, checked verbatim against
  the SMPTE text; they are not a project-fitted trim.

---

## 5. Measurement geometry and the negligible-scattering assumption (tier B)

Transmission density depends on illumination collimation. In a scattering
sample, collimated light yields a higher density than diffuse light; their
ratio is the Callier coefficient. This matters to this project because the
datasheets publish **diffuse** spectral density, whereas a camera scan
illuminates the film with a comparatively directional source.

For correctly processed chromogenic film, the model assumes scattering effects
are small enough for its transmission calculation. Reference literature
(tier B) gives the reason: the Callier effect appears chiefly in silver
images. In processed colour film, bleaching and fixing remove the silver and
leave dye clouds that scatter little. Diffuse and specular densities are
therefore expected to be close, with the Callier coefficient near unity.
Chatterjee et al. (2023) adopt the same position: chromogenic film "is a
non-scattering material; hence, the Beer–Lambert law is deemed to be valid".

No check tests that assumption for the apparatus and density range used here;
setting a bound would require matched reference-densitometer and apparatus
readings of the same patches across the actual corridor.

Three limits on that expectation are worth recording.

- It is specific to **chromogenic** material. Early film colours – tinted,
  toned or dye-transfer images – show a documented chromatic Callier effect,
  and none of those fall within this project's scope.
- It concerns the **dye image**. Retained silver from an incomplete bleach or
  fix reintroduces scattering. On its control strip, Z-131 detects retained
  silver by plotting D-max blue minus the yellow patch's blue (Table 5-1,
  control limit +0.12), while its D-min plot monitors base and fog only.
- Chatterjee et al. state non-scattering as a modelling ASSUMPTION they adopt
  (their §2.2), and their paper is support for Beer–Lambert spectral addition
  in chromogenic film. It is not a measurement that this scanner's geometry
  and every datasheet's geometry read the same density.

This project's position is therefore an assumption, stated as one: the model
assumes negligible scattering and geometry differences for correctly processed
chromogenic film, and no apparatus-specific measurement closes that
assumption. PROJECT.md does not record it.

---

## 6. Contrast matching and the neutral print-down (tier A; model calculations labelled)

This section records why printing down a colour negative at fixed filtration
can change its colour, and how the three metrics of this note apply.
PROJECT.md ("Darkroom controls") is authoritative on what the pipeline does
about it.

### The design rule

A colour negative is designed for its print medium. Kodak's patent literature
states the rule directly (tier A, full text read; used as mechanism only):

> Transparent negative film is generally designed to be optically printed onto
> photographic paper, such that the density versus log exposure curves of the
> cyan, magenta and yellow film dyes as "seen" by the paper are essentially
> parallel curves so as to maintain neutral tone scales under different film
> scene exposure conditions.
>
> – US 5,982,957 (Eastman Kodak; DeCaro and Shafer, 1999)

> This ensures that objects having neutral tone in the original scene are
> recorded with neutral tone on the negative film and on optical prints made
> thereof, regardless of the exposure level. Mis-matched contrasts in the color
> records of a negative film would result in the production of images in a
> positive print which do not faithfully reproduce the colors of the original
> scene.
>
> – US 5,500,316 (Eastman Kodak; Bogdanowicz and DuMont, 1996)

Two consequences follow. The curves that must be parallel are the curves the
paper sees – printing densities – because an enlarger's exposure change acts
equally on all three paper layers. A negative whose records depart from
parallel in that metric cannot hold a neutral print at every exposure level
with one filtration. A print-down restores the lightness of an overexposed
frame while leaving a cast that changes with the exposure level. The usual
name for that departure is crossover; this note uses the term as vocabulary,
having consulted no source that defines it (§7).

### Why the published Status M curves need not be parallel

Status M only approximates printing density (§3). Kodak H-387 (2011, tier A,
fetched in full) states the size of the difference as a property of each film:
"The relationship between Status M and printing density changes from film to
film." Its Table VII (Summary of Digital Recording LAD Aims) gives one set of
numbers for two films. On KODAK VISION Color Intermediate Film 5/2242 and KODAK VISION3
Digital Intermediate Film 5/2254, a digital LAD patch that is exactly equal in
printing density reads unequal in Status M above D-min:

| Mode | Printing density R/G/B | Status M above D-min R/G/B | Ratio R/G/B |
|---|---|---|---|
| Negative mode | 0.890 / 0.890 / 0.890 | 0.828 / 0.860 / 0.943 | 0.930 / 0.966 / 1.060 |
| Interpositive mode | 1.040 / 1.040 / 1.040 | 0.967 / 1.005 / 1.102 | 0.930 / 0.966 / 1.060 |

The ratio is the same at both levels. On those films, a neutral scale parallel
in printing density therefore rises about 10 % faster in Status M blue than in
green (1.060 / 0.966 = 1.097) and about 4 % slower in red (0.930 / 0.966 =
0.963). These are intermediate films, and the ratios belong to them; they show
the direction and the order of size, nothing more.

The C-41 sheets of this project show the same direction on the Kodak stocks.
**Model calculation 6a** (measured 2026-09-30): for each sheet's neutral
series, a least-squares line gives the per-channel Status M slope dD/dlog H
over the sheet exposures whose balanced green density k lies in 0.10–0.34. The series is the image-dye
Status M of the three characteristic-curve records solved together through the
spectral base, from the datasheet traces. Ratios B/G and R/G:

| Stock | B/G | R/G | Stock | B/G | R/G |
|---|---|---|---|---|---|
| Portra 400 | 1.127 | 0.942 | Fujifilm 400 | 0.963 | 0.885 |
| Portra 160 | 1.083 | 0.962 | Fujifilm 200 | 0.994 | 0.843 |
| Portra 800 | 1.104 | 0.950 | Fujicolor 100 | 1.023 | 1.032 |
| Ektar 100 | 1.135 | 1.000 | Superia Premium 400 | 1.076 | 0.981 |
| Gold 200 | 1.084 | 0.944 | Pro 400H | 0.925 | 1.064 |
| Ultramax 400 | 1.086 | 0.935 | | | |
| Pro Image 100 | 1.172 | 0.936 | | | |

Unequal Status M slopes on a published neutral series are therefore expected
on a film designed to print neutral; by themselves, they give no evidence of
crossover.

### What the print model's paper sees

**Model calculation 6b** (measured 2026-09-30) evaluates the raw log exposure of each paper layer
before the grey-axis lock (`PrintEmulationEngine.paper_logE_raw`, the engine's
single exposure computation) along the same series and along the input
diagonal k·(1, 1, 1) over the same band. Each stock pairs with its paper:
Kodak stocks on Endura Premier under the 3200 K kernel, and Fujifilm stocks on
Crystal Archive DP II, the tone paper of the minilab route, under the 473/532/685 nm
laser kernel. Least-squares lines give the
slopes along the series against sheet log H, and along the diagonal against
Status M density. Ratios of the layer slopes (red, green and blue paper
layers):

| Stock | Along the series B/G | R/G | Along the diagonal B/G | R/G |
|---|---|---|---|---|
| Portra 400 | 1.027 | 0.993 | 0.919 | 1.063 |
| Portra 160 | 0.991 | 1.023 | 0.919 | 1.070 |
| Portra 800 | 1.006 | 0.987 | 0.920 | 1.048 |
| Ektar 100 | 1.034 | 1.059 | 0.920 | 1.066 |
| Gold 200 | 0.985 | 0.980 | 0.915 | 1.046 |
| Ultramax 400 | 0.990 | 0.964 | 0.920 | 1.041 |
| Pro Image 100 | 1.073 | 0.991 | 0.927 | 1.070 |
| Fujifilm 400 | 0.805 | 1.282 | 0.838 | 1.462 |
| Fujifilm 200 | 0.834 | 1.213 | 0.838 | 1.460 |
| Fujicolor 100 | 0.950 | 1.239 | 0.929 | 1.198 |
| Superia Premium 400 | 1.016 | 1.201 | 0.954 | 1.236 |
| Pro 400H | 0.861 | 1.345 | 0.926 | 1.255 |

On the seven Endura Premier pairs, the model's paper sees each sheet's neutral
series as close to parallel (B/G 0.985–1.073, R/G 0.964–1.059). Equal Status M
steps along the diagonal reach the paper as unequal exposure changes (B/G
0.915–0.927, R/G 1.041–1.070). In this model, an enlarger-like print-down –
one equal exposure change in all three paper layers – therefore moves a
sheet-matching negative approximately along its own neutral series, whereas an
equal Status M offset moves it off the series. The result agrees with the
design rule. It remains a closure inside the model (sheet traces, fitted dyes
and paper kernel), with no measured print.

On the five DP II pairs, the model's paper does not see the series as
parallel: R/G is 1.201–1.345 along the series and 1.198–1.462 along the
diagonal. The kernel's red line at 685 nm is inferred, inside a
650–688 nm bracket with no objective measure (`frontier-laser-exposure.md`),
and the red ratio carries that choice. The minilab route takes only the lightness of
the greys from this print. The Fujifilm result remains open (§7).

### What the pipeline does with it

The print cubes render the input diagonal neutral. Each Status M cube places
its sheet's neutral series on that diagonal at k = 0.22 only; away from
mid-grey, the series prints with the sheet's small baseline casts. Print
Adjustment's `Gain` moves an image along the diagonal. With its Locus Stock
set, it moves the image along the stock's series, which model calculation 6b
identifies as the closer analogue of an enlarger print-down on the Endura
Premier pairs. PROJECT.md holds the authoritative figures. On Portra 400,
for example, printing down two true stops of overexposure on the sheet's own
series gives mean/max ΔE2000 of 5.49/9.43 along the diagonal and 0.05/0.12
along the series (from the Print Adjustment DCTL build's self-report against
the correctly exposed render through the shipped Display P3 print cube).

A scan inversion meets the same limit in its own metric. An equal offset in a
scanner's density is a neutral print-down only if the scanner sees the
negative's records as parallel, and Status M says little about that:

> If the peaks of the Status-M response and the electronic scanning device are
> not similar, then the contrast "as seen by" the scanning device will not be
> properly reflected by the Status-M measurement.
>
> – US 5,500,316

---

## 7. Open questions and material not found

- **ISO 5-3:2009 was not obtained**, as it is a paid standard. Entry-by-entry
  comparison with the public 1995 edition verifies the repository's Status M
  and Status A tables (§0). What remains open is whether the 2009 revision
  changed a value, along with the treatment of the tails: the standard defines
  them by slope, whereas the JSONs carry them by extrapolation (Status A) or
  as zero beyond the last row (Status M). Neither check is a blanket
  verification of the runtime observers, and the table check narrows the
  reversal neutral-colour discrepancy (PROJECT.md register #19) while leaving
  it open.
- The X-Rite Status M white paper cited in search results resolves to a
  navigation page carrying no technical content.
- The project's APD table comes from the 2012 edition. Cell-by-cell comparison
  with the 2020 edition's companion files (`st2065-2a-2020.csv`,
  responsivities; `st2065-2b-2020.csv`, influx) across all 186 wavelengths
  each found zero unequal cells and a maximum absolute difference of 0.0. The
  two editions carry the same numeric table, so no coefficient change follows.
- RP 180's own bibliography cites Evans, Hanson and Brewer, *Principles of Color
  Photography* (1953), pp. 191 and 423, and Hunt, *The Reproduction of Colour*
  (1975), p. 237, as the sources of its approach. This note consulted neither
  book, nor any source that defines crossover or states a tolerance for it
  (§6).
- **No printing-density curves of the current C-41 stocks were found.** The
  sheets publish Status M only. Whether a current stock's records are parallel
  as its paper sees them therefore comes from the design rule (§6) and from
  the print model, with no published curve to read.
- **The DP II pairs are not parallel in the print model** (§6, model
  calculation 6b: R/G 1.201–1.345 along the series). Whether that reflects the
  Fujifilm sheets, the dye fit or the 685 nm red line of the rendering kernel
  is open; no measured Frontier print exists to decide it.
- **No measured print-down of a real negative exists for this pipeline.**
  Model calculation 6b is a closure inside the model; printing a bracketed
  grey card optically, or reading it in printing density, would test it.

---

## Sources

- SMPTE RP 180-1999, *Spectral Conditions Defining Printing Density in Motion-Picture Negative and Intermediate Films* – https://pub.smpte.org/pub/rp180/rp0180-1999_stable2006.pdf (tier A, fetched in full including table 1)
- SMPTE ST 2065-2:2012, *Academy Printing Density (APD) – Spectral Responsivities, Reference Measurement Device and Spectral Calculation* – https://pub.smpte.org/doc/st2065-2/20120312-pub/st2065-2-2012.pdf (tier A, fetched in full)
- SMPTE ST 2065-3:2020, *Academy Density Exchange Encoding (ADX) – Encoding Academy Printing Density (APD) Values* – pub.smpte.org (tier A, fetched; Equation 1 and the D-min definition quoted in §4b and in `reading-datasheet-charts.md`)
- ISO 5-3:2009, *Photography and graphic technology – Density measurements – Part 3: Spectral conditions* – https://www.iso.org/standard/52915.html (NOT obtained, paid standard)
- ANSI/ISO 5-3-1995, ANSI/NAPM IT2.18-1996, *Photography – Density measurements – Part 3: Spectral conditions* – https://law.resource.org/pub/us/cfr/ibr/001/aimm.it2.18.1996.pdf (tier A, public US adoption of the 1995 edition; Tables 3 and 4, printed pp. 7–8, compared numerically with `data/standards/`)
- SMPTE ST 2065-2:2020 companion files `st2065-2a-2020.csv` and `st2065-2b-2020.csv` – https://pub.smpte.org/pub/st2065-2/st2065-2-2020.zip (tier A, fetched; compared cell by cell with the 2012 transcription)
- ISO 5-2:2001, diffuse transmission density, cited by ST 2065-2 (NOT obtained)
- Phil Green, *ISO 5 densitometry*, London College of Communication, 2008 – http://www.rps-isg.org/DF2008/ISO5Densitometry.pdf (tier B, fetched)
- Chatterjee, Trumpy and Ruedel, "Digital Unfading of Chromogenic Film Informed by Its Spectral Densities", *Heritage* 6(4):3418–3428, 2023 – https://doi.org/10.3390/heritage6040181 (tier A, fetched; see `dye-sets-across-the-three-processes.md`)
- A. Plutino, "Color systems for motion picture film digitization: a critical review", *Color Research and Application* 49(6):609–617, 2024 – https://doi.org/10.1002/col.22946 (tier A, obtained and read in full)
- A.M.P.A.S. Specification S-2008-002 v1.1, 18 November 2010 – ampas/aces-dev v1.0.3, documents/LaTeX/TB-2014-005 (tier A, fetched; the sentence on the unpublished Cineon responsivities quoted in §4a)
- R. Patterson, *Understanding Cineon*, first draft, 2 October 2001 – http://www.digital-intermediate.co.uk/film/pdf/Cineon.pdf, Internet Archive copy (tier B, fetched; the Status M matrices used in §4a)
- Kodak publication Z-131, for the Status M process-control specification – see `process-chemistry-c41-ecn2-e6.md`
- Kodak publication H-387, *KODAK Digital LAD Test Image: User's Guide and Digital Recorder Calibration and Aims*, December 2011 – https://www.kodak.com/content/products-brochures/Film/Users-Guide-and-Digital-Recorder-Calibration-and-Aims-H-387.pdf (tier A, fetched in full; Table VII and the Status M sentence quoted in §6)
- US 5,982,957, "Scanner illumination", Eastman Kodak (DeCaro, Shafer), published 1999-11-09 – https://patents.google.com/patent/US5982957A/en (tier A, full text fetched; background statement quoted in §6)
- US 5,500,316, "Color negative film with contrast adjusted for electronic scanning", Eastman Kodak (Bogdanowicz, DuMont), published 1996-03-19 – https://patents.google.com/patent/US5500316A/en (tier A, full text fetched; background statements quoted in §6)

Primary verification references: [ANSI adoption of ISO 5-3:1995, Tables 3-4](https://law.resource.org/pub/us/cfr/ibr/001/aimm.it2.18.1996.pdf); [official ST 2065-2:2020 companion archive](https://pub.smpte.org/pub/st2065-2/st2065-2-2020.zip). The 1995 explicit Status A/M entries and all held APD/influx coefficients were compared on 2026-09-09.
