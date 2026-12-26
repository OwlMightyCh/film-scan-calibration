# From negative to print in the Fujifilm Frontier

Collected 2026-12-25. A Frontier is Fujifilm's digital minilab: developed film
goes in, a colour print or an image file comes out. This note follows a colour
negative through the machine, stage by stage, from what Fujifilm published. It
then sets the machine beside this project's digital minilab route (PROJECT.md,
"Digital minilab route"). The laser wavelengths and the paper's sensitivity have
their own note, `frontier-laser-exposure.md`.

**Headline finding: a Frontier print is a processed scan exposed on colour paper.
The later scanners read the negative in narrow LED bands. Automatic setup corrects
each frame, curves and tables make its colour, and three lasers expose the paper,
which a printed and measured calibration keeps on target. Fujifilm published this
structure in parts, for different models, with the LED curves of two of them and
the aims of the colour design. It published no value of the curves or tables.** A
model can therefore follow the structure. It cannot reproduce the finished print or
scan.

---

## 0. Provenance and confidence

| Tier | Source | Status |
|---|---|---|
| **A, manufacturer research reports** | *Fujifilm Research & Development* No. 45 (2000), p. 35, Frontier 350/370; No. 47 (2002), p. 24, Frontier 390; No. 48 (2003), p. 15, Frontier 330; No. 49 (2004), p. 19, Frontier 340E | Japanese text of the four articles read; statements here are translated paraphrase. Block diagrams read from the page image; LED curves traced from the vector figures of No. 49, p. 21 |
| **A, manufacturer conference paper** | H. Nakamura (Fuji Photo Film), "Digital Image Processing for the Frontier350 Digital Minilab", IS&T PICS Conference 1999, p. 96 | Full text read from the PDF text layer |
| **A, manufacturer instruction manual** | Fujifilm, *Film Scanner Connection Software for SP-3000, Condition Setup and Maintenance*, PP3-B1271E2, second edition, undated | Third-party upload; text of the condition setup, scanner and specification pages read, p. 26 also as page image. It refers to a separate *Operating Instructions* volume for paper condition and image export, not obtained |
| **A, patent embodiments** | Fuji Photo Film, US 6,665,434 B1 (priority 1999-03-11) and US 6,898,300 B1 (priority 1999-10-29) | Descriptions of the system read in the Google Patents text. They describe a Fujifilm laboratory system of the same period and never name the Frontier |
| **A, patent text** | US 7,598,026 B2, Fuji Photo Film | Names the Frontier 350 for the processing times quoted in §6; further use in `frontier-laser-exposure.md` |
| **A, manufacturer service manual** | Fujifilm, *Service Manual, Digital Minilab Frontier 550/570, SP-3000, LP5500/LP5700*, PP3-C1056E, first edition | Whole text searched; specification, scanner, laser, calibration and circuit pages read. Pages cited as printed. It gives no wavelength, spectral curve or bit depth |
| **A, manufacturer service manual** | Fujifilm, *Service Manual / Parts List, Frontier 590, SP-3000, LP5900, Supplement*, PP3-C1069E | Whole text searched; specification and laser pages read. It covers the printer |
| **A, manufacturer service manual** | Fujifilm, *Service Manual, Digital Minilab Frontier 570*, PP3-C1053E | Third-party upload, read in part: title page, contents and sections. No wavelength found in the parts read |
| **B, manufacturer product pages** | Fujifilm, Frontier SP500 and Frontier LP5700R specifications (fujifilm.com) | Fetched; neither page names a complete scanner and printer pair |
| **C, forum chart** | "Fuji Frontier SP3000", posted by Nate Weatherly, [discuss.pixls.us, topic 20271, post 13](https://discuss.pixls.us/t/input-color-profile-to-use-for-negatives/20271/13), 17 September 2020 | Image traced. The post names no measurer, instrument or original document |
| **C, printer profiles** | `Fuji_Frontier5-sRGB_CA-DPII_v3a` and `Fuji_Frontier-PD_CA-HD_v3a`, same post | Tables read and compared. ICC output profiles dated 11 November 2008; the copyright text names Fujifilm and Argyll CMS. Printer, instrument and maker unconfirmed. Not redistributed |

No single model is documented from end to end. Each stage below names the model
its source describes, and the chain of §1 is assembled from several. The patents
show how Fujifilm built such a system; a detail that rests on them alone is marked
so. Figures in §2, §6 and §8 that compare tables, dyes or bands are model
calculations of this project, defined where they stand.

---

## 1. The chain at a glance

| Step | What happens | Best source |
|---|---|---|
| 1. Prescan | the film is read once at low resolution | No. 45, §4.1; PP3-C1056E, p. 3-94; US 6,665,434 |
| 2. Setup | grey balance, print density, contrast and sharpness are computed for the frame | Nakamura (1999) |
| 3. Judging | the operator sees a simulated print and may correct it | No. 47, §3; US 6,665,434 |
| 4. Fine scan | the film is read again at the resolution of the print | No. 45, §4.1; US 6,665,434 |
| 5. Density | the sensor signal is corrected and converted to density | PP3-C1056E, p. 3-141 (SP-3000); US 6,665,434; US 6,898,300 |
| 6. Colour and tone | curves, a matrix and a 3D table make the colour | No. 45, Fig. 2 (350/370); Nakamura (1999) |
| 7. Local work | dodging, grain control, sharpening, retouching | Nakamura (1999); No. 48, §4.1 |
| 8. Exposure | three laser beams write the picture on colour paper, through the printer's own calibration | No. 45, §7 and §8; PP3-C1056E, p. 1-8 |
| 9. Paper processing | development, bleach-fix, rinse, drying | No. 49, §5 and §7 |

**The negative never touches the paper's light path.** Every print is made from the
scan's numbers. An image file leaves the chain before step 8, through a colour
conversion of its own (§7).

**The models differ in their parts.**

| Model | Housing | Scanner light | Sensor | Source |
|---|---|---|---|---|
| Frontier 350/370 | separate input and output units | halogen lamp | three-line CCD, 5,000 pixels per colour, pigment filters | No. 45, §2.2, §3 |
| Frontier 390 | separate units: SP2500 input, LP2500P output | 400 W halogen lamp | as the 350/370, clocked faster | No. 47, §2.2, §3 |
| Frontier 330 | one cabinet | LED | area CCD, 3.2 million pixels, pixel shifting | No. 48, §2.2, §4.1 |
| Frontier 340E | one cabinet, the platform of the 330 | LED, with a shorter red | as the 330 | No. 49, §2, §3.1 |
| SP-3000, in the Frontier 550/570 (LP5500/LP5700) and 590 (LP5900) | separate scanner and printer | red, green, blue and infrared LEDs, held at temperature by a heater | black-and-white area CCD, pixel shifting in two directions | PP3-B1271E2, p. 13, 46; PP3-C1056E, p. 1-8, 3-103, 3-138 |

SP names the scanner and LP the printer. The first Frontier of 1996 comes before
these models, and no source here describes its scanner.

## 2. The scan

**The film is read twice.** Film moves faster or slower for the prescan and the
fine scan, and also with the density of the film (No. 45, §4.1). In the patents
the prescan runs under one fixed condition that keeps even the thinnest negative
from saturating the sensor. It then sets the light and the exposure time of the
fine scan for each frame, so the sensor saturates just below the frame's own
minimum density. Each of the three colours of the Frontier 350's CCD has its own
electronic shutter, which fits the scan to films of different balance and density
(No. 45, §3.3).

**The SP-3000's sensor sees no colour.** The manual lists a "Black and white area
Honeycomb CCD" (PP3-B1271E2, p. 13). The LEDs separate red, green and blue, so the
colours must be read one after another. Each colour's band is the LED's emission
times the transmission of the optics and the response of the CCD. No source here
gives the last two. The report on the Frontier 330 states up to four shifted
exposures for each colour on the whole sensor (No. 48, §4.1.1), which fits the same
way of reading. The halogen models use white light and a filtered three-line sensor.

**Pixel shifting raises the resolution.** In the Frontier 330 a piezo mechanism
shifts the sampling points between exposures (No. 48, §4.1.1 and Fig. 5). One exposure gives 1448 × 2172 pixels, two give 2048 × 3072 and four give
2896 × 4344. The signal is digitised at 12 bits, then corrected (No. 48, §4.1). A
fault of the SP-3000's shift mechanism lowers the resolution of prints larger than
4R (PP3-C1056E, p. 3-101), which suggests that smaller prints do without the shift.

**The Frontier 330 was the first of the series to scan with LEDs** (No. 48,
§4.1.2). The report gives the reasons as low heat, low power, small size and no
lamp to replace. A Peltier element holds the LED temperature, because the
wavelength drifts with it. The SP-3000 has a heater and a temperature sensor on its
light source, and its error text for a failing control warns that "the color of the
printing may vary a little" (PP3-C1056E, p. 3-92, 3-103). A diffusion box evens the
light (PP3-B1271E2, p. 13).

**The scanner measures itself.** The SP-3000 corrects the dark level, the evenness of
the light for each film carrier, and the CCD's defective pixels. The operator runs
this scanner correction among the pre-operational checks (PP3-C1056E, p. 3-92, 3-141).

### The colour of the scanning light

**Fujifilm published the LED curves of the 330 and 340.** The curves in No. 49,
p. 21, peak at 463 nm (blue), 531 nm (green) and 651 nm (red, Frontier 330) or
636 nm (red, Frontier 340). Their half-height bands are 453–474, 515–551, 639–662
and 627–643 nm. The two figures of that page agree within 0.033 of peak. The
figures show emission.

**A forum chart shows the SP-3000's light.** Its bands peak at 464, 537 and
630 nm, with half-height bands of 455–476, 522–558 and 622–638 nm. Each band is
scaled to its own peak. Both the blue and the green curve keep a faint floor:
0.008 to 0.012 of peak in blue and 0.012 to 0.016 in green from 650 to 700 nm.

These floors look like the background of the measurement. Four features point there:

- Green and blue coincide at both ends of the chart: within 0.0001 of peak from 380 to
  420 nm, where both rise from 0.0045 to 0.0103, and within 0.0005 from 720 to 730 nm,
  where both fall to 0.007. Two different LEDs share no such curve.
- At 400 nm, 137 nm short of its peak, green stands at 0.0066 of peak. This project's
  green LED, measured, holds 0.0001 at the same distance.
- The blue curve is almost level from 580 to 680 nm: median 0.0103 of peak, range 0.0088
  to 0.0114. This project's blue LED holds 0.0010 to 0.0016 at the same distances.
- Red stands on 0.0004 up to 440 nm and near 0.003 from there to 590 nm. One absolute
  background gives a lower level on a stronger LED, because each curve is scaled to its
  own peak. The choice between the two red levels moves colours by 0.06 to
  0.08 mean ΔE2000.

No source states the background, so this reading is an inference. Its size is open too.
Green stands 0.0048 above blue from 650 to 714 nm, which can be background or light of
the green LED. The engine subtracts each curve's own level. With blue's level on both
curves, colours move by 0.3 to 0.4 mean ΔE2000; with the lower level of the chart's ends,
0.0069, on both, by 0.9 to 1.1, and chroma falls to 0.94–0.95 times. Green keeps a real
shoulder towards 610 nm.
The manual gives the number of LEDs, 64 red, 40 green, 50 blue and 144 infrared
(p. 13). Neither that manual nor the two service manuals read in full text gives a
wavelength.

**The red moved to shorter wavelengths for reversal film.** The transmittance of
two reversal films differs strongly at the 330's red and little at the 340's. The
change lets one setting serve more reversal stocks (No. 49, §3.1).

**The orange mask enlarges small tails.** On the five Fujifilm stocks the mask
passes 3.3 to 7.2 times more light at 630 nm than at 464 nm. With the SP-3000
chart as drawn, the share of the blue signal that comes from 600 to 700 nm rises from 3%
without the mask to 10–16% with it. With the level floor subtracted it is 0.1–0.2%
behind the mask. The dyes of a picture add to this where they
absorb most of the blue light. The calculation takes each stock's traced base density
over 400–700 nm and a flat sensor; §8 gives the effect of other sensors.

## 3. From signal to density

**The SP-3000 converts its scan to density.** Its software reports a fault when "the
density conversion is set to OFF during scanning" in a fine scan (PP3-C1056E,
p. 3-141). The patents show such a step in detail. In US 6,665,434 the signal is
corrected for the dark level, converted by a logarithm, corrected for uneven light,
and freed of defective pixels. US 6,898,300 places the corrections before the
logarithm. Both keep the prescan and the fine scan as density data. The report on the
Frontier 330 lists digitising, correction and image processing without naming a
density step (No. 48, §4.1).

