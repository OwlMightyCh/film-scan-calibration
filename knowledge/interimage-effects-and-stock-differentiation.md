# Interimage effects (IIE) and the origin of differences between C-41 stocks

Collected 2026-07-26 in response to the **C-41 fleet discrimination gap**
documented in PROJECT.md. The fitted dye models have limited stock
discrimination, whereas directly traced mask differences can affect the print
output. No stage of the C-41 branch models DIR coupling, so interimage
coupling is absent from that branch. The Vision3 scene engine carries an
interimage matrix and holds it at identity, which disables it.

This file asks whether the inter-stock difference resides in interimage and
whether it can be quantified accurately enough to model.

The literature supplies a definition, a measurement protocol, an example of
scale and the quantity that drives inhibition, which constrains the model form
(§1a). It supplies no per-stock values for any film in this fleet. Nor does it
identify interimage as the measured cause of this project's model-comparison
gap (§5).

---

## 0. Provenance and confidence

This project distinguishes measured data from inferred data throughout, and the
same discipline applies here. Sources fall into three tiers.

| Tier | Source | Status |
| :--- | :--- | :--- |
| **A, verified primary** | Patent US4830954A (Agfa-Gevaert, Matejec, filed 1987-02-21, granted 1989-05-16), fetched and read via Google Patents | The definition and numbers below are quoted from the fetched text |
| **A, verified primary** | DIR and film-scanning patents US3227554A, US4082553A, US4248962A, US5709987A, US6649331B2, EP1223765A2 and US8654192B2, fetched via Google Patents (collected 2026-12-05) | Each quotation in §1a was checked against the fetched text |
| **A, abstract only** | Hanson and Horton, *JOSA* 42:663–669 (1952), abstract and bibliographic record via OpenAlex and Crossref (collected 2026-12-05) | The body text is not retrieved |
| **A, conference paper, obtained** | Shuto, Kuwashima, Bando and Takada (Fuji Photo Film), "Mechanism of the Interimage-Effect in Color Reversal System and Its Application to Improve Color Reproduction", IS&T 50th Annual Conference, 1997 | Read in full; quoted in §4a. A 1997 account of 1990s Fujichrome products, with no IIE percentages and a non-digitisable figure (§6) |
| **A, peer-reviewed review, secondary on the chemistry it surveys** | P. Bergthaller, "Couplers in colour photography – chemistry and function, Part 2", *The Imaging Science Journal* 50(3):187–230, 2002 | Obtained and read in full; quoted in §4a |
| **B, manufacturer literature** | Kodak Alaris Ektar 100 datasheet E-4046 and Kodak product copy | Marketing-grade, although it is the manufacturer describing its own design |
| **C, UNVERIFIED expert testimony** | Photrio (formerly APUG) posts by "Photo Engineer", that is, Ron Mowrey, a retired Kodak emulsion engineer with approximately 15 years on Eastman Kodak colour negative film design beginning with Ektar 25 | **photrio.com returns HTTP 403 to automated fetching.** Everything attributed to Photo Engineer below reached the collector only as *search-engine snippet paraphrase*. It is NOT verbatim-verified. Treat the wording as approximate, and do not quote it as his exact words without opening the thread by hand. |

**A tier-C claim must never be promoted into the model as though it were
measured data.** Tier C is useful for direction and plausibility, and not for
coefficients.

---

## 1. The definition of the interimage effect and its measurement (tier A)

DIR couplers, that is, development-inhibitor-releasing couplers, release an
inhibitor during colour development. The inhibitor diffuses out of the layer
that produced it and retards development in the *other* layers. In the patent
literature's terms, the net effect reduces dye density in one colour record as
a function of exposure and development in another. This reduction is designed
to offset the unwanted spectral absorption of the image dyes.

DIR couplers are one mechanism for interimage effects, and they also produce
effects within their own layer, local inhibition among them. Naming DIR
couplers in a stock's description does not by itself quantify its cross-layer
coupling.

