# Scanning resolution for film: what the datasheets support, and what remains to be measured

Collected 2026-09-12. This note asks how densely a film frame must be sampled
for the scan to hold what the film recorded, and how far the manufacturer's
published image-structure data can settle that figure. It covers the sixteen
stocks whose modulation transfer function (MTF) charts have been traced into
the repository, across the three processes this repository models.

The answer has two parts. The traced MTF yields comparison frequencies per
stock and, under a stated optical framing, a set of sampling scenarios to
test. The datasheets support those scenarios only up to the frequency where
the manufacturer stops plotting. In the strict sense, a required density is
one that guarantees a stated loss under stated conditions; it needs acceptance
criteria and same-frame measurements of film and scanner that the sheets do
not carry. The protocol for those measurements appears in §7, and the work is
on hold.

**Headline finding: the datasheet MTF supports comparison between stocks and
the choice of scan test settings; it does not, on its own, establish a
required scanning resolution for any stock.**

Two subsidiary findings shape everything below.

- First, the question splits into two that the sheets measure with different
  instruments and that rank stocks differently: the density needed to capture
  the *scene-detail response* the MTF characterises, and the density where the
  scan stops aliasing the *grain structure*. For grain, the sheets publish
  amplitude figures and no bandwidth.
- Second, the Kodak charts in hand end between 75 and 82 cycles/mm. On the
  Portra, Ektar and the three faster Vision3 sheets, the sharpest records
  still hold 34 to 47 % response there. The film curve is therefore unknown
  beyond a frequency that a 22 megapixel full-RGB capture of a 135 frame
  already places at Nyquist.

---

## 0. Provenance and confidence

| Tier | Source | Status |
|---|---|---|
| **A, verified primary** | Kodak Alaris datasheets E-4051, E-4050, E-4040, E-4046 (January 2025 revisions: Portra 160, 400, 800, Ektar 100); E-4000 rev. 8-18 (Ektachrome E100); Kodak H-1-5203, -5213, -5207, -5219 (Vision3 50D, 200T, 250D, 500T); Fujifilm AF3-176E (Pro 400H), 013AR0317A (Fujicolor 100), 013AR0324A (Superia Premium 400), AF3-0217E (Superia X-Tra 400), AF3-202E (Velvia 100), AF3-0221E2 (Velvia 50), AF3-036E (Provia 100F) | Held locally (DATASHEETS.md carries codes and editions); MTF charts traced in full by the film MTF digitiser (unpublished), every trace replotted onto the ink and scored; Print Grain Index, RMS granularity and resolving-power figures read from the sheet text |
| **A, primary standard, preview pages only** | ISO 6328:2000, *Photography – Photographic materials – Determination of ISO resolving power* | Public preview pages fetched and read: definitions, contrast-ratio rule, tribar criterion, exposure and focus maxima. Procedure clauses and tables not in the preview |
| **A, primary standard, catalogue only** | ANSI PH2.39-1977 (R1986), *Photographic Modulation Transfer Function* | Not fetched; the sinusoidal target, the nominal 60 % aerial modulation and the adjacency caveat are taken from a catalogue summary and from Kodak H-845, which cites the standard |
| **A, peer-reviewed, abstract only** | R. C. Jones, "Information Capacity of Photographic Films", *JOSA* 51(11):1159–1171, 1961 | Abstract read: capacity from the sine-wave response and the Wiener spectrum of granularity, 0.45 to 2.85 Mbit per cm² for four black-and-white films |
| **A, peer-reviewed, abstract only** | G. C. Farnell, "Colour Negative Granularity: A Simple Theoretical Approach", *J. Photogr. Sci.* 40(3):79–82, 1992; "Estimating the Size and Profile of Diffuse Dye Clouds in Colour Negative Film", *J. Photogr. Sci.* 44(4), 1996 | Abstracts read: granularity against density and coupler starvation; dye-cloud size derived jointly from MTF and noise power spectrum |
| **A, conference paper, full text read** | S. Triantaphillidou, R. E. Jacobson, R. Fagard-Jenkin, "An Evaluation of MTF Determination Methods for 35mm Film Scanners", IS&T PICS 1999 | Open-access PDF read in full: sine-chart, film-grain-noise and slanted-edge methods on one scanner; Kodak T-Max P3200 (black-and-white) grain treated as flat noise power to 40 to 50 cycles/mm |
| **A, conference paper, full text read** | J. C. Trinder, "Aerial Film Granularity and Its Influence on Visual Performance", ISPRS Congress, Hamburg, 1980 | Open-access PDF read in full: measured Wiener spectra of black-and-white aerial films, flat below about 100 lines/mm; Selwyn law verified; information capacity computed |
| **A, conference paper, full text read** | D. Williams and P. D. Burns, "Diagnostics for Digital Capture using MTF", IS&T PICS 2001 | Open-access PDF read: slanted-edge MTF signatures of aperture, defocus, sampling and processing in scanners |
| **B, federal guideline on ISO metrics** | FADGI, *Technical Guidelines* for cultural-heritage digitisation, 3rd edition, 2023 (full title in DATASHEETS.md) | Fetched; film tables and section 2.4 read: transmissive film sampling levels and their stated rationale; SFR50 and SFR10 acceptance criteria per ISO 12233 and ISO 16067-2; response at Nyquist listed in section 2.4.8 as informative and not a compliance metric |
| **B, manufacturer literature** | Kodak, *Print Grain Index*, E-58, 2000; Kodak, *The Essential Reference Guide for Filmmakers*, H-845 | E-58 read in full; H-845 image-structure pages 54 to 57 read: MTF method, adjacency effect, RMS granularity definition, resolving-power method |
| **B, peer-reviewed conservation study** | G. Weaver and Z. Long, "Chromogenic Characterization: A Study of Kodak Color Prints, 1942–2008", *Topics in Photographic Preservation* 13, 2009 | Dye-cloud section read: cloud formation and 1.25 to 4 µm diameters in Kodak papers; carries no negative-film sizes |
| **B, practitioner measurement** | E. M. Granger and K. N. Cupery, subjective quality factor, as documented by Imatest ("Acutance and SQF") and Bob Atkins; Imatest, "Information capacity, NPS, NEQ and SNRi" (measurement guidance only); Strolls with my Dog, "System MTF from Bayer Sensors" and "The Nikon Z7's Insane Sharpness" (2020); N. Koren, "Grain and sharpness in scans and enlarger prints" (2003); R. N. Clark, "Scanner Detail" (2000 to 2006) | Web pages read; the Z7 article also read in full from a supplied PDF |
| **C, practitioner test** | P. L. Andrews, "Grain aliasing", Photoscientia, 2000 | Read: microscope estimate of dye speckle and cluster size, aliasing tests at a 9.4 µm scanner pitch |
| **C, criticised testimony** | T. Vitale, *Film Grain, Resolution and Fundamental Film Particles*, v24, 2010 | Skimmed; criticised by manufacturers as containing many errors; used only as the contrast case for the practitioner figure of about 2800 ppi |
| **model calculation** | Every figure marked *computed here* | A calculation from the traced MTF records on the model state of 2026-09-12 by the expression stated beside it; no film was scanned or measured |