**The scale belongs to the scanner's own bands.** No source here mentions a
conversion to Status M or another standard density. The colour tables carry that
burden: when LEDs replaced the halogen lamp of the earlier models, the spectral
response changed and the reproduction tables had to be optimised again (No. 48,
§4.1.6). A table therefore belongs to one light source.

## 4. Automatic setup, frame by frame

**Grey balance comes first, print density second.** Nakamura (1999) gives this
order. Setup also derives contrast and sharpness. It starts from the prescan and
the type of film.

**Two errors of colour are treated apart.** US 6,665,434 separates the bias of
film and processing from the bias of the scene's light. No. 45, §5.2.1, states the
aim for the Frontier: the correction rests on information from the whole order and
corrects more strongly in scenes under an unusual light. The illuminant of a scene
is therefore partly removed.

**Faces weigh heavily in the density.** The Frontier 350 adds the search for faces and
the removal of backgrounds to the density correction of Fujifilm's analogue machines
(No. 45, §5.2.1). In a frame with a person the face stands for the main subject, and
the other image areas still count (Nakamura 1999). Nakamura reports that faces are
the main subject in about 75% of frames and in about 90% of the rejected ones. Print
acceptance rose by more than 4% against Fujifilm's conventional minilab, by
Fujifilm's own criteria.