That constitutes a **cross-channel coupling**. An off-diagonal matrix, the
shape the scene engine's interimage matrix holds, is one approximation of it.
The physical coupling is exposure-dependent, so the presence of coupling does
not make a constant matrix exact. §1a sets out the candidate forms and the
evidence on what drives the coupling.

US4830954A supplies a measurement definition, quoted from the fetched patent
text:

> "IIE is measured...as percentage increase in the colour gradation when colour
> separation exposure is carried out with light of the corresponding spectral
> region, compared with the colour gradation obtained on exposure to white
> light."

The protocol is therefore as follows.

1. Expose the film to a **colour-separation** step wedge, confined to a single
   region of R, G or B.
2. Expose the same film to a **neutral or white-light** step wedge.
3. Compute gamma, that is, gradation, for each, per channel.
4. Evaluate `IIE% = 100 × (gamma_separation − gamma_neutral) / gamma_neutral`.

In the positive-interimage case the patent defines, single-colour exposure
yields the **higher** contrast because inhibitor from the other two layers
suppresses the neutral exposure. That sign is a property of the design and
does not hold for every material under every condition.

---

## 1a. Model forms and what drives inhibition (tier A)

### The driver is donor silver development

A DIR coupler releases its inhibitor when it couples with oxidised developer.
Oxidised developer forms where silver halide develops. A 1966 Kodak patent
(Barr, Williams and Whitmore) states the dependence:

> "oxidized color developing agent reacts with the mercaptan-forming coupler
> therein to release a diffusible development inhibitor which inhibits
> development in layer 51 as a function of the development taking place in
> layer 52" (US3227554A)

A 1978 Kodak patent (Groet) places the effect in the silver process:

> "interimage effects are observable in the form of dye images, they are in
> fact a function of silver halide emulsion exposure and development rather
> than the image dyes employed" (US4082553A)

The inhibitor lowers the contrast of the receiving layer. A 1981 Kodak patent
(Lau) measures the interlayer effect as a slope ratio:

> "Inasmuch as development inhibitor reaching the red-sensitive layer would
> reduce the slope of the density vs. log exposure curve for that layer, the
> greater the ratio γG /γR, the greater the interimage effect." (US4248962A)

A 1998 Kodak patent (Begley, Coms and Chen) uses the same measure on two-layer
causer and receiver coatings (US5709987A, Table 1). Its DIR coupler level is
the amount that reduces contrast by 30%, and the interlayer ratio γc/γr runs
from 0.45 to 0.72 across its examples.

Three consequences follow.

1. A layer that receives no exposure develops no silver and releases no
   inhibitor. The effect therefore falls to zero below the donor's toe.
2. White light exposes all three records. The inhibitor therefore acts on the
   neutral series too, and the datasheet neutral curve is the inhibited curve
   (§1). The scene engine's interimage structure rests on this premise.
3. The inhibitor diffuses across the image plane as well as between layers.
   US4248962A names "enhanced interlayer interimage effects and enhanced
   intralayer chemical adjacency effects" from inhibitor released at a
   distance. J. R. Jarvis (*J. Photogr. Sci.* 42(1):18–23, 1994) relates
   inhibitor diffusion range to the sharpness gain of DIR colour negatives. A
   3D table maps each pixel on its own and carries no lateral term.

### Candidate forms

Let `c_m` be the developed dye amount of layer `m`, `logE_m` its log exposure,
and `c_neut,m` the datasheet neutral amount. Each form keeps the neutral exact
by a curve solved back from the datasheet.