Every chart figure in this note comes from the traced file. Eye readings of
the same charts, made before the tracing, erred by 15 % and more at the 50 %
response point and reversed two rankings.

---

## 1. Two questions, and two rulings

**Scene information and grain structure are separate questions.** Different
instruments on different targets measure the MTF chart and the granularity
figure, and they rank the stocks differently. Ektar 100 ranks finer than
Portra 160 on grain (Print Grain Index 38 against 50 at 8 x 10 in from 135)
and softer on the green-record MTF50 (53.0 against 65.9 cycles/mm). Portra 800
ranks coarsest on grain among the Portras and sharpest on the blue-record
MTF50. One figure cannot carry both properties, so this note derives and
states the sampling scenarios for scene information (§4, §5) separately from
the treatment of grain (§6).

**The 1000:1 resolving power is excluded from the argument, as a declared
scope choice.** ISO 6328 defines contrast ratio as the ratio of bar to
surround luminance, "or the antilog of the density difference". A 1000:1
target therefore represents 3.0 D of contrast, or ten stops, and resolving it
needs only a few percent of modulation. Excluding that target limits every
claim below to detail of moderate contrast; nothing here claims to preserve
everything the film recorded at the highest contrasts. Contextual discussion
in §2.4 retains the 1.6:1 figure (0.2 D) without promoting it to a threshold.

---

## 2. What the sheets publish, and what each quantity means

### 2.1 Inventory

| Sheet | MTF chart | Grain figure | Resolving power, 1.6:1 / 1000:1 (lines/mm) |
|---|---|---|---|
| Portra 160, 400, 800, Ektar 100 (Kodak, 2025) | three labelled records, vector | Print Grain Index only | none |
| Gold 200, Ultramax 400, Pro Image 100 (Kodak) | none | Print Grain Index only | none |
| Fujifilm 200, 400 (2023) | none | none | none |
| Pro 400H, Fujicolor 100, Superia Premium 400, Superia X-Tra 400 (Fujifilm) | one unlabelled curve, vector | RMS granularity 4 (Fuji scale, stated non-comparable with reversal) | 50 / 125 (Fujicolor 100: 63 / 125) |
| Vision3 50D, 200T, 250D, 500T (Kodak) | three labelled records, bitmap | RMS granularity curves against density | none |
| Ektachrome E100 (Kodak Alaris) | three labelled records, vector | RMS 8 | none |
| Velvia 100 (Fujifilm) | one curve, vector | RMS 8 | 80 / 160 |
| Velvia 50 (Fujifilm) | one curve, bitmap | RMS 9 | 80 / 160 |
| Provia 100F (Fujifilm) | one curve, bitmap | RMS 8 | 60 / 140 |

Kodak's current still-film sheets carry no resolving-power figure, so the
sheets give no basis for the practitioner claim that one C-41 stock
"resolves the most". As §3 shows, the MTF charts support no single winner
either.

### 2.2 The MTF chart (tier A, method from H-845 and the ANSI catalogue)

Kodak states that its MTF values are "determined using a method similar to
that of ANSI Standard PH2.39-1977": a microdensitometer reads a sinusoidal
target of nominally 60 % aerial-image modulation. Kodak repeats the standard's
own caveat that photographic MTF values "are influenced by
development-adjacency effects and are not equivalent to the true optical
modulation-transfer curve of the emulsion layer". Response above 100 % on the
charts reflects that adjacency effect.

The Vision3 charts state Status M densitometry and the exposure illuminant,
while the still-film charts state exposure and process only. No sheet in hand
states the density at which its MTF was measured. The Fujifilm sheets plot one
curve without naming the record or weighting it represents.

### 2.3 The grain figures (tier A and B)

**Diffuse RMS granularity** is the standard deviation of density read through
a 48 µm aperture at a net diffuse density of 1.0 above base, times 1000
(H-845). Kodak E-58 adds that the 48 µm aperture "corresponds to about a 12X
magnification". It is an amplitude through one aperture and carries no
bandwidth.

**Print Grain Index** (Kodak E-58) derives from red, green and blue negative
granularity in three steps. The calculation carries those granularities
through a standard paper, printer MTF and magnification into print
granularity. It then combines the three into one visual granularity "based on
the spectral characteristics of the print material image dyes and the spectral
luminous efficiency curve for the human visual system". Finally, it maps the
result to a perceptual scale where two units are a 50 % JND, four units a 90 %
JND, and 25 the visual threshold. Print Grain Index is a luminance-weighted,
magnification-keyed noise figure. As the sheet notes, it cannot be converted
back to RMS granularity because the mathematics remain unpublished.