**The SP-3000 can run without the automatic corrections.** It offers four levels of
correction for negatives (PP3-B1271E2, p. 26):

| Level | Tone correction | Colour and density correction | Hypertone |
|---|---|---|---|
| Full Correction | yes | yes | on |
| Tone Fixing | no | yes | off |
| L-CORR | not stated | low | off |
| Condition Confirm | no | no | off |

Condition Confirm switches off these three corrections. The table says nothing of the
exposure of the fine scan, which may still follow the prescan. Section 9 returns to it.

## 5. Tone, colour and local processing

**A 3D table closes the colour processing.** The block diagram of the 350/370 shows a
matrix followed by a 3D table (No. 45, Fig. 2), and the Frontier 390 keeps a 3D table
(No. 47, Fig. 7). Nakamura (1999) names tone curves and 3D tables as what determines
the colour of the 350. US 6,898,300 gives the task of each: curves and matrix set
colour, density and gradation, and a last conversion, for example a 3D table, fits
the picture to the printer or to a file. The monitor has a conversion of its own. No
source here describes the tables of the SP-3000.

**Fujifilm states what the design aims at** (No. 45, §5.2.3):

- the tone of greys and skin starts from the negative and paper system;
- skin holds more colour in the highlights;
- colour is designed to be faithful to the scene, above all in blue-green, green and
  yellow-green.