| Form | Equation | Driven by | IIE% along the curve | Off-neutral behaviour |
| :--- | :--- | :--- | :--- | :--- |
| **A**, dye-amount matrix (the scene engine's structure) | `c = M · c_pre`, with `c_pre` solved back through `M⁻¹` on the neutral | donor pre-coupler dye amount | constant at every density where the three neutral curves share a shape | negative receiver dye on a separation exposure |
| **B**, log-exposure shift | `logE'_m = logE_m − Σ_k M_mk D_k`, then each layer re-developed through its curve | donor developed density | falls to zero in the toe and the shoulder | a uniform donor flash moves the receiver curve along logE; slope and D-max stay the same |
| **C**, log-exposure matrix | `logE' = A · logE` | donor log exposure | constant on the straight line | an unexposed donor still acts, because its log exposure has no lower bound |
| **D**, divisive suppression | `c_m = c0_m(logE_m) / (1 + Σ_k B_mk ψ_k)`, with `ψ_k` the donor development | donor silver development | falls to zero below the donor's toe | a uniform donor flash lowers the receiver slope and D-max |

The driver evidence above rules out form C. It favours forms B and D over
form A. No source obtained decides between B and D for a current stock.

Kodak's film-scanning patents use form A in the inverse direction. They
correct scanned analytical densities with an inverse matrix before the
density-to-exposure lookup (US6649331B2, EP1223765A2). EP1223765A2 calls the
matrix "a mathematical modeling of the chemical inter-image effects in the
film". An Adobe patent applies a 3×3 interimage array to log exposure before
the characteristic curves, form C (US8654192B2).

Form A gives impossible values off the neutral. Take an illustrative
inhibitory matrix with off-diagonals from −0.05 to −0.15. A pure red exposure
`c_pre = [1, 0, 0]` develops to `[1, −0.12, −0.05]`: magenta and yellow fall
below D-min. The inverse maps a real negative of that pure red exposure, `[1, 0, 0]`, to
`[1.02, 0.13, 0.07]`, an exposure in the green and blue records that never
occurred.

The solved-back curve lies above the datasheet. For the same matrix the
form-A curve reaches 1.19–1.29 times the datasheet amount at the top of the
curve. Each layer's solved-back curve also mixes the other two layers' neutral
curves, so their toes and shoulders leak into off-neutral colours. Form D
with `B > 0` lifts its curve by the factor `1 + Σ_k B_mk ψ_k`, the same
extrapolation. No measurement reaches the uninhibited curve. A separation
series measures its consequence.

US4830954A puts DIR couplers in the low-sensitivity sub-layer of each colour
record (claim 2). The fast sub-layers form the toe and the slow ones the upper
curve. IIE% along the curve therefore follows a stock's sub-layer build, and
form B's dependence on the curve slope is an approximation of it (inference;
no published curve shows it).

### What tells the forms apart

One lab-processed roll, read in Status M, with spectral transmittance at
several steps to unmix dye side absorption and the mask:

1. **A neutral wedge and R, G and B separation wedges, from below the toe to
   the shoulder.** A receiver record that stays at D-min on a separation wedge
   rules out form A. IIE% that falls to zero in the toe favours B or D.
   Separation D-max equal to neutral D-max favours B. Separation D-max above
   neutral D-max favours D.
2. **A crossed series: one record stepped, another given a uniform midscale
   flash.** A vertical shift of the receiver curve indicates form A. A shift
   along logE with slope and D-max unchanged indicates form B. Lower slope and
   D-max, with the toe held at D-min, indicates form D. EP1223765A2 describes
   a related protocol after James (*The Theory of the Photographic Process*,
   4th ed., p. 534, not retrieved): one colour through a step tablet, then a
   uniform exposure with the other two colours.
3. **An edge target, optional.** It measures the lateral spread, which only a
   spatial shader can carry.

---

## 2. Magnitudes (tier A)

US4830954A specifies the following as the requirement of its invention:

| region  | required IIE |
| :------ | :----------- |
| yellow  | ≥ 10%        |
| magenta | ≥ 25%        |
| cyan    | ≥ 15%        |

and its worked Example 1B achieved **yellow 15%, magenta 35%, cyan 30%**.

Also from the patent literature: DIR compounds with a **diffusion factor of
≥ 0.4** deliver high levels of inter-record colour correction. The patent
literature also singles out magenta DIR couplers with high interimage
correction as particularly desirable for modern colour negative films.

**This is the example of scale.** Interimage is not a small perturbation in
the film the patent describes. A gamma change of 25–35% in the magenta record
is large beside the characteristic-curve contrast difference between Ektar 100
and Portra 400 on this project's traces. Over the middle third of each curve's
exposure span, their green-channel gammas, which read the magenta record, are
0.584 against 0.554, or about 5%
(§3; the window and channel decide the figure, and no single fleet-wide
percentage exists).

