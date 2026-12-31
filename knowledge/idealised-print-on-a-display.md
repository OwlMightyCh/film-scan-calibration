# An idealised print on a display: where its shadows are lost, and a toe ahead of the paper

Collected 2026-12-28. This note asks why a print computed from datasheet curves
looks too black on a display, which corrections can bring its shadow detail back,
and what the project's shadow node takes from the toe of ACEScct. It also gives the reason why the print
tables subtract the paper's black. The node is
called Print Shadows. It is the last step ahead of the print table on every C-41
chain (PROJECT.md, "Darkroom controls").

**Headline finding: the detail is lost in the paper's own curve, ahead of the
display. On the model, Endura Premier stops separating neutral tones about 2.9
nominal stops under mid-grey, while the Portra 160 negative still carries density
differences down to about 4.3. A correction applied to the finished print can raise
its black, and it cannot restore a difference the paper has already removed. The
project therefore eases the negative's deep shadows into the range the paper still
separates, with a curve that has the form of ACEScct's toe.**

Four findings qualify it.

- The curve and ACEScct belong to one family. Below its join, ACEScct is linear in
  light raised to the power 1. The node is linear in light raised to the power
  0.66, 0.26 or 0.35, according to the paper (§4).
- The strengths follow a rule, and the rule is a choice. It borrows a shadow point
  from a standard for black-and-white paper. The result was then accepted by eye
  (§5). **No measurement supports the rendering, and no paper behaves this way.**
- The level of the modelled black is not unusual for a print. The ICC reference
  print is darker (§1). What the display shows is a compressed shadow scale without
  the light that a real print reflects.
- The shipped tables subtract the paper's black below mid-grey, so that the shadows use
  the display's lowest code values. That step stretches the differences the paper still
  prints. It restores none that the paper has removed, so the node stays necessary (§3).

---

## 0. Provenance and confidence

| Tier | Source | Status |
|---|---|---|
| **A, primary standard** | ISO 6846:1992, *Photography – Black-and-white continuous-tone papers – Determination of ISO speed and ISO range for printing*, second edition | Text layer of a hosted copy read at the introduction, the definitions, §5.6 and §6.2 |
| **A, primary standard** | ISO 6846:1983, first edition | Text layer of a hosted copy read at the introduction, §6.2 and Annexes A and B |
| **A, primary standard** | A.M.P.A.S. S-2014-003 (ACEScc) and S-2016-001 (ACEScct) | Formulas as recorded, with their verification, in `aces-system-and-encodings.md` |
| **A, committee draft** | ISO/CD 18619, *Black point compensation*, 2013, published by the ICC as its final approved version | Read in full; the quoted mapping is §4.2.6 and §4.2.7 |
| **A, primary standard** | ISO 18619:2015, *Image technology colour management – Black point compensation* | Free preview read: introduction, scope and definitions. Its mapping clause was not obtained |
| **A, standards body** | International Color Consortium, "The Perceptual Reference Medium gamut (PRMG)", web page | Read in full |
| **A, standards body** | ICC White Paper 3, *ICC Recommendations for Color Measurement*, June 2021 | Read at the passages on veiling glare; it quotes ISO 22028-1 for the definition |
| **A, patent** | US 5,300,381 A, *Color image reproduction of scenes with preferential tone mapping*, Eastman Kodak | Background and claim 1 read as Google Patents text, the detailed description in part; the figures were not read |
| **B, manufacturer sheet** | Kodak, *LAD for KODAK Color Negative Film* | Read in full |
| **C, vendor page** | JVKE, "Kodak 2383 print LUTs (free)", embr.jvke.us | Read in full; practice only |
| **model calculation** | Every figure marked *computed here* | Defined below |