**The look is a print's tone with corrected colour.** That is this note's reading
of those three aims. The machine removes part of what paper would do to a scene's
colours and keeps the paper's way with greys.

**Local processing follows the picture.** "Hyper Tone" is automatic dodging: it
compresses the large, soft differences of brightness and leaves detail alone.
"Hyper Sharpness" sharpens edges while it holds back grain. Lens correction, red-eye
removal and the removal of dust and scratches act on parts of a frame. A fixed table
cannot reproduce them.

**A laboratory adds its own settings.** The SP-3000 keeps 65 sets of conditions for
each input type (PP3-B1271E2, p. 26–28). A set holds the correction level, seven tone
choices, Hypertone for highlights and shadows, sharpness, grain control, saturation
from −9 to +9, six gradations and a "Bright Mode". Two laboratories with one scanner
model can therefore deliver different colour from the same negative.

**The operator judges a simulation.** The monitor picture is the prescan, processed
with the conditions of the coming print (US 6,665,434). Its colour balance is set by
eye: the operator makes a print without corrections, then changes the picture on the
monitor until it matches (PP3-B1271E2, p. 23). The corrections themselves are steps
of cyan, magenta, yellow and density. The Frontier 390 shows six frames at a time
for judging and three in its high-speed mode (No. 47, §3).

## 6. Exposure and paper

**Three laser beams write the print line by line.** In the Frontier 350/370 a
polygon mirror and an f-theta lens sweep the beams across the paper at 300 dpi,
while the paper moves at 80 mm/s (No. 45, §6.1.2, §7). The picture data pass through
a tone stage and a digital-to-analogue converter to the modulators (No. 45, §8.2).
Red comes from a laser diode, green and blue from frequency-doubled lasers.

**Later printers changed the lasers.** The Frontier 330 modulates its red diode
directly, and a waveguide laser supplies the blue (No. 48, §4.2.1). The LP5500, LP5700
and LP5900 take blue from a laser diode and keep a frequency-doubled green
(PP3-C1056E, p. 3-46; PP3-C1069E, p. 19–20). Modulators serve blue and green, and red
is driven directly (PP3-C1056E, p. 10-13). These printers write 300 dpi with lines at
600 dpi, on paper moving at 100 mm/s (p. 1-8). `frontier-laser-exposure.md` gives the
wavelengths and their evidence.