**Dye-cloud size** is not published on any sheet. The 1996 *J. Photogr. Sci.*
paper derives it jointly from MTF and noise power spectrum (abstract only).
Weaver and Long measure 1.25 to 4 µm in Kodak papers, yellow largest, and give
no negative-film sizes. Andrews estimates by microscope dye speckle under 3 µm
clustering to 6 to 9 µm at ISO 100 to 200 (tier C). No credible measured
dye-cloud size for a current colour negative was found.

### 2.4 Resolving power against MTF (tier A cross-check, descriptive only)

Each Fujifilm sheet's published 1.6:1 resolving power sits on its traced MTF
in the table below. A 1.6:1 target has an input Michelson modulation of 0.23.
The last column gives the illustrative arithmetic product 0.23 x MTF: the
resolving target uses bars while MTF describes sinusoidal response, and the
product applies neither sensitometric conversion nor a noise model.

| Sheet | 1.6:1 lines/mm | 1000:1 lines/mm | MTF at the 1.6:1 figure | 0.23 x MTF |
|---|---|---|---|---|
| Pro 400H | 50 | 125 | 53 % | 0.121 |
| Fujicolor 100 | 63 | 125 | 47 % | 0.108 |
| Superia Premium 400 | 50 | 125 | 58 % | 0.133 |
| Superia X-Tra 400 | 50 | 125 | 58 % | 0.133 |
| Velvia 100 | 80 | 160 | 31 % | 0.072 |
| Velvia 50 | 80 | 160 | beyond chart (33 % at 63) | below 0.076 |
| Provia 100F | 60 | 140 | 26 % | 0.060 |

The products span a factor of two and cannot establish a common detection
threshold, so they yield no 30 % comparison level. The table does show that
the 1000:1 figures of 125 to 160 lines/mm lie well beyond every chart end,
confirming film response past the chart at low modulation.

### 2.5 Subjective quality factor and information capacity (tier B and A)

Granger and Cupery's SQF integrates MTF against the eye's contrast sensitivity
over roughly 3 to 12 cycles per degree, validated against observer ratings of
prints. A difference of 5 represents about one JND. At 34 cm viewing, that
band spans 0.5 to 2 cycles/mm on the print, or 0.5 to 2 times the
magnification on the negative: 4 to 18 cycles/mm for an 8 x 10 in print from
135.

Jones (1961) computes film information capacity from the sine-wave response
and the Wiener spectrum of granularity. That calculation is the principled
fusion of sharpness and grain, and it needs a noise spectrum that no sheet in
hand publishes.

---

## 3. The traced MTF data

### 3.1 Method

The chart is log-log. The digitiser models each axis as log10(value) = a x
device + b, seeds it from the frame edges and printed end values, and refits
it by least squares over the drawn gridlines, assigning each gridline its
nearest decade value. The worst gridline residual tests the logarithmic scale:
0.001 decade on the Kodak vector sheets, 0.008 on the Fujifilm vector sheets,
and 0.01 on the bitmaps.

The digitiser evaluates cubic Bézier vector curves at 25 points per segment,
and marches bitmap curves column by column from the labelled end using dead
reckoning through crossings. Replotting every traced curve onto a 300 dpi
render yields an ink-hit score of 1.000 on all vector sheets and 0.956 to
1.000 on bitmaps. Each trace carries an audit record of the axis fits,
gridline residuals, label checks and record pairing; its arrays hold 24 points
per decade plus the two traced endpoints.

The traces record three facts found during tracing. Velvia 50 prints its 30 %
gridline about 0.04 decade low, so the fit excludes that gridline. The three
Vision3 50D records cross inside one line width around their 50 % point, so
the trace carries a crossing bracket of 35.3 to 39.3 cycles/mm for every
record. Finally, Velvia 100 and Pro 400H carry no axis numerals extractable as
text.

### 3.2 Per-stock figures (cycles/mm, *computed here* from the summary of each trace)

MTF50 and MTF30 are the frequencies where a traced record falls to 50 and 30 %
response. "beyond" means the record remains above that level where the
manufacturer stops plotting, with no extrapolation. Tables list records in the
order blue, green, red; the Fujifilm sheets carry one unlabelled curve. The
files also hold peak responses, MTF20 values and the response at every decade
frequency.

| Stock | Family | MTF50 B | MTF50 G | MTF50 R | MTF30 B | MTF30 G | MTF30 R | Chart end | End response B / G / R |
|---|---|---|---|---|---|---|---|---|---|
| Portra 160 | C-41 | 56.7 | 65.9 | 35.0 | beyond | beyond | 51.2 | 80 | 36 / 40 / 16 % |
| Portra 400 | C-41 | 72.4 | 60.5 | 39.6 | beyond | beyond | 58.9 | 80 | 46 / 39 / 21 % |
| Portra 800 | C-41 | 73.0 | 54.8 | 33.9 | beyond | beyond | 50.4 | 80 | 47 / 34 / 14 % |
| Ektar 100 | C-41 | 55.2 | 53.0 | 35.6 | beyond | 74.8 | 49.3 | 80 | 39 / 27 / 15 % |
| Vision3 50D | ECN-2 | 35.3 to 39.3 (bracket, all records) | | | 60.9 | 60.9 | 50.8 | 80 | 23 / 18 / 11 % |
| Vision3 200T | ECN-2 | 64.3 | 54.4 | 37.5 | beyond | beyond | 54.4 | 80 | 39 / 37 / 19 % |
| Vision3 250D | ECN-2 | 61.4 | 50.9 | 33.5 | beyond | beyond | 50.4 | 75 | 40 / 38 / 18 % |
| Vision3 500T | ECN-2 | 33.8 | 51.5 | 58.9 | 52.9 | beyond | beyond | 77 | 17 / 31 / 40 % |
| Ektachrome E100 | E-6 | 45.5 | 37.7 | 28.6 | 77.5 | 60.4 | 41.5 | 82 | 28 / 18 / 8 % |