**Computed figures.** The inputs are the shipped Display P3 print tables (65 nodes
per axis, tetrahedral interpolation) at the model state of 2026-12-29, shipped cube
manifest SHA-256 `ae1537445d6cc611…`. The shipped tables subtract their paper's black (§3), and
this note reads them in two ways. **As shipped** is the table as a viewer sees it: the second table of
§3, the display figures of §5, and §6 and §7. **Paper model** is the same table with the black added
back from its header: §1, §2, the first table of §3, and the densities and strengths of §5. The neutral
figures of the paper model are exact, because no neutral was clipped. L\* is relative to the display white, and the
paper base prints at or just below that white. Input is normalised balanced Status M density,
k = OD / 3.30, with mid-grey at k = 0.22. A **nominal stop** is 0.0494 in k, or
0.163 D: the slope of a negative's straight line. Inside the film's toe, one nominal
stop spans more than one stop of exposure. Neutral means equal k in the three
channels. The film's black is the least mean k of the stock's published neutral
series. It lies slightly below zero for Fujifilm 400, and the chain clips it at
k = 0, or 4.5 nominal stops.

These are properties of the model. The project holds no measured print
(PROJECT.md, Known limitations).

---

## 1. What the print model leaves out

The print tables apply a paper's published curves and dyes to the negative. They
add no enlarger flare, no light reflected from the print's surface and no viewing
surround (PROJECT.md, "Digital minilab route" and the caveats of the print branch).

**A viewed print adds light to its own black.** ICC White Paper 3 quotes ISO
22028-1 for veiling glare: "light, reflected from an imaging medium, that has not
been modulated by the means used to produce the image". Such light is nearly the same
over the whole print. It is a small part of a white and a large part of a black. The
White Paper also states that light booths "typically result in higher levels of
veiling glare" than the 0:45 and 45:0 measuring geometries. A paper's published
density curve comes from a measuring instrument. It can therefore describe a darker
black than a viewer sees.

**The modelled black is still an ordinary print black.** Endura Premier's table ends
at L\* 4.8, or 2.27 D above the paper base (*computed here*). The ICC's Perceptual
Reference Medium is "a high quality virtual photo print medium" with a white of 89%
reflectance and a darkest colour of 0.30911%. Relative to its own white, that black
is L\* 3.1. The depth of the black alone does not explain the impression of lost
shadows.

**Prints compress their shadows by nature.** Kodak's patent describes the tone scale
of conventional film and paper as an amplified mid-tone range "with a compression of
the shadow and highlight information", and calls the effect "a degree of harshness".
It names an electronic remedy: scan the negative, transform the signal, then print.
Its preferred limits cover scene densities from 0.60 to 1.45. The upper end is about
2.3 stops under 18% grey, and the deep shadows of this note lie below it. The patent
supports the order of operations and supplies no coefficient.

## 2. Where the shadows are lost

*Computed here*, paper model, neutral ramp, Gamma 1.00, without the node:

| Stock and paper | L\* gained per stop at 1, 2, 3, 4 stops under grey | Falls below 1 L\* per stop at | Film's black lies at |
|---|---|---|---|
| Portra 160, Endura Premier | 19.2, 6.6, 0.0, 0.0 | 2.9 stops | 4.3 stops |
| Portra 800, Endura Premier | 19.2, 6.6, 0.0, 0.0 | 2.9 stops | 3.8 stops |
| Portra 160, Portra Endura | 16.7, 9.4, 4.0, 0.9 | 3.8 stops | 4.3 stops |
| Portra 800, Portra Endura | 16.7, 9.4, 4.0, 0.9 | 3.8 stops | 3.8 stops |
| Fujifilm 400, minilab | 16.4, 7.3, 2.7, 0.8 | 3.5 stops | 4.9 stops |

The two Portra stocks give the same values because the scale is density and the
paper is the same. The distance between the last two columns is density that the
negative holds and the paper barely shows. For both Portra stocks it is wider on
Endura Premier, the Kodak paper with more contrast. The two Kodak papers end at almost the same black, L\* 4.8
and 5.7 on Portra 160. They differ in how early they reach it.

The shipped tables lose the detail at the same places: 2.9, 3.8 and 3.5 stops for the three papers in the
order of the table. Subtracting the black makes the tones above those points steeper. On Portra 160 and Endura
Premier the gain is 22.2 and 7.1 L\* per stop at 1 and 2 stops, and it is still 0.0 at 3.

