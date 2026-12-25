# Laser exposure in the Fujifilm Frontier: which lines are documented, and what the print model takes from them

Collected 2026-09-28; Fujifilm research reports added 2026-12-25. Fujicolor Pro
Laser TYPE II is a Frontier minilab paper. Its datasheet records laser exposure
(レーザー露光) for the characteristic curves, and the print branch exposes it at laser
lines (PROJECT.md, second RA-4 paper, caveat 1). This note records what the
published evidence says about the Frontier's exposing light and which modelled
lines rest on it.

**Headline finding: the Frontier 350 exposes the paper from a digital scan, with
a built-in 473 nm blue and a built-in 532 nm green frequency-doubled solid-state
laser and a red laser diode. Fujifilm gives 473–685 nm as the range its
three-colour scan lens must cover, which places the red diode at 685 nm by
inference.** The model exposes at 685 nm. Its red-wavelength scenario spans
650–688 nm, drawn from Fujifilm's patent examples and component lists; this is
not a measured uncertainty bound. The circulating 462 nm and 525 nm figures come
from aftermarket replacement modules and carry no Fujifilm attribution.

---

## 0. Provenance and confidence

| Tier | Source | Status |
|---|---|---|
| **A, manufacturer conference paper** | H. Nakamura (Fuji Photo Film), "Digital Image Processing for the Frontier350 Digital Minilab", IS&T PICS Conference 1999, p. 96 | Full text read from the PDF text layer; copy in `literature/frontier-laser-exposure/` |
| **A, manufacturer research reports** | *Fujifilm Research & Development* No. 45 (2000), p. 35, Frontier 350/370; No. 47 (2002), p. 24, Frontier 390; No. 48 (2003), p. 15, Frontier 330; No. 49 (2004), p. 19, Frontier 340E, and p. 26, blue waveguide laser | Japanese text layer of the named articles read; block diagrams read from the page image; LED curves traced from the vector figures of No. 49, p. 21 |
| **A, patent example tables** | US 7,598,026 B2 and its family member US 6,916,601 B2, Fuji Photo Film, priority 2001-12-28, Tables 3, 4 and 10 and the Frontier 350 exposure example | Google Patents OCR text read in full; table rows read as OCR text, page images not compared; copies in `literature/frontier-laser-exposure/` |
| **A, patent examples** | Fuji Photo Film paper patents US 5,705,326 A (priority 1993-05-10), US 6,387,609 B1 (1999-09-29), US 6,632,596 B2 (2000-07-19), US 6,703,194 B2 (2000-12-27), US 6,818,388 B2 (2001-05-23) | Example passages read in the Google Patents OCR text; none names its test apparatus as a Frontier |
| **A, patent source lists** | Fuji Photo Film patents US 7,279,272 B2 (priority 2001-05-23), US 6,780,579 B2 (2002-03-26), US 6,830,880 B2 (2002-06-28) | Lists of usable light sources read in the OCR text; these name components, never a machine |
| **A, manufacturer datasheet** | Fujifilm, Fujicolor Professional Paper Pro Laser TYPE II, Product Information Bulletin (no publication code recorded; see DATASHEETS.md) | Read from the PDF; records laser exposure (レーザー露光) and names the Frontier QL type; does not identify the apparatus or duration of the exposure behind its curves |
| **A, manufacturer service manuals** | Fujifilm, Frontier 550/570 with LP5500/LP5700, PP3-C1056E; Frontier 590 with LP5900, PP3-C1069E | Whole text searched, laser pages read; laser types named, no wavelength given |
| **B, manufacturer product pages** | Fujifilm, Frontier LP5700R/5500R specifications and Frontier LP9700 product page (fujifilm.com) | Fetched 2026-09-28; exposure method quoted below; no wavelength published |
| **C, vendor listings** | minilablaser.com, "Laser Module For Fujifilm Frontier" and "Laser Module For Frontier 7XXX Series" | Fetched 2026-09-28; aftermarket replacement parts |
| **traced chart** | The project's trace of the Pro Laser TYPE II spectral-sensitivity chart, peaks | Read from the stored peak fields of the traced Pro Laser TYPE II chart |

---

## 1. What exposes the paper in a Frontier