It is plausible that interimage carries a large part of the visible difference
between stocks; nothing obtained here measures it.

---

## 3. Saturation as a designed interimage parameter (tier C, unverified)

The most directly relevant statement from Photo Engineer comes from search
snippets and is not verbatim. On the first Kodacolor Gold 400 design team, the
task was to design in higher saturation through interimage effects, producing
purer and brighter colours. The contrast target was approximately 0.7,
compared with 0.6 for the professional films.

Two consequences follow if this is accurate.

- **Saturation differences between Kodak stocks would then be an interimage
  design parameter as much as a dye-set difference.** The shipped C-41 chain
  does not model that axis and cannot model it without double-counting (§5
  item 4). Interimage is a plausible contributor to the physical difference
  between developed films. That physical difference is distinct from the
  deficiency of a scan-to-density model, and interimage is not shown to
  account for the stock models collapsing together.

- **The 0.6 against 0.7 gamma split provides a useful sanity anchor.** Measured
  2026-09-02 from the traced datasheet curves by least squares over the middle
  third of each curve's exposure span, the central-slope gammas are Portra 400
  at R 0.535, G 0.554, B 0.634; Portra 160 at R 0.529, G 0.542, B 0.595; and
  Ektar 100 at R 0.586, G 0.584, B 0.662. These fall in the same range as the
  quoted professional figure of approximately 0.6, with Ektar highest, which
  is consistent with a more saturated design. The figures depend on the slope
  window and should be recomputed on each use.

Further Photo Engineer material in the same vein (also tier C) makes a related
point. A curve's gamma differs between single-colour and neutral exposure
*because* of interimage, which exists to correct unwanted dye absorption. With
the other two records absent, the remaining record has much higher contrast.

A colour negative consequently appears unbalanced as a neutral, because
interimage and masking are corrections that resolve only when the negative is
printed or scanned correctly. This is consistent with tier A.

---

## 4. Ektar specifically (tier B)

Kodak's own Ektar 100 literature attributes the stock's character to **advanced
cubic emulsions together with proprietary DIR couplers**. It claims high
sharpness, fine detail and well-defined edges alongside ultra-vivid colour
saturation. Portra 160 is described by contrast as offering medium saturation,
low contrast and accurate neutral skin tones.

The manufacturer therefore names DIR couplers, the interimage mechanism, as an
explicit Ektar design element. Taken with §3, a plausible mechanism underlies
the character difference between Ektar and the Portras. It is one that the
developed negative already carries in its densities, and that the shipped
chain neither models nor needs to (§5 item 4).

This repository holds no darkroom observation of that difference. The one
external comparison in PROJECT.md runs the other way: Portra 160 and Portra
400 converge.

---

## 4a. Reversal film: the same effect, an entirely different mechanism (tier A)

Source: the IS&T 1997 paper (collected 2026-08-16).

Shuto, Kuwashima, Bando and Takada, of Fuji Photo Film's Ashigara Research
Laboratories, set out the reversal case for the 1990s Fujichrome materials
they describe. **In their account, reversal interimage is not produced by DIR
couplers during colour development.** It arises in the FIRST, black-and-white
development:

> "in case of color reversal films, during the first development (black and
> white development) of color reversal processing, iodide ions released by
> development of silver halide grains in a certain emulsion layer play the part
> of an inhibitor, and diffuse to other emulsion layers to inhibit development
> of silver halide grains within those layers, which generates the
> interimage-effect."

The paper reports the conditions under which the effect appears: a silver
halide solvent in the first developer, such as potassium thiocyanate or sodium
sulfite; silver iodide in the causing layer's emulsion; smaller silver halide
grains in the receiving layer; and enhancement by DIR hydroquinones. Those
hydroquinones release inhibitor during black-and-white development, where
ordinary DIR couplers cannot act.