Kodak's LAD sheet gives the same point a name in a scene. A typical black reflects
2.5 percent. The unlit background, which leaves the negative at D-min, is the
"absolute black in typical scene".

## 3. What a correction after the print can do

**A constant added to the print is black point compensation.** The ISO committee
draft maps a source black to a destination black by

```
XYZ_dst = scale × XYZ_src + (1 − scale) × W
```

with W the white point. Adding a uniform light to a print and restoring its white
has the same form. Black point compensation is meant to keep shadow detail when two
media reach different blacks, and it does so where the source still holds the
detail.

**It cannot separate two tones that the paper has printed alike.** The map is a
straight line in luminance. Equal inputs stay equal. With a raised black its slope
is below 1, and L\* rises more slowly at a higher luminance, so every difference in
L\* becomes smaller.

The next table sets five treatments to the same film black, L\* 7.1 for Portra 160
on Endura Premier (*computed here*, paper model, Gamma 1.00 except where stated):

| Treatment | +1 stop | grey | −1 | −2 | −3 | −4 | film black | −3 to −4 |
|---|---|---|---|---|---|---|---|---|
| Print as computed | 77.1 | 49.5 | 22.2 | 8.0 | 4.8 | 4.8 | 4.8 | 0.0 |
| Constant light, 0.25% of white | 77.2 | 49.8 | 23.0 | 10.0 | 7.1 | 7.1 | 7.1 | 0.0 |
| Lower Gamma, 0.50 | 64.2 | 49.5 | 34.8 | 22.2 | 13.4 | 8.0 | 7.1 | 5.4 |
| Print lighter, +0.106 k | 88.8 | 88.8 | 80.3 | 53.9 | 25.6 | 9.2 | 7.1 | 16.4 |
| The node | 77.1 | 49.5 | 24.5 | 13.6 | 9.2 | 7.4 | 7.1 | 1.8 |

- The constant gives the black its level and leaves the last two tones identical.
  This is haze.
- Gamma and exposure do bring the detail back, because they act on the negative.
  Their price is the whole picture. Gamma 0.50 flattens every tone, and the
  exposure change prints mid-grey at L\* 88.8.
- The node returns part of the separation and leaves mid-grey and lighter tones
  where they were.

On papers with a longer scale the gain is smaller. The separation from −3 to −4
stops grows from 2.2 to 3.0 L\* for Portra 160 on Portra Endura, and from 1.7 to 2.3
for Fujifilm 400 on the minilab table.

**Subtracting the paper's black is the opposite step, and it keeps every grey apart.** The same map with a
destination black of zero has a slope above 1, so every difference in luminance grows a little and
every difference in L\* near black grows more. A straight line to white would also darken mid-grey, by
0.5 L\*. The shipped tables therefore fade the subtraction out: a channel Y in linear light becomes

```
Y' = Y − b ((0.18 − Y) / (0.18 − b))²      for Y < 0.18
```

with b the paper's black. Value and slope agree at 0.18, so mid-grey and every lighter tone stay as the
paper gives them. The end at mid-grey is this project's choice. No grey is lost. A saturated dark colour with a
channel below the paper's black has that channel clipped to zero: with the node on, 3.4% of the
printable colours that random dye amounts give on Portra 400 and Endura Premier, 4.9% on
Fujifilm 400 and the minilab table. The
shipped tables apply it, because a display reaches a darker black than the paper and would leave its
lowest code values unused. It brings back no detail by itself, so it needs the node ahead of
the paper. Portra 160 on Endura Premier, as shipped (*computed here*, Gamma 1.00):

| Treatment | +1 stop | grey | −1 | −2 | −3 | −4 | film black | −3 to −4 |
|---|---|---|---|---|---|---|---|---|
| Paper's black subtracted | 77.1 | 49.5 | 20.9 | 3.4 | 0.1 | 0.1 | 0.1 | 0.0 |
| The node, paper's black subtracted | 77.1 | 49.5 | 23.4 | 10.5 | 4.7 | 2.8 | 2.5 | 1.9 |