**Two sheet types, kept apart.** The Fujifilm sheets publish one unlabelled
curve without stating which record it represents, whether it is a weighted
combination, or the measurement density (§2.2). A figure read from that curve
is a different quantity from a figure read from three labelled records, so
every table below places the Fujifilm sheets in their own group. Within the
Fujifilm group, figures are comparable with one another under the unconfirmed
assumption that Fujifilm plots the same quantity on every sheet. Comparing
figures across the two groups mixes two different published quantities, and no
ranking in this note crosses that boundary.

| Stock (one curve) | Family | MTF50 | MTF30 | Chart end | End response |
|---|---|---|---|---|---|
| Pro 400H | C-41 | 53.0 | 84.9 | 105 | 22 % |
| Fujicolor 100 | C-41 | 59.4 | 87.3 | 105 | 22 % |
| Superia Premium 400 | C-41 | 59.0 | 87.8 | 104 | 23 % |
| Superia X-Tra 400 | C-41 | 58.9 | 87.8 | 104 | 23 % |
| Velvia 100 | E-6 | 44.9 | 83.4 | 100 | 26 % |
| Velvia 50 | E-6 | 46.4 | beyond | 63 | 33 % |
| Provia 100F | E-6 | 40.0 | 54.6 | 62 | 26 % |

Three observations follow.

- On every three-record sheet with a resolved order, Vision3 500T excepted,
  the red record is the softest, trailing the sharpest record by 15 to 39
  cycles/mm at MTF50. On 500T the blue record is softest, and on Vision3 50D
  the order remains unresolved within the bracket.
- Portra 400 and Portra 800 lead the C-41 group on blue MTF50 and Portra 160
  leads on green; §4 gives the weighted figure.
- The Kodak charts stop between 75 and 82 cycles/mm. On the Portra, Ektar and
  the three faster Vision3 sheets, the sharpest records remain at 34 to 47 %
  there, placing their MTF30 beyond the measured support. On Vision3 50D and
  Ektachrome E100, every record falls below 30 % inside the chart.

---

## 4. Reading one figure from three records

A three-record chart yields three MTF50 values and a choice of which to quote.
Print practice combines the *curves* with luminance weights and reads the
figure from the combined curve. Kodak E-58 combines the three granularities
the same way through the luminous-efficiency curve, and digital practice
derives a system luminance MTF as a weighted sum of per-plane curves (Strolls
with my Dog). Averaging the three MTF50 values gives a different quantity and
is unused here.

This note applies the Rec. 709 luma coefficients – green 0.7152, red 0.2126,
blue 0.0722 – to the traced response curves on a common log-frequency grid.
They form an illustrative metric: film records are dye densities and not
display RGB, while a print-engine model would carry record gains, a defined
stimulus and the operating tone scale. Deriving a weight set through the print
engine remains an open item (§9).

*Computed here*, by the expression in §5.4, carrying the Vision3 50D bracket
through. Placing Print Grain Index at 8 x 10 in from 135 beside the weighted
figure shows the two properties side by side; the Fujifilm sheets give an RMS
scalar only.

Kodak sheets, three records combined:

| Stock | Family | Luminance MTF50 | Luminance MTF30 | Softest record MTF50 | Print Grain Index, 8 x 10 in |
|---|---|---|---|---|---|
| Portra 160 | C-41 | 58.6 | beyond | 35.0 | 50 |
| Portra 400 | C-41 | 56.1 | beyond | 39.6 | 59 |
| Portra 800 | C-41 | 51.7 | beyond | 33.9 | 70 |
| Ektar 100 | C-41 | 48.4 | 71.3 | 35.6 | 38 |
| Vision3 200T | ECN-2 | 51.5 | beyond | 37.5 | RMS curves |
| Vision3 250D | ECN-2 | 47.5 | beyond | 33.5 | RMS curves |
| Vision3 500T | ECN-2 | 52.0 | beyond | 33.8 | RMS curves |
| Vision3 50D | ECN-2 | 35.3 to 39.3 (bracket) | 58.8 | unresolved within bracket | RMS curves |
| Ektachrome E100 | E-6 | 35.8 | 56.9 | 28.6 | RMS 8 |

Fujifilm sheets, reading the single published curve as is (§3.2 precaution;
the "luminance" label does not apply, since no weighting occurs):

| Stock | Family | MTF50 of the published curve | MTF30 | RMS granularity |
|---|---|---|---|---|
| Fujicolor 100 | C-41 | 59.4 | 87.3 | 4 |
| Superia Premium 400, X-Tra 400 | C-41 | 58.9 | 87.8 | 4 |
| Pro 400H | C-41 | 53.0 | 84.9 | 4 |
| Velvia 100 | E-6 | 44.9 | 83.4 | 8 |
| Velvia 50 | E-6 | 46.0 | beyond | 9 |
| Provia 100F | E-6 | 40.0 | 55.3 | 8 |

Velvia 50's MTF50 and Provia 100F's MTF30 differ from §3.2 (46.4 and 54.6) by
under 1 cycle/mm: §3.2 quotes the stock record's summary, and this table and
§5 the scenario reading of the same traced curve.

On the luminance curve, Portra 160 leads the Kodak C-41 group, Portra 400 sits
within 3 cycles/mm of it, and Portra 800 trails by 7. Because the quantity
behind the Fujifilm C-41 figures of 53 to 59 is unstated, this ranking omits
them. The blue-record lead of Portra 400 and 800 enters the weighted figure at
7 %, and the metric reports the weighted order. This ranking describes the
luminance metric; without a noise spectrum, no sheet can turn it into a
ranking of scene-information capacity.

**Why a stock that leads on MTF50 can look softer in use.** Two published
quantities bear on perceived print sharpness, and this note carries both. The
SQF band for an 8 x 10 in print from 135 spans 4 to 18 cycles/mm on the
negative (§2.5). Across the sixteen sheets, the stored record responses in
that band run from 70 % (Ektachrome E100 red) to 121 % (Portra 800 green,
Velvia 50), *computed here* as each stored curve's minimum and maximum between
4 and 18 cycles/mm. A spread of responses above and below 100 % describes the
curves and demonstrates nothing about perceptual equivalence.