Bergthaller (2002) confirms the last point independently: "normal DIR couplers
are of no use in black-and-white development where most of the final
photographic quality of a colour reversal film is established", and DIR
hydroquinones "have proved useful in colour reversal film".

**Interimage carries more of the correction burden in reversal film.** The
reason is the one recorded in `orange-mask-and-the-scanning-workflow.md`,
stated here from the other side:

> "In case of color reversal films, an original photographic image is directly
> used for appreciation, and the masking technique by colored couplers which is
> generally used to compensate for the unwanted absorption in case of color
> negative films, may not be utilized. Thus, the use of interimage-effect is a
> particularly important means to improve the color reproduction of color
> reversal films."

The cited Fuji account attributes the reversal interimage mechanism it
describes to inhibition during first development, iodide effects and DIR
hydroquinones included. It supports the importance of interimage in those
materials, given that they cannot mask. It does not quantify interimage's
share of all colour correction in current E-6 stocks.

Fuji attributes the Velvia, Provia and Astia characters of that date to
deliberately controlled interimage, all three using DIR-HQ.

**This does not settle the comparison PROJECT.md leaves open.** Register entry
8 records the magnitude of C-41 interimage relative to reversal film as
**unknown**, and it stays so. Neither this paper nor US4830954A gives IIE
percentages for both classes measured the same way, so no obtained source
supports a magnitude comparison in either direction. The material supports a
functional statement only: masking and interimage are alternative corrections,
and a film that cannot mask relies on interimage for what masking would
otherwise do. That is not a larger IIE percentage.

**The measurement protocol has an older primary source.** This paper attributes
the separation-against-neutral method to W. T. Hanson Jr and C. A. Horton,
*JOSA* 42:663–669 (1952), which predates US4830954A by thirty-five years and is
the original reference for the technique the validation roll needs. Hanson is
the same author as the 1950 coloured-coupler paper underpinning the orange-mask
note.

**Vintage caveat.** This is a 1997 account of 1990s Fujichrome products. The
mechanism is likely still correct, since it follows from process chemistry and
from no one emulsion. Even so, the named stocks and their characters must not
be transferred to current product.

---

## 5. Implications for the project

PROJECT.md is authoritative on the current position.

1. **Interimage is a plausible contributor to the physical differences between
   developed stocks; it is no established cause of the model's discrimination
   gap.** The 10–35% gamma changes are one 1987 invention's figures, and no
   IIE value exists for any stock in this fleet. Moreover, the measured gap
   lies between scan-to-density models whose inputs already contain whatever
   interimage the developed film carries (item 4). The mask
   (`orange-mask-and-the-scanning-workflow.md` §4a) is the one inter-stock
   difference traced into a cube.

2. **The measurement protocol maps exactly onto the planned validation roll.**
   §1 requires a colour-separation exposure series *and* a neutral series on
   the same film. A roll plan consisting of a grey ramp of ±3 stops together
   with a ColorChecker would NOT yield IIE, because it contains no
   colour-separation exposure. The roll plan accordingly carries **R/G/B
   separation step wedges** alongside the grey ramp and the ColorChecker. This
   is the finding here that reaches the plan. Choosing the model form also
   needs the crossed stepped-and-flashed series and wedges that run from below
   the toe to the shoulder (§1a).

3. **The patent's numbers must not be hard-coded, and they are not bounds.**
   They are minimum requirements for one 1987 Agfa invention (yellow ≥10%,
   magenta ≥25%, cyan ≥15%) and one worked example (15/35/30%). They bound
   neither Portra, Ektar nor the fleet. They serve as an example of scale and
   as the measurement protocol.

   Nor would three separation-against-neutral gamma ratios determine the six
   off-diagonal terms of a general 3×3, let alone an exposure-dependent
   coupling. A coupling model needs the complete separation and neutral series
   per channel and a stated model form (§1a) before fitting any coefficient.