The two steps do different work. The subtraction alone leaves the last two tones identical, as the paper
does. The node alone separates them and leaves the black at L\* 7.1. Together they keep the separation, and the film's
black prints near the display's black. From −3 to −4 stops the node raises the separation from 2.4 to 3.6
L\* for Portra 160 on Portra Endura, and from 1.8 to 2.6 for Fujifilm 400 on the minilab table.

**The film's black stays just above zero.** With the node on, it prints at codes 28 to 46 of 1023 over all
stocks and papers. Only the print at k = 0 without the node reaches zero, in its lowest channel. The
remaining level comes from the node's lift, which keeps the deepest tones open.

The amount is the lowest channel of the print's black, the same for the three channels. An
amount for each channel would remove the paper's slight blue cast from shadows that the node has
already made neutral, and would leave them warm. A tint that a shadow does carry becomes
stronger: on one Portra 800 chart the chroma of the black patch rises from 3.1 to 3.9. The price is the
paper's own black. This is a choice for a display, like the node.

**The place of the correction follows.** It must act on the negative's density,
where the detail still exists. To leave the rest of the picture alone, it must also
confine itself to the shadows.

## 4. The curve, and what it owes to ACEScct

ACEScc is a logarithm of linear light, so its code value falls without limit as light
approaches zero. ACEScct is the same logarithm down to a join at linear 0.0078125,
4.53 stops under 0.18. Below the join it is a straight line in linear light. Value
and slope agree at the join.

The node treats density as ACEScct treats its code value. With S = 0.205 as the join
and A as the strength, each channel follows

```
k' = k                                    k ≥ S
k' = S − (1 − exp(−A (S − k))) / A        k < S
```

**Both toes are one formula.** On the straight line of the negative, k falls in
proportion to stops. Let s be the stops below the join and g the slope of the
untouched scale per stop. Then both curves are

```
v = v_join − g × (1 − 2^(−p s)) / (p ln 2)
```

Light is proportional to 2^(−s), so v is a straight line in light raised to the
power p. As p approaches 0 the formula returns the logarithm itself.

| Curve | Join, stops under grey | p | Exponential rate per stop, p ln 2 |
|---|---|---|---|
| ACEScc | none | 0 | 0 |
| Node, Portra Endura | 0.30 | 0.26 | 0.18 |
| Node, minilab | 0.30 | 0.35 | 0.24 |
| Node, Endura Premier | 0.30 | 0.66 | 0.46 |
| ACEScct | 4.53 | 1 | 0.693 |

The identity is algebraic. A numerical check over the first 0.2 in k below the join
agrees to 4 × 10⁻¹⁷. It describes real light only where the negative is on its
straight line. In the film's toe, density falls more slowly than stops do.

**What is borrowed is the idea.** ACEScct leaves a logarithm untouched above a join
and eases it towards a floor below. The project uses no constant of ACES. Two
differences are deliberate.

- **The join is higher.** At 4.53 stops under grey these papers are black already,
  so a toe that starts there would change nothing. At k = 0.205 the join lies
  0.30 stop under grey, at L\* 40 to 43.
- **The power is lower.** The strength comes from the distance between film black and
  paper black (§5). A power of 1 would mean A = 14.0 and would lift every paper more
  than the rule asks.

The purposes also differ. ACEScct encodes an image for grading and is undone on
output. The node is a permanent part of the rendering.

**The curve has properties that suit the task.** Its slope is exp(−A (S − k)), which
stays above zero, so no two tones merge or change order in the curve itself. The
slope at the join is 1, so there is no kink; the curvature does change there. At
k = 0 the slope is 0.15 for Endura Premier, 0.48 for Portra Endura and 0.37 for the
minilab.

## 5. Where the strengths come from

**The rule joins two blacks.** For each stock, A places a nominal film black at the k
where the neutral print reaches 0.90 of its maximum density. Each paper takes the
median over its stocks.

| Paper | A | Range over the stocks |
|---|---|---|
| Endura Premier | 9.23 | 8.33 to 9.70 |
| Portra Endura | 3.63 | 1.96 to 3.89 |
| Minilab, both scanners | 4.89 | 3.95 to 6.24 |