**The exposure follows a scan.** Nakamura (1999) describes the Frontier 350
as an input scanner, an image processor and a laser printer. A line-type CCD
reads the film in red, green and blue. Custom hardware processes the signal
in real time, and "images are output to silver-halide color paper using a
trio of RGB lasers". The same paper states that Fuji Photo Film developed
"solid-state lasers (for blue and green) using its own technologies". The
negative never sits in the paper's light path.

**The built-in blue and green lines are 473 nm and 532 nm.** US 7,598,026 B2
lists its test oscillators in Tables 3 and 10. Two rows carry the entry
"FUJI FILM Frontier Built-in": "Blue SHG 473" and "Green SHG 532". SHG is
second-harmonic generation, the frequency doubling of an infrared solid-state
laser. The same patent states that the Frontier series "uses a semiconductor
laser". One example there remodels the exposure section of a Frontier 350 to
change its wavelengths.

**The red source is a laser diode, placed at 685 nm by inference.** Fujifilm's
report on the Frontier 350/370 (No. 45, §7.1) states that the f-theta lens of its
three-colour laser scanner must perform over 473–685 nm. The lower limit is the
documented blue line, so the upper limit reads as the red line. Section 8.2
of that report names the sources: a laser diode for red, frequency doubling for
green and blue. The Frontier 390 uses the identical laser unit (No. 47, §2.1).
No red row in the patent tables carries the Frontier entry. The red sources listed are
third-party diodes: 685 nm (Mitsubishi ML101J10), 658 nm and 650 nm (Hitachi
HL6501-series), 635 nm (Hitachi HL6314MG) and 780 nm (Hitachi HL7859MG).

**Fujifilm's paper patents use these blue and green lines with several reds.**
The blue line is 473 nm, doubled from a 946 nm Nd:YAG laser pumped by an
808.5 nm GaAlAs diode. The green line is 532 nm, doubled from a 1064 nm
YVO<sub>4</sub> laser. The red line is an AlGaInP diode at 680 nm (Matsushita
LN9R20; US 6,387,609 B1, US 6,703,194 B2), 670 nm (US 5,705,326 A,
US 6,632,596 B2) or 688 nm (US 6,818,388 B2). Source lists in the later
patents add a blue diode at 430–460 nm, a 470 nm blue from a doubled 940 nm
diode, a 530 nm green from a doubled 1060 nm diode, and red diodes at 685 nm
(Hitachi HL6738MG) and 650 nm (Hitachi HL6501MG). Those lists name components
a laser printer may use; they do not describe a Frontier.
The model's 650–688 nm red scenario spans these example and list reds. The
635 nm and 780 nm oscillators in the tables of US 7,598,026 B2 lie outside it.

**The Frontier 330 and 340 change the blue and red sources.** Their blue is a
waveguide frequency-doubled laser at 474 nm (No. 49, p. 26). The Frontier 330's
red is a directly modulated laser diode of unstated wavelength (No. 48, §4.2.1).

**The LP5500, LP5700 and LP5900 take their blue from a laser diode.** Their service
manuals name the lasers R-LD, G-SHG and B-LD (PP3-C1056E, p. 3-45 and 3-46;
PP3-C1069E, p. 19–20). Red and blue are diodes, and green stays frequency-doubled. The
specification page of the first manual lists "solid-state G and B lasers" (p. 1-8).
Neither manual gives a wavelength. The 473 nm line is documented for the Frontier 350
and must not be read into these printers.

**The LP5700R/5500R and LP9700 pages consulted give no wavelengths.** Fujifilm specifies
the Frontier LP5700R/5500R as a "scanning exposure system using RGB lasers"
and the LP9700 as using "direct-modulated semiconductor lasers" for the three
colours.

**The 462 nm and 525 nm figures are aftermarket.** A replacement-parts vendor
lists semiconductor diode modules at 462 nm (blue) and 525 nm (green) for the
Frontier 330/340, 350/370/390, 500 and 550/570/590, and for the LP7000 to
LP7900 series. The listing states no Fujifilm specification.

**The scanner light is a separate set of wavelengths.** It reaches the film and
the CCD; the lasers alone reach the paper. Colour correction sits between the two.
`frontier-negative-to-print.md` records both stages.

## 2. Where the documented lines fall on the paper's sensitivity