4. **Fitting an interimage matrix is NOT the remedy for the discrimination gap.**
   Interimage occurs during DEVELOPMENT, whereas every cube in this pipeline
   begins after development. The Status M table performs densitometry on dyes
   that already exist. The print engine never inverts the negative's
   characteristic curve (its only inversion is of the paper's own
   neutral-scale amount tables, for the grey-axis lock), and it applies no
   interimage stage.

   When a real negative is scanned, the interimage effect is already physically
   present in the measured densities, so re-simulating it would double-count.
   The interimage matrix accordingly gates no shipped cube. See "C-41 fleet
   discrimination gap" in PROJECT.md.

5. **The basis-sensitivity measurement does not exonerate the basis.** Measured
   from the shipped dye data, basis sensitivity is 0.027–0.058 D against
   inter-stock distances of 0.021–0.219 D. The model separates some pairs
   under this distance criterion: 19 of the 66 pairs sit within the band on
   the shipped fits (by a stock-against-stock comparison, 2026-12-06). That
   count moves with the dye-fit state and is re-derived before each use.

   The identified remedy is MEASURED per-layer dye data, which requires
   suitable independent spectral characterisation. Colour-separation wedges
   are one useful measurement design and give no guarantee of chemically pure
   per-layer data. This reinforces item 2 unconditionally.

6. **A scanned chart shows the direction and does not identify the cause.** On six
   ColorChecker frames of this project (Portra 160 twice, Portra 800, Gold 200, Fujifilm
   400, Superia Premium 400; model state of 2027-01-02), each channel was read through
   the frame's own grey scale. The film spreads the colour patches 1.36 to 1.83 times as
   far as the model (medians per frame). It spreads them 1.15 to 1.25 times as far as the
   layer exposures themselves, the limit of a film whose dyes do not overlap. A change of
   the surrogate dye split with positive overlap therefore cannot close the gap.
   Interimage acts in this direction and the model leaves it out. Over-correction by the
   mask's coloured couplers acts the same way. A fault common to every roll, in the
   sensitivity data, the chart spectra or the scanner model, stays possible, and the toe
   and the process can add to it. Item 2 still sets the measurement that could decide. Two rules follow for the ColorChecker calibration
   (`docs/colorchecker.md`). Its greys aim at the model. Its colour matrix aims at the
   published colours of the chart, because a matrix aimed at the model would remove the
   film's own colour separation.

---

## 6. Open questions and material not found

- Because the server returns 403, no verbatim Photo Engineer text could be
  retrieved. Where exact wording matters, the threads must be opened by hand.
  The most technical is
  "Color Bias in characteristic curve in negative films", Photrio thread
  155654.

- No published per-stock IIE values for Portra 400, Portra 160 or Ektar 100
  were found. Kodak does not publish them and the datasheets contain no
  interimage data. **IIE for these stocks must therefore be MEASURED; no
  lookup exists.**

- The IS&T 1997 paper is read in §4a. It contains a mechanism and a
  qualitative demonstration, but **no formal model and no IIE percentages**.
  Its Figure 2 plots D-logE curves for the red-sensitive layers of Astia 100
  and Provia 100 under white light and through a red filter. The separation
  exposure is visibly steeper, as the definition requires. **The figure is not
  digitisable**: within each exposure pair, the two films use the same line
  style and the legend's two swatches are visually identical at the published
  reproduction quality. No curve can therefore be attributed to a film. It is
  recorded as a qualitative confirmation only.

- Hanson and Horton, *JOSA* 42:663–669 (1952), the original source of the
  separation-against-neutral measurement method: the abstract is retrieved,
  the body text is not. The abstract states that interimage effects "cause
  each dye image to be a function of all three exposure densities", and that
  the authors expressed those of Kodak Ektachrome Sheet Film "in the form of
  equations similar to the theoretical color reproduction equations". The
  equations themselves are in the body.

- No source publishes toe-to-shoulder separation and neutral curves for any
  current Kodak C-41 or Vision3 stock, so no source decides between forms B
  and D of §1a.

- Joel Panning, *Interimage Effects and the MTF of a Color Reversal Film*, RIT
  thesis, 1978. The full text is a free 1.4 MB PDF from RIT; the abstract
  indicates an empirical MTF methodology. It is unread in full. It concerns
  reversal material and is therefore of secondary relevance.