One value for each paper is a simplification for use. The spread over the stocks is
real, and widest in proportion on Portra Endura.

**The 0.90 is borrowed from a neighbouring field.** ISO 6846 defines the exposure
range of a black-and-white paper between a highlight point, 0.04 above minimum
density, and a shadow point S. It says that the two points "generally correspond" to
the smallest and largest exposures the paper receives from an average negative in a
good print. The shadow point thus marks where a printer of black-and-white paper
expects the deepest useful tone. No source found extends the definition to colour
paper.

**The two editions define S differently.** The first edition takes 0.90 of the *net*
maximum density above base plus fog. The second takes 0.90 of the maximum density. The
project uses the second form, on a density scale with a nominal base of 0.10. The
first form gives medians of 8.95, 3.40 and 4.67 in the order of the table (*computed
here*), 3 to 6% lower.

**The nominal film black is part of the rule.** Its distance from mid-grey is scaled
by 0.80 before A is solved. The unscaled distance would ask for a stronger lift. The
values were judged in use at Gamma 1.00, where black therefore prints a little
deeper than the rule's target: at 0.92 to 0.95 of the paper's maximum density. As shipped, that is
L\* 1.9 to 3.2, against 0.0 to 0.6 without the node.

**The strengths suit the shipped tables too.** The rule works on the paper's own densities, so the
subtraction does not change it. The result can be judged separately, by the L\* that remains between
2 stops under grey and the film's black. A weak node leaves those tones where the paper is flat, and a
strong one flattens them itself. *Computed here*, as shipped, mean over each paper's stocks:

| Shadows (multiplies A) | Endura Premier | Portra Endura | Minilab |
|---|---|---|---|
| 0.50 | 6.5 | 12.4 | 10.6 |
| 0.70 | 7.3 | 12.6 | 10.7 |
| 0.85 | 7.8 | 12.7 | 10.7 |
| 1.00 | 8.0 | 12.7 | 10.6 |
| 1.15 | 8.0 | 12.6 | 10.5 |
| 1.30 | 7.6 | 12.5 | 10.2 |
| 1.50 | 6.7 | 12.3 | 9.9 |

Endura Premier has its maximum near 1.10. The other two papers are almost flat up to 1.00, so on them the
strength mainly sets the depth of the black. The measure was not used to choose the strengths.

## 6. Why each channel moves alone

A single shift for all three channels, taken from their mean, was the first design.
It keeps the differences between the channels at full size in density. The paper then
shows those differences at a brighter level, where it separates colours more. The
shadows of a negative that is slightly off balance can turn visibly coloured.

*Computed here*, as shipped, same strengths, Shadows at 1.00:

| Portra 160 on Endura Premier | Common shift | Each channel alone |
|---|---|---|
| Growth of small L\* differences at k = 0.10 | 1.5× | 1.5× |
| Growth of small a\*b\* differences at k = 0.10 | 3.9 to 4.0× | 1.5× |
| Colours that darken when one channel is raised | 8.0% | 0.0% |
| Median chroma of dark colours, against no node | 1.22× | 0.88× |

The growth rows compare perturbations of 0.0002 in k around a neutral. The last two
rows use 20 000 colours with each channel drawn uniformly from 0.03 to 0.35. A colour
counts as darkening when its L\* falls by more than 0.1 with the node, for a rise of
0.004 in one channel that lightens the print without it. The row gives the worst of
the three channels. A dark colour has L\* below 20 and chroma above 10. Portra 800 on
Portra Endura and Fujifilm 400 on the minilab table behave alike, with smaller
figures. Colour differences grow 1.3× and 1.7× with the common shift. With the channels
alone they change by 0.9× and 1.0×, as the tones do.

**The price is a calmer dark colour.** Moving each channel alone shrinks the
differences between channels by about as much as the tones. A lighter saturated colour
with one low channel moves as well. On the same 20 000 colours, those above L\* 40
move by 3.1 ΔE\*ab on average on Endura Premier, against 0.4 with the common shift.
That population is far more saturated than a photograph, so the figure states a
direction, and the chart below gives the size.