Grain differs a great deal: Print Grain Index at 8 x 10 in runs 38 for Ektar
100, 50 for Portra 160, 59 for Portra 400 and 70 for Portra 800, differences
of many 90 % JNDs. Portra 800's sharp blue record at 73 cycles/mm is real,
carries a small weight in the luminance metric, and lies above the SQF band of
that print.

These two facts match the practitioner observation that Portra 800 looks
softer in use. Still, they do not completely explain perceived sharpness,
which also depends on viewing conditions, detail colour and the whole imaging
chain. A screen view at 100 % specifies neither a physical magnification nor a
viewing distance, so this note makes no statement about which metric decides
there.

---

## 5. Sampling scenarios per stock

### 5.1 The optical framing

The figures below fix the scanning lens as lossless. Alongside the film, the
capture chain then holds two known functions: the pixel aperture – a sinc
passing 0.637 at the Nyquist frequency for a square pixel of 100 % fill – and
the sampling itself. This framing removes the scanner's own MTF from the
calculation so that the sheets stand on their own. It does not cap useful
sampling: with the same lens, denser sampling still raises pixel-aperture
response at a given frequency, reduces aliasing and improves filtered
reduction to a smaller delivered file.

The aperture term is sensor-specific. Slanted-edge measurements on a Nikon Z7
put its first null at 1.12 cycles per pixel, corresponding to an effective
aperture of 0.79 of the pixel area and 0.70 response at Nyquist; the author's
test set ranges from 65 to 80 % (Strolls with my Dog, 2020). The tables give
the 100 % fill value and, where relevant, the Z7 value beside it.

**Film MTF comparison level.** For a declared level X, the scenario sampling
density is 2 f_X, where f_X is the frequency at which the luminance curve (§4)
falls to X %. This places the chosen film-response frequency at Nyquist. It
serves as a comparison level on the film curve alone: under the 100 % fill
pixel model, the combined presampling response at that frequency is 0.318 for
X = 50 and 0.191 for X = 30, while the sampled contrast of a sinusoid at
Nyquist depends on its phase. The tables carry X as a declared level; the
sheets do not derive it, and the resolving-power cross-check yields no 30 %
level (§2.4). Where the luminance curve remains above X at the chart end, the
table marks the scenario "beyond". The chart-end column places the last traced
frequency at Nyquist, bounding knowledge of the film curve while leaving
useful sensor resolution open.

**Pixel accounting.** All densities are in full-RGB samples. A pixel-shift
sequence that samples every colour at native pitch counts at native pitch; a
Bayer 2 x 2 superpixel yields one full-RGB sample per four sensor pixels; and
ordinary demosaicing has no universal effective-resolution factor, so each
pipeline requires its own assessment. Linear density in samples/mm equals ppi
divided by 25.4, and the sample count for a 24 x 36 mm frame equals 864 times
the linear density squared. Because oversampled capture followed by filtered
reduction improves a smaller delivered file, the protocol reports capture
sampling and delivered file resolution separately.

### 5.2 Scenario densities (*computed here*, §5.4)

Sampling density in ppi at which the film MTF comparison level X sits at
Nyquist. "beyond" means the luminance curve is still above X at the chart end.

The Fujifilm rows come from the single published curve and stand in their own
tables (§3.2 precaution). Each Fujifilm ppi figure represents a scenario for a
curve of unstated meaning and is not compared with a Kodak row.

Kodak sheets, luminance curve:

| Stock | X = 50 % | X = 30 % | X = 20 % | Chart end at Nyquist |
|---|---|---|---|---|
| Portra 160 | 2975 | beyond | beyond | 4065 |
| Portra 400 | 2852 | beyond | beyond | 4069 |
| Portra 800 | 2628 | beyond | beyond | 4062 |
| Ektar 100 | 2460 | 3621 | beyond | 4069 |
| Vision3 50D | 1793 to 1996 (bracket) | 2986 | 3660 | 4068 |
| Vision3 200T | 2617 | beyond | beyond | 4047 |
| Vision3 250D | 2414 | beyond | beyond | 3810 |
| Vision3 500T | 2644 | beyond | beyond | 3925 |
| Ektachrome E100 | 1819 | 2888 | 3736 | 4143 |

Fujifilm sheets, single published curve:

| Stock | X = 50 % | X = 30 % | X = 20 % | Chart end at Nyquist |
|---|---|---|---|---|
| Pro 400H | 2691 | 4312 | beyond | 5356 |
| Fujicolor 100 | 3017 | 4434 | beyond | 5314 |
| Superia Premium 400, X-Tra 400 | 2991 | 4459 | beyond | 5261 |
| Velvia 100 | 2281 | 4238 | beyond | 5058 |
| Velvia 50 | 2337 | beyond | beyond | 3186 |
| Provia 100F | 2031 | 2808 | beyond | 3126 |

The same scenarios as full-RGB megapixels per 135 frame. Kodak sheets:

| Stock | X = 50 % | X = 30 % | X = 20 % | Chart end at Nyquist |
|---|---|---|---|---|
| Portra 160 | 12 | beyond | beyond | 22 |
| Portra 400 | 11 | beyond | beyond | 22 |
| Portra 800 | 9 | beyond | beyond | 22 |
| Ektar 100 | 8 | 18 | beyond | 22 |
| Vision3 50D | 4.3 to 5.3 (bracket) | 12 | 18 | 22 |
| Vision3 200T | 9 | beyond | beyond | 22 |
| Vision3 250D | 8 | beyond | beyond | 19 |
| Vision3 500T | 9 | beyond | beyond | 21 |
| Ektachrome E100 | 4 | 11 | 19 | 23 |

Fujifilm sheets:

| Stock | X = 50 % | X = 30 % | X = 20 % | Chart end at Nyquist |
|---|---|---|---|---|
| Pro 400H | 10 | 25 | beyond | 38 |
| Fujicolor 100 | 12 | 26 | beyond | 38 |
| Superia Premium 400, X-Tra 400 | 12 | 27 | beyond | 37 |
| Velvia 100 | 7 | 24 | beyond | 34 |
| Velvia 50 | 7 | beyond | beyond | 14 |
| Provia 100F | 6 | 11 | beyond | 13 |

**Reading the tables.** The 50 % column gives the density where the film's
MTF50 sits at Nyquist; it matches the practitioner figure of 2500 to 3000 ppi
for the C-41 stocks. It is also the lowest level in the table. At that
density, the band between MTF50 and the chart end – where the Portra and
faster Vision3 stocks still hold 34 to 47 % response – lies above Nyquist. The
chart-end column marks the highest frequency the sheets cover. It bounds what
is known of the film curve and says nothing about response beyond the chart,
where the 1000:1 resolving powers show that response continues. The scenarios
per group are:

| Group | Sheet type | X = 50 %, ppi | X = 50 %, MP | Chart end, ppi | Chart end, MP |
|---|---|---|---|---|---|
| C-41, Kodak professional | three records | 2460 to 2975 | 8 to 12 | 4060 to 4070 | 22 |
| ECN-2, Kodak Vision3 | three records | 1793 to 2644 | 4.3 to 9 | 3810 to 4070 | 19 to 22 |
| E-6, Kodak Ektachrome E100 | three records | 1819 | 4 | 4143 | 23 |
| C-41, Fujifilm | one curve | 2690 to 3020 | 10 to 12 | 5260 to 5360 | 37 to 38 |
| E-6, Fujifilm | one curve | 2030 to 2340 | 6 to 7 | 3130 to 5060 | 13 to 34 |

The Fujifilm E-6 spread in the chart-end columns reflects chart extents – 63
and 62 cycles/mm for the Velvia 50 and Provia bitmaps against 100 for
Velvia 100 –
and says nothing about the films. The two E-6 rows come from different sheet
types and are not compared.

### 5.3 The inverse: film-plus-aperture response at a sensor's Nyquist frequency (*computed here*, §5.4)

For a sensor of N full-RGB samples per frame the Nyquist frequency is
f_N = sqrt(N / 864) / 2 cycles/mm: 59 cycles/mm at 12 megapixels and 83 at 24.
The table gives the film luminance MTF at f_N and its product with the pixel
aperture, for the 100 % fill value and for the Z7 value of 0.70. These are
model outputs describing how much scene modulation the film-plus-sensor chain
passes at that one frequency under a lossless lens.

These figures do not measure aliasing. The film's scene MTF describes how the
film attenuates the scene before grain forms, and says nothing about how the
scanner filters grain. Aliasing depends on the response and the signal and
noise spectra above Nyquist, which no sheet gives. FADGI lists response at
Nyquist as an informative scanner metric (section 2.4.8) outside its
compliance criteria, and its values apply to the scanner measured alone. From
24 megapixels the Nyquist frequency lies beyond every Kodak chart, and from 45
megapixels beyond every chart in hand; because nothing is extrapolated, those
cells remain empty.

Kodak sheets, luminance curve:

| Stock | Film MTF at f_N, 12 MP | x 0.637 | x 0.70 | Film MTF at f_N, 24 MP | x 0.637 |
|---|---|---|---|---|---|
| Portra 160 | 0.50 | 0.32 | 0.35 | beyond chart | |
| Portra 400 | 0.48 | 0.30 | 0.33 | beyond chart | |
| Portra 800 | 0.42 | 0.27 | 0.29 | beyond chart | |
| Ektar 100 | 0.40 | 0.25 | 0.28 | beyond chart | |
| Vision3 50D | 0.30 | 0.19 | 0.21 | beyond chart | |
| Vision3 200T | 0.44 | 0.28 | 0.31 | beyond chart | |
| Vision3 250D | 0.42 | 0.27 | 0.29 | beyond chart | |
| Vision3 500T | 0.44 | 0.28 | 0.31 | beyond chart | |
| Ektachrome E100 | 0.29 | 0.18 | 0.20 | beyond chart | |

Fujifilm sheets, single published curve (§3.2 precaution):

| Stock | Film MTF at f_N, 12 MP | x 0.637 | x 0.70 | Film MTF at f_N, 24 MP | x 0.637 |
|---|---|---|---|---|---|
| Pro 400H | 0.45 | 0.29 | 0.32 | 0.31 | 0.20 |
| Fujicolor 100 | 0.50 | 0.32 | 0.35 | 0.32 | 0.21 |
| Superia Premium 400, X-Tra 400 | 0.50 | 0.32 | 0.35 | 0.33 | 0.21 |
| Velvia 100 | 0.40 | 0.26 | 0.28 | 0.30 | 0.19 |
| Velvia 50 | 0.36 | 0.23 | 0.25 | beyond chart | |
| Provia 100F | 0.27 | 0.17 | 0.19 | beyond chart | |

At 12 megapixels under the 100 % fill model, the Kodak C-41 stocks pass 0.25
to 0.32 of scene modulation at Nyquist, the faster Vision3 stocks pass 0.27 to
0.28, and Ektachrome E100 and Vision3 50D pass 0.18 to 0.19. On the Fujifilm
single curves, the C-41 sheets give 0.29 to 0.32 and the reversal sheets give
0.17 to 0.26.

Whether a 45 or 100 megapixel capture passes more or less at its own Nyquist
frequency cannot be read from any sheet. Assessing the scanner's own response
and any aliasing requires a separate measurement (§7).

### 5.4 Reproduction

One script over the sixteen files produces every figure in §4 and §5. For the
luminance curve, it takes either the single Fuji curve or the Rec. 709
weighted sum of the three records interpolated in log frequency onto the union
of their grids inside the common support. Log-log interpolation between
bracketing samples finds f_X, and the last stored sample gives the traced
chart end. The inverse table interpolates the luminance curve at f_N and
multiplies by sinc(1/2) = 0.637 or by 0.70. Taking the Vision3 50D MTF50 from
the trace's crossing bracket and carrying both ends through 2 f gives 70.6 to
78.6 samples/mm, 1793 to 1996 ppi, and 4.31 to 5.34 megapixels.