---

## Sources

- US4830954A, "Color photographic negative film", Agfa-Gevaert AG, Reinhart Matejec – https://patents.google.com/patent/US4830954A/en (tier A, fetched)
- Kodak Alaris, Ektar 100 technical data E-4046 – https://kodakprofessional.com/sites/default/files/2025-07/e4046.pdf (tier B; local copy at `film_datasheet/Ektar 100.pdf`)
- Photrio, "Color Bias in characteristic curve in negative films", thread 155654 – https://www.photrio.com/forum/threads/color-bias-in-characteristic-curve-in-negative-films.155654/ (tier C, NOT fetched, 403)
- Photrio, "Question about Kodak Gold 200", thread 123709 – https://www.photrio.com/forum/threads/question-about-kodak-gold-200.123709/page-2 (tier C, NOT fetched, 403)
- Photrio, "Tips on shooting Ektar", thread 203383 – https://www.photrio.com/forum/threads/tips-on-shooting-ektar.203383/ (tier C, NOT fetched, 403)
- Joel Panning, "Interimage Effects and the MTF of a Color Reversal Film", RIT, 1978 – https://repository.rit.edu/theses/4816/
- S. Shuto, S. Kuwashima, S. Bando and S. Takada (Fuji Photo Film, Ashigara Research Laboratories), "Mechanism of the Interimage-Effect in Color Reversal System and Its Application to Improve Color Reproduction", IS&T's 50th Annual Conference, 1997, pp. 210–212 (tier A, obtained and read in full)
- W. T. Hanson Jr and C. A. Horton, "Subtractive color reproduction: interimage effects", *J. Opt. Soc. Am.* 42:663–669 (1952), doi:10.1364/JOSA.42.000663 – the original separation-against-neutral method (abstract retrieved via OpenAlex, body NOT retrieved)
- US3227554A, "Photographic elements and processes utilizing mercaptan-forming couplers", Eastman Kodak, Barr, Williams and Whitmore, 1966 – https://patents.google.com/patent/US3227554A/en (tier A, fetched)
- US4082553A, "Interimage effects with spontaneously developable silver halide", Eastman Kodak, Groet, 1978 – https://patents.google.com/patent/US4082553A/en (tier A, fetched)
- US4248962A, "Photographic emulsions, elements and processes utilizing release compounds", Eastman Kodak, Lau, 1981 – https://patents.google.com/patent/US4248962A/en (tier A, fetched)
- US5709987A, Eastman Kodak, Begley, Coms and Chen, 1998 – https://patents.google.com/patent/US5709987A/en (tier A, fetched)
- US6649331B2, Eastman Kodak, Arcus, Bacel and Weldy, 2003 – https://patents.google.com/patent/US6649331B2/en (tier A, fetched)
- EP1223765A2, "Processing film images for digital cinema", Eastman Kodak, Figueroa, Maier and Brewer, 2002 – https://patents.google.com/patent/EP1223765A2/en (tier A, fetched)
- US8654192B2, "Inter-image effect array for previewing digital motion picture content", Adobe Systems, Borg, 2014 – https://patents.google.com/patent/US8654192B2/en (tier A, fetched)
- J. R. Jarvis, "The relationship between optical MTF and sharpness performance of colour negative materials containing DIR coupler", *J. Photogr. Sci.* 42(1):18–23 (1994), doi:10.1080/00223638.1994.11738543 (abstract only, via OpenAlex)
- T. H. James (ed.), *The Theory of the Photographic Process*, 4th ed., Macmillan (1977), p. 534 – the crossed-exposure protocol, cited in EP1223765A2 (NOT retrieved)
- P. Bergthaller, "Couplers in colour photography – chemistry and function, Part 2", *The Imaging Science Journal* 50(3):187–230, 2002 (tier A, obtained; see `dye-sets-across-the-three-processes.md`)
- Related DIR-coupler patents (tier A, background): US5273870, US6174662, US5965341, US5958662