## 7. The node on real charts

ColorChecker frames from four rolls, each through its own fitted chain at Gamma 1.00,
with Neutral 5 at its reference lightness (*computed here* from the scans, as shipped; the calibrations
were fitted to the print with the paper's black, and two further rolls were left out because their
calibration reached a slider limit). The table gives the change that the node makes:

| Paper, rolls | Neutral 3.5 | Black patch | 18 colours, mean ΔE2000 | Largest | Chroma |
|---|---|---|---|---|---|
| Portra Endura, 3 | +0.5 to +1.1 L\* | +3.0 to +3.7 L\* | 0.5 to 0.7 | 1.9 | 0.89 to 1.00× |
| Endura Premier, 3 | +1.8 to +3.4 L\* | +6.6 to +7.2 L\* | 0.9 to 1.2 | 4.0 | 0.76 to 1.00× |
| Minilab, 1 | +1.5 L\* | +3.2 L\* | 1.2 | 2.5 | 0.86 to 1.01× |

The largest change on every Kodak frame is the purple patch, which prints at L\* 17
to 29. The four lighter greys do not move. The colour patches come slightly closer to
the real chart in all seven cases, by 0.1 to 0.8 ΔE2000. This is one frame for each
roll, and the calibration did not aim at it. It shows that a calibrated chart stays
close to where it was. It does not validate the rendering.

**Exposure and contrast interact with it.** A frame printed up with Gain has its
shadows raised already, so the node then lifts tones that need no help. A Gamma below
1.00 also raises the film's black: Portra 160 on Portra Endura prints it at L\* 4.3 at
Gamma 0.80 and 2.0 at 1.00.

**The strength must match the paper.** With the strength of Endura Premier, Portra
160 on Portra Endura prints its black at L\* 9.7 in place of 2.0. In the other
direction the node has almost no effect: Endura Premier with either of the weaker
strengths keeps its black at L\* 0.1 to 0.2.

## 8. Related practice

- **Black point compensation** joins the blacks of two media after the image is
  formed (§3). The node acts ahead of the medium that removes the detail. The shipped tables use
  the same kind of map towards a black of zero, faded out at mid-grey.
- **Kodak's patent** places a tone transformation between scan and print, for the
  mid-tones and with the aim of a natural-looking reproduction (§1).
- **Colourists condition the signal ahead of a print table.** One vendor writes that
  a print table "was built to receive a film negative" and sells a step that converts
  camera footage to negative density. This shapes the input to suit the print. It is
  practice, and gives no shadow rule.
- **ACEScct** joins a toe to a logarithm with equal value and slope (§4).

The project's combination is a toe in negative density, ahead of a print model, with
a strength solved from the film's black and the paper's shadow point. No source found
describes it. The search was short (§9), so this records a gap in what was found and
makes no claim of priority.

## 9. Open questions

- **How much light a viewed print reflects.** No magnitude was obtained for viewing
  flare on glossy colour paper. ISO 3664 lists a clause on ambient light and veiling
  flare, which was not obtained. The constant in §3, 0.25% of white, is the amount that
  matches the node's black. It estimates no real print.
- **Whether a display needs the correction for its own reflections.** A lit room
  adds light to a display as it does to a print. The node was judged on one display,
  in one room, by one viewer. No viewing condition enters its strength.
- **A shadow point for colour paper.** ISO 6846 covers black-and-white paper. A
  corresponding figure for RA-4 paper was not found.
- **The strength in the film's toe.** The nominal stop assumes a straight line. A
  strength solved in exposure would need each stock's toe.
- **The highlight end.** The same compression exists there. This note does not
  examine it.
- **Earlier descriptions of the method.** One web search was made for a shadow toe
  applied to negative density ahead of a print table. Patents and the literature on
  print emulation were not searched for it.
- **A physical print.** A measured step tablet, printed on either Kodak paper and
  read under a normal viewing light, would show how far the rendered shadows stand
  from a print in the hand.