These rows come from the scenario-report mode of the film MTF digitiser
(unpublished) over the sixteen files, though the expressions above suffice to
recompute any entry independently. The report prints the Kodak three-record
sheets first and the Fujifilm single-curve sheets after a divider, matching
the table order.

---

## 6. Grain structure: what the sheets allow, and what they do not

**No anti-aliasing rule is prescribed from the sheets.** Print Grain Index and
aperture-filtered RMS granularity describe grain amplitude or visibility;
carrying no spatial bandwidth, they cannot set a sampling density. Dye-cloud
size alone cannot set a density either, since cluster size and cloud profile –
and not particle size – set the spectrum (Andrews; the 1996 dye-cloud paper).
Placing a lens diffraction cutoff near Nyquist fails as an anti-aliasing rule.
An ideal lens with its cutoff at Nyquist passes only 0.219 at two thirds of
Nyquist, or 0.181 with the pixel aperture, buying aliasing suppression at the
cost of most of the film's high-frequency contrast.

**What the literature establishes, with its film types and ranges.**

- Trinder measured Wiener spectra of black-and-white aerial films and found
  them flat below about 100 lines/mm. Triantaphillidou used Kodak T-Max P3200,
  a black-and-white stock, as a white-noise source on the assumption of a flat
  noise power spectrum to 40 to 50 cycles/mm. Both are silver-image films; the
  colour stocks here form their image from dye clouds, and no search found a
  measured noise spectrum for any of them. Nothing in these two measurements
  establishes where the grain power of a colour negative lies relative to the
  Nyquist frequencies of §5.2, several of which are above 50 cycles/mm.
- Grain aliasing occurs where the scanner still responds between the Nyquist
  frequency and two to three times that frequency (Koren; Andrews). Andrews
  found aliasing most visible in low-contrast areas at a 9.4 µm pitch, or 2700
  ppi. Drum scans of Velvia keep gaining detail to at least 6000 ppi, with 4000
  ppi "close but
  not all" (Clark, measured on 35 mm).
- FADGI's SFR50 and SFR10 criteria, together with its informative
  response-at-Nyquist metric, form the acceptance vocabulary for the scanner
  measured alone; the film-side tolerance remains unstated.

**Grain ranking.** Within C-41, the Print Grain Index orders the stocks in
hand at 8 x 10 in from 135: Ektar 100 at 38, Portra 160 at 50, Portra 400 at
59, Gold 200 at 64, Pro Image 100 at 65, and Portra 800 at 70. Gold 200's
sheet prints 4.4x for both its columns, and Ultramax 400 appears at 4 x 6 in
only, at 46. Within E-6, the RMS scalars are 8 for E100, Velvia 100 and Provia
100F, and 9 for Velvia 50. The Vision3 RMS curves remain untraced; eye
readings near D 1.0 run 0.004 to 0.005 for 50D and up to 0.02 for 500T blue.

The finest-grained candidate per group is therefore Ektar 100 (C-41), Vision3
50D (ECN-2, by eye) and the three RMS-8 reversal stocks tied (E-6). Tying any
sampling density to grain still requires stock-specific noise spectra.

---

## 7. Toward a required resolution: the measurement protocol

A required density – one that guarantees a stated loss under stated conditions
– is an experimental result. The datasheet tables of §5 supply starting
settings for that experiment without supplying its answer. Each experiment
establishes a result for one stock, process, exposure range, scanner
configuration and acceptance tolerance, stated in the form at the end of this
section. Until the experiment runs, the calculation remains on hold.

### 7.1 Two comparisons, kept distinct

Photographing a known target and measuring its scan tests the whole chain:
target, photographing lens, film and processing, scanner, conversion. A weak
result can originate anywhere in that chain, so the target alone cannot
attribute a loss to the scanner. The protocol therefore makes two distinct
comparisons.

- **Target against scene.** The known target identifies real scene detail and
  shows what the film and its exposure recorded.
- **Candidate against reference, same frame.** Comparing each candidate scan
  with a demonstrably better capture of the same developed frame measures the
  loss the scan adds beyond the film's own loss – the quantity a required
  density governs.

### 7.2 Reference adequacy

The highest-density scan serves as a reference only after a test confirms its
adequacy, since focus, optics, sampling or noise can limit it too. Raising the
actual optical sampling tests adequacy by checking whether target response and
grain rendition change by more than the measurement uncertainty. At each
candidate density, the slanted-edge method of ISO 12233 – applied to film
scanners in ISO 16067-2 (Williams and Burns; FADGI metrics) – verifies the
scanner's own response over the assessed frequencies, per channel and field
position. Where the reference remains unresolved, the protocol reports the
candidate result as inconclusive.

Because a developed frame has fixed grain, repeated scans of the same frame
isolate the scanner across every candidate-against-reference comparison.
Independently exposed frames estimate film variability and test whether a
result generalises beyond one frame.

### 7.3 Fixed film frequencies

The inverse table of §5.3 evaluates each sensor at its own Nyquist frequency,
so its columns assess different detail sizes. The experiment compares captures
at the same frequencies in cycles/mm on the film. For a target pattern at
frequency f,

```text
R(f) = recovered target amplitude in the candidate scan
       / recovered target amplitude in the reference scan
```

computed after consistent tonal calibration, in the same signal domain, and
only where the reference amplitude is reliably measurable. The test assesses
several frequencies, contrasts and orientations. Values near one are
desirable; because sharpening and aliases can inflate amplitude, the test
assesses artefacts alongside R(f).

### 7.4 Joint acceptance criteria

A single criterion is insufficient: retained modulation alone admits an
aliased scan, and absence of visible aliasing alone admits an excessively
blurred one. Every applicable criterion passes together.