The traced Pro Laser TYPE II chart peaks at 479 nm (yellow-forming layer),
550 nm (magenta) and 706 nm (cyan). The built-in 473 nm line sits 6 nm below
the yellow peak and the 532 nm line 18 nm below the magenta peak. The red
candidates in the model's 650–688 nm scenario sit 18–56 nm below the cyan
peak. US 7,598,026 B2, Table 4, reports comparable offsets for its own test
paper. That paper's blue sensitivity maximum lies 7 nm above the 473 nm line
and its red maximum 15 nm above the 685 nm line.

The same patent's scanning test used a 600 dpi pitch and an average exposure
time of 1.7×10<sup>-7</sup> s per pixel on its own test paper. An enlarger
exposes for seconds. No source here states the exposure time behind the Pro
Laser TYPE II datasheet curves, so the patent figure does not transfer to
them. The paper's reciprocity between laser and enlarger exposure times is not
measured here.

## 3. Consequences for this repository

PROJECT.md holds the current position (second RA-4 paper, caveat 1).

- The Pro Laser render exposes the paper at the two documented built-in lines,
  473 nm blue and 532 nm green, plus 685 nm red. The lens range of the Frontier
  350/370 supports that red, and US 7,598,026 B2 pairs a 685 nm diode with the
  two built-in lines (Table 10, oscillator I). Visual comparison also selected
  it. The error budget evaluates 650 and 688 nm red as scenarios with blue and
  green fixed and zero linewidth. That row stays outside the combined totals
  because it has no measured bound.
- Nakamura (1999) confirms that the Frontier exposes from a scan. A
  laser-line kernel through the negative therefore models an RGB laser
  enlarger, and no documented machine does that. No physical print validates
  either this kernel or the Kodak papers' tricolor kernel (a nominal 3200 K
  lamp through three filters).
- The relative line powers are calibrated model parameters. The model balances
  them so a neutral negative at k = 0.22 needs no per-layer trim. Paper
  cross-sensitivity makes those powers affect off-neutral colour too; they
  are not measured Frontier powers.
- The shipped comparison is 473/532/685 against the same paper under 3200 K;
  the alternative red rendering uses 473/532/650. PROJECT.md records the cube
  differences. These compare appearances and do not establish printer
  fidelity.
- All three modelled lines lie inside the negative's measured 400–700 nm
  support. With identical in-band spectra, holding or truncating the unknown
  spectral edges therefore gives the same paper exposure. The missing-band
  term is zero for this kernel.
- The scanner LED bands do not enter the print kernel, because no Frontier
  exposes paper with them. The paper also responds less to them: its cyan-forming
  layer has 0.25 of its peak sensitivity at 651 nm and 0.60 at 685 nm. A trial
  kernel built from the Frontier 330 bands, with the powers balanced and the lock
  re-solved, moves the five Fujifilm stocks by 1.0–2.5 mean ΔE2000 and lowers
  chroma by 7–13%. The change of red wavelength causes most of that shift.
- The 462/525 pair carries tier C support only and does not enter a
  modelled set.

## 4. Open questions

- **The Frontier's built-in red wavelength.** The lens range implies 685 nm for
  the Frontier 350, 370 and 390; no source above names the diode's wavelength
  directly. A Frontier 350/370 service manual is a possible source; its wavelength
  specifications remain unchecked.
- **Which Frontier generation the paper targets.** The Pro Laser TYPE II
  bulletin names the Frontier QL type. No source here states whether that
  generation keeps the 473/532 nm SHG lasers or uses diodes. The printers of the
  Frontier 550, 570 and 590 have a blue diode of unstated wavelength.
- **The apparatus of JP-A 11-88619, FIG. 6.** US 6,818,388 B2 exposes its
  examples on it. Whether it is a Frontier is not obtained.
- **Wavelength and linewidth scenarios.** The red endpoints do not cover
  blue/green wavelength uncertainty, finite linewidth, machine generation or
  the difference between a digital printer and the modelled laser enlarger.
- **Reciprocity at laser exposure times.** The exposure time behind the
  datasheet's laser-exposed characteristic curves is not published. The one
  figure found, 1.7×10<sup>-7</sup> s per pixel, belongs to the patent's
  scanning test. How per-layer speed and contrast change at enlarger exposure
  times is not published for this paper.