**A calibration print closes the loop.** The machine prints a pattern, measures it with
a densitometer and corrects itself. The Frontier 340E has a new instrument, the AD200,
and a new pattern, which cut the reading from 100 seconds to less than half (No. 49,
§4.2). The LP5500 and LP5700 carry the AD300 and call the calibration semi-automatic
(PP3-C1056E, p. 1-8). Their setup belongs to the paper: each magazine is registered
with one of nine paper types, A to I, and the setup is repeated when the emulsion
number changes (p. 3-45, 6-6). The printer applies the gradation to the incoming
picture itself (p. 10-13).

**The chemistry has its own check.** A control strip, processed among the
pre-operational checks, shows whether the baths are in order (PP3-C1056E, p. 6-6,
6-67). The calibration print measures the lasers, the paper and the baths together.
The sources do not give the patches of the pattern, the target densities or the way
the correction is computed.

**The print is a silver-halide colour print, developed in the machine.** The
Frontier 330 lists the paper type CLP01 and the chemistry CP-48S (No. 48, Table 1).
Two sets of chemicals are documented:

| | CP-48S | CP-49E |
|---|---|---|
| Developer bath | 38.5 °C | 45.0 °C |
| Baths after it | 38 °C | 40 °C |
| Dry paper in to dry print out | about 3 min 40 s (Frontier 330) | 1 min 40 s (Frontier 340E); 116 or 82 s (LP5500, LP5700, LP5900) |

Source: No. 49, §5.1 and §7; No. 48, Table 1; PP3-C1056E, p. 1-8; PP3-C1069E, p. 6.
The Frontier 350 starts development about 10 seconds after exposure and develops for
45 seconds (US 7,598,026 B2).

**The dyes form in the paper.** The lasers only decide how much of each dye the
paper makes. The colours a print can reach are those of its three dyes, whatever the
processing asks for.

**Two printer profiles name the Frontier and its papers.** One names Crystal
Archive DP II, the other Crystal Archive HD. The figures below are predictions of
these profiles, whose origin is unconfirmed, in CIELAB relative to the paper white
under D50. The dye comparison solves the three dye amounts for each colour of a
13-step grid of the profile's input.

- The Type CA dyes of the minilab route make 97.4% (DP II) and 98.0% (HD) of the
  profile colours above L\* 8 within 1 ΔE2000. The largest misses are 2.6 and 2.5.
- The strongest green, within 8° of hue 135° at L\* 35 to 65, has a chroma of 75 and
  76 in the profiles. The Type CA dyes reach 79 there.
- Black lies at L\* 4.5 (DP II) and 7.6 (HD). The minilab tables end at 4.9 to 5.4.
- The DP II profile keeps greys within a chroma of 0.5 and prints a mid grey of
  sRGB 0.5 at L\* 55, against 53 in sRGB. On the grey axis the profile follows
  the file closely.

## 7. Prints and files

**Files and prints share the setup and the colour design, and part at the end.** No. 45,
§10.2, sets as aims a common sRGB colour space for connected devices and assured colour
in the print, and keeps Fujifilm's image processing hidden inside the system. The same
report describes a service that writes scanned film to CD-R. In US 6,898,300 the last
conversion fits the picture either to the printer or to a file. A print then passes the
printer's gradation, its calibration and the paper.

**"Frontier look" can mean two things:** a laser print on colour paper, or a
file that never met paper. Both carry the setup, the colour design and the
laboratory's settings. Each has its own last conversion, and only the print is made of
the paper's dyes. A comparison has to say which one it uses, and under which
correction level it was scanned.

## 8. Consequences for this repository

| Stage of a Frontier | Minilab route |
|---|---|
| LEDs and a black-and-white sensor read the negative (SP-3000) | this project's own scanner: measured RGB light through the camera's sensitivity. Option: the SP-3000 chart, its level background subtracted, with a flat sensor response |
| density of the scanner's own bands | the same: density through the bands of the chosen light, orange mask included |
| automatic setup per frame | absent; exposure, balance and the scene's light stay with the user |
| tone curves | replaced by the tone of a straight print on Crystal Archive DP II, from the paper's characteristic curves |
| matrix and 3D table | absent from the table; a matrix fitted to the roll's own ColorChecker can stand in |
| dodging, sharpening, grain, retouching | absent |
| laser exposure of the paper | in the tone only; one curve per channel leads to dye amounts |
| calibration print | absent; the neutral scale is exact by construction |
| dyes of the paper | modelled with the Crystal Archive Type CA trace |