| Requirement | What it prevents |
|---|---|
| Target-detail retention within tolerance at the fixed frequencies | Losing recorded detail |
| Aliasing and false colour within tolerance | Inventing or misplacing detail |
| Added scanner noise within tolerance | Preserving contrast while obscuring the signal |

Uniform patches measure grain and scanner noise. Because patch appearance
alone cannot establish faithful grain reproduction, the test compares spatial
statistics and same-frame rendition against the reference. Known fine patterns
expose aliases.

The investigator defines tolerances before judging any candidate, stating for
each tolerance whether it governs colour-detail preservation or a specified
print or display result. No source supplies these tolerances; they are a
decision (§9).

### 7.5 Capture density and delivered resolution

Two experiments answer two questions.

- Actual captures at different optical sampling densities determine what the
  scanner set-up must capture.
- Filtered reductions of the reference determine how small the delivered
  file can be for the intended use.

A digitally reduced reference fails to reproduce the aliasing, optical
response or noise of a genuinely lower-density capture, so it cannot replace
the first experiment. In camera scanning, changing magnification also changes
the optical conditions; the experimenter records and characterises each
configuration, then compares results at explicitly defined output sizes with
consistent processing.

### 7.6 Colour and processing conditions

The weighted MTF curves of §4 help select test settings, though they are not
the sole acceptance metric when the objective includes colour detail. The
protocol tests both neutral and coloured patterns and assesses colour errors
alongside luminance response. Scanner RGB channels mix the film-dye responses
and do not directly measure the manufacturer's individual records.

Measurement uses a controlled baseline conversion with consistent tonal
handling and no adaptive sharpening or noise reduction. Because processing
alters measured response and apparent information recovery, a separate step
evaluates the intended production conversion. Imatest's guidance on
information-capacity measurement separates minimally processed measurements
from tests that expose processing artefacts in the same way; this design is
the project's own proposal, as Imatest specifies no film-scanning protocol.

### 7.7 Stopping rule and reporting

"No further improvement" means no improvement larger than the declared
tolerance plus the measurement uncertainty. Repeated captures and
independently exposed frames provide the uncertainty estimate. If uncertainty
is large enough to hide the allowed loss, the result is inconclusive. The
report states the lowest passing density tested, the adjacent failing density
where available, and the covered conditions.

Jones's information-capacity calculation (§2.5) requires a stock-specific
noise power spectrum. This empirical test needs none, as it measures practical
detail loss and grain artefacts directly.

### 7.8 Cost and pilot

The scanner response and the reference-adequacy check are one-time work on
the scanner in hand; the target series costs a roll per stock. A roll of
Portra 160 provides a pilot for that stock and tests the protocol; it cannot
establish requirements for other C-41 stocks. The experiment ultimately
supports a statement of this form:

> For this stock, process, exposure range and scanning configuration, this
> capture density meets the stated detail, artefact and noise tolerances at
> the specified delivered resolution.

---

## 8. Summary of the position

- Two concepts, two figures: scene information from the MTF, grain from the
  granularity figures; no single number carries both.
- Scope excludes the 1000:1 resolving power by declaration; the 1.6:1 figure
  provides context.
- Every figure here comes from sixteen MTF charts traced with a recorded
  log-log audit.
- The comparison figure is the MTF50 of the luminance-weighted curve. Portra
  160 leads the Kodak C-41 group on it by a small margin, while Print Grain
  Index shows large grain differences between the Portras; neither fact
  completely explains perceived sharpness.
- The tables of §5 guide comparison and testing. Under a lossless lens, the
  film's MTF50 sits at Nyquist near 2500 to 3000 ppi (8 to 12 full-RGB MP per
  135 frame) for the C-41 stocks. Chart ends sit at Nyquist near 4060 ppi and
  22 MP for the Kodak professional C-41 stocks (3810 to 4143 ppi and 19 to 23
  MP across all Kodak sheets), and near 5300 ppi and 38 MP for the Fujifilm
  C-41 sheets (3126 to 5058 ppi and 13 to 34 MP for the Fujifilm reversal
  sheets). Beyond those ends, the film curve is unknown.
- At a 12 MP sensor's Nyquist frequency, film-plus-aperture response is 0.25
  to 0.32 for the Kodak C-41 stocks; this figure is a model output and does
  not measure aliasing.
- The Fujifilm sheets publish one unlabelled curve, so their figures form a
  separate group in every table and no ranking crosses the Kodak–Fujifilm
  boundary.
- Required scanning resolutions await explicit acceptance criteria and
  same-frame candidate-against-reference measurements of film and scanner
  under the intended conditions (§7). Those measurements use joint detail,
  artefact and noise criteria and a stopping rule that includes uncertainty.

---

## 9. Open questions

Sought and not found, or not yet done:

1. **The density at which the sheets' MTF was measured**, and what the single
   Fujifilm curve represents. No sheet states either; settling both needs
   manufacturer clarification or measurement.
2. **A noise power spectrum for any of these stocks.** Kodak still-film sheets
   carry none; the 1985 *J. Photogr. Sci.* paper on the power spectrum of
   coupler-incorporated colour negative film and the OSTI report on the
   definition and measurement of granularity were not obtained; Dainty and
   Shaw, *Image Science*, chapter 8, is an archive.org borrow. Jones's
   information capacity cannot be computed without that spectrum; the
   empirical test of §7 measures grain artefacts directly and does not need
   it.
3. **A measured dye-cloud size for a current colour negative.** Only paper
   sizes (Weaver and Long) and a tier-C microscope estimate (Andrews) exist.
4. **Record weights derived through the print engine** in place of the
   Rec. 709 coefficients, and MTF across the tone scale.
5. **The Vision3 RMS granularity curves**, untraced; the readings in §6 are by
   eye.
6. **The acceptance tolerances** of §7.4, which no source supplies and
   which are a decision.
7. **ANSI PH2.39 full text**, held at a catalogue summary; **ISO 6328** beyond
   its preview pages; the two *J. Photogr. Sci.* papers beyond their abstracts.