- **The default tables keep the minilab's structure and none of the Frontier's scan
  data.** The scan they model is the one the user makes, and its light is measured.
- **The SP-3000 tables replace that scan with a computed one on weaker data.** The
  light comes from a chart of unknown origin. They show the direction in which this
  light moves the colours.
- The choice of light changes the plain table. Against the default tables, the
  Frontier 330 bands move colours by 1.8 to 2.9 mean ΔE2000 and the SP-3000 bands by
  1.5 to 2.8. The SP-3000 bands lower chroma to 0.90–0.95 times. With the background
  left in, the colours of the SP-3000 tables move by 2.4 to 2.9 and chroma falls to
  0.76–0.83 times that of the default tables. The sample is that of PROJECT.md, "Digital minilab route": 4,000
  colours per stock, five stocks.
- **The unknown sensor matters too.** A constant factor on a band cancels, because the
  scan density is taken against the film base. The slope inside a band and the weight
  of its shoulders remain. The table shows how far other responses move the SP-3000 tables,
  on the same sample.

  | Response at 650 nm, 464 nm = 1 | Shift, mean ΔE2000 | Red share of the blue signal | Chroma against the default tables |
  |---|---|---|---|
  | 0.3, falling evenly | 0.5–0.6 | below 0.1% | 0.90–0.95 |
  | 0.63, a monochrome camera, chart read as photon flux | 0.2 | 0.1% | 0.90–0.95 |
  | 0.88, the same camera, chart read as power | 0.1–0.2 | 0.1–0.2% | 0.89–0.95 |
  | 1, flat: the shipped tables | – | 0.1–0.2% | 0.90–0.95 |
  | 1.4, constant quantum efficiency, chart read as power | 0.2 | 0.2–0.3% | 0.89–0.95 |
  | 2, rising evenly | 0.4–0.5 | 0.2–0.4% | 0.89–0.94 |

  The camera is the QHY600M of `data/sensors/`, a modern back-illuminated CMOS. The
  CCD of the SP-3000 is older and of another kind, and may rise towards red. The even
  slopes are chosen to show the size of the effect; they are no bounds. The chart does
  not say whether it plots power or photon flux. In every case the SP-3000 tables stay
  below the default ones in chroma. How far below is not known.
- The blue band of this project's light has no red tail that matters: 0.02% of its
  signal behind the mask of Fujifilm 400 comes from beyond 600 nm.
- The fitted matrix shares one aim with Fujifilm's processing, colour faithful to
  the scene. Its values come from one chart and carry nothing of Fujifilm's.
- The route therefore carries the name minilab and makes no claim to match a
  Frontier print or an SP-3000 file.
- The tone of the route comes from a model of another machine: laser light through
  the negative onto the paper, which no source here documents
  (`frontier-laser-exposure.md`, §3).

## 9. Open questions

- **The fixed colour of a file.** A chart photographed at several exposures and scanned
  on an SP-3000 under Condition Confirm would show the whole step from negative to
  file, with the three automatic corrections off by the manual's table. The negative's
  spectral density must be measured on the same patches. Each frame needs clear film
  base and a grey scale, because the exposure of the fine scan may still change. Film
  channel, tone, gradation, saturation, Bright Mode, colour and density keys,
  sharpness, grain control and retouching must be fixed and noted, and no patch may
  clip in the file. The result would join scanner bands, tone and colour in one
  mapping. It would not separate a matrix from a table, and it would not show the
  printer's conversion or the paper. No such set is in hand.
- **The origin of the SP-3000 chart.** A measurement of the light with a stated
  instrument would settle the peaks and the background. The service manuals refer to a
  volume, *Frontier 570, Principle of Operation*, PP3-C1052E, that was sought and not
  obtained.
- **The spectral response of the CCD and the optics.** With the background
  subtracted, the responses of §8 move colours by 0.6 mean ΔE2000 at most.
- **The calibration of the printer.** The patches and the target densities are not
  stated. The *Operating Instructions* volume, which holds the paper condition setup,
  was sought and not obtained.
- **The paper of the first machines.** No. 45 cites a report on the paper made for
  the Frontier (*Fujifilm Research & Development* No. 42, 1997, p. 1). It was not
  found.
