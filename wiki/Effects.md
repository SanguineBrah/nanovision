# Effects

This page lists every effect that shapes the final picture, in the order the picture is made:

1. **[Sources](#sources)**: the cellular automaton, the attractor family (including the mandala and the music
   phase portrait), the noise field and the picture layer. They put new structure into the picture.
2. **[Loop effects](#loop-effects)**: what the compositor does to the fed-back picture every frame: motion,
   turbulence, memory glitches, trails, colour, blends, Truchet tiles and filters. These compound frame after
   frame.
3. **[Geometry programs](#geometry-programs)**: 23 row programs and 7 column programs on the
   [Geometry Engine](Geometry-Engine): mirrors, kaleidoscopes, lenses, drums, floors, tiles. They change only what
   you see.
4. **[Finishing stages](#finishing-stages)**: smoothing between cells and the output glitch.

Each entry says what the effect looks like, whether it is **in the loop** (applied again to its own result every
frame) or **display only**, and what moves it. Registers and the exact maths are on
[Generators](Generators) and [Feedback and Colour](Feedback-and-Colour); the geometry programs are described in
full here.

The [Brain](Brain) drives almost every effect: drift walks their settings, modulation ties them to the music, the
Lorenz system and LFOs, and the energy axis scales them from calm to intense music. Reduced-flash mode limits most
of them; the limits are listed per effect and on [Feedback and Colour](Feedback-and-Colour#reduced-flash-mode).

> **Photosensitivity:** several of these effects move the whole picture on the beat. Read
> [Photosensitivity](Photosensitivity) before running the system in front of people.

Contents:

- [Order of the stages](#order-of-the-stages)
- [Sources](#sources)
- [Loop effects](#loop-effects)
- [Geometry programs](#geometry-programs)
  - [Families](#families)
  - [Overview table](#overview-table)
  - [Row programs](#row-programs)
  - [Column programs](#column-programs)
  - [Snippets](#snippets)
  - [Pairing rules](#pairing-rules)
- [Finishing stages](#finishing-stages)

---

## Order of the stages

For one displayed pixel, the order is:

```
1. Compositor        sources and loop effects  ──► stored frame in SDRAM                    (fed back)
2. Row stage         the ROW program's walk (V0, U0, DUC, DVC, FETCH, chamber, fetch list)
                     picks, for each line-buffer cell, a cell of the stored frame (+ its deposited light)
                     ── or the compositor's own row, when the pair has no .rows
3. Column stage      the LINE outputs (START, DU, DDU, column list) step a column per pixel,
                     then FOLD over PERIOD (the mirror lives here), then + SHIFT, then bounce at the screen edges
                     ──► which line-buffer cell this pixel shows
4. Light             the row program's line light (S0, DS, DDS), or a column-list light segment,
                     multiplies R, G, B (256 = 1, up to ~2x, saturated)
5. Output smoothing  between cells (smooth.v)
6. Output glitch     bands on the finished picture (oglitch.v)
7. Caption overlay   the "no brain" hint, if no brain is talking
8. HDMI encoder / LCD output
```

**Only the compositor feeds back.** Stages 2 to 6 read the stored frame or the finished pixels but never write the
stored frame, so nothing they do carries into the next frame.

---

## Sources

### Cellular automaton

![Cyclic automaton spirals under an attractor, folded by the mirror](images/shots/ca-mirror.jpg)

**Look:** the base texture of the picture. Cyclic rules grow spirals, travelling waves and mazes; generations rules
make sparks, gliders and majority blobs. Each state has a palette colour, which is blended with the fed-back
picture.

**Moved by:** drift jumps to curated rules and to rules the brain discovers; the neighbourhood shape and radius; a
second rule (**rule B**) that holds in regions picked by the noise field or by the picture's own brightness, so the
picture redraws the territories of its two rules. Noise injection and reseeds keep it from dying out. The
generation rate sets how fast it evolves; the [generation crossfade](#generation-crossfade) smooths slow rates.

**In the loop** (through its palette colour). Details: [Generators](Generators#cellular-automaton-cyclic_cav).

### Strange attractor

![A fern-like attractor, mirrored](images/shots/attractor-mirror.jpg)

**Look:** clouds of glowing points: veils, curls and dust (de Jong), flowing ribbons (Clifford), dragons, spirals and
dendrites (IFS), or folded, cushioned versions of those. The points are written as white light into the stored
frame, so the feedback tints them, leaves trails and carries them with the flow.

**Moved by:** the brain moves the four parameters every frame along the Lorenz attractor and an LFO, so the figure
morphs continuously between curves, veils, dust and points; drift changes the family and the point count.

**In the loop.** Reduced flash caps the light; calming removes it. Details:
[Generators](Generators#strange-attractor-attractorv).

### Mandala

![The mandala family](images/shots/mandala.jpg)

**Look:** dotted rosettes with 3- to 10-fold symmetry, like spirograph or epicycle drawings. The figure slowly
rotates and breathes, and the feedback turns its dots into trails.

**Moved by:** the same parameters as the attractor, which pick the symmetry, the two inner loops and their radii.

**In the loop.** It is one of the attractor's families. Details: [Generators](Generators#families).

### Music phase portrait

**Look:** the sound drawn as a figure: each point is the audio signal plotted against itself a moment earlier. A
steady tone draws a closed loop, chords draw braids, noise draws a cloud, and silence draws nothing.

**Moved by:** the music itself. From the music's tonality the brain picks a low-pass (so it follows bass and voice rather than
cymbals) and whether the delay and gain follow the music. It scales the light with onsets and locked beats and
switches the portrait off in silence.

**In the loop.** It replaces the attractor family while it is on. Details:
[Generators](Generators#music-phase-portrait).

### Noise field

**Look:** not shown directly. It is a slowly drifting landscape of soft blobs or ridges (four noise octaves plus
white noise) that decides **where** things differ: regions where the automaton races or stalls, where trails last
longer, where turbulence storms, where a second blend mode or rule B applies, what is in focus.

**Moved by:** drift of the octave weights and the drift speed, and jumps that switch the noise type.

**In the loop**, indirectly. Details: [Generators](Generators#noise-field-noise_fieldv).

### Picture layer

**Look:** the picture steering itself. A downsampled copy of the last frame becomes one more layer of the noise
field, so bright regions can speed up or slow down the automaton under them, seed it, or switch it to rule B.

**Moved by:** its weight (a modulation target).

**In the loop.** Reduced flash caps its weight at half the maximum; calming removes it. Details:
[Generators](Generators#picture-layer).

---

## Loop effects

Everything here happens in the compositor before the frame is written back, so it is applied again to its own
result every frame: a 2° rotation becomes a spiral, a slight blur becomes smoke, a colour shift becomes a rainbow.

### Feedback transform

**Look:** the whole picture zooming into or out of a point, spinning and sliding. A steady zoom gives a tunnel; zoom
plus rotation gives a spiral vortex.

**Moved by:** six modulation targets (zoom, rotation, shift x/y, centre x/y), routed to the beat's phase so the
motion pulses with the tempo.

Reduced flash: braked while calming. Details: [Feedback and Colour](Feedback-and-Colour#feedback-transform).

### Mode 7

**Look:** streaks and beams pouring toward or away from a horizon line, like a floor or ceiling rushing past. The
perspective is applied to the fed-back picture every frame, so it becomes a flow toward the vanishing line rather
than a textured floor (for that, see the [floor](#floor-full-amount) program).

**Moved by:** drift of the tilt and its cap; the brain places the horizon from the tilt.

Reduced flash: the stretch is capped; calming glides the tilt back to flat. Details:
[Feedback and Colour](Feedback-and-Colour#mode-7-perspective-in-the-loop).

### Turbulence

**Look:** the picture swirling and folding like stirred liquid or heat haze. With **meander** the lattice lines
wander; with **storms** the turbulence appears only in some regions (picked by the noise field, the picture, the
automaton, or a mix), giving patches of calm and gusty weather.

**Moved by:** its strength (a modulation target) and the brain's **gusts**: the wind speed jumps on locked beats,
now and then reverses, and gets stronger with intense music.

Reduced flash: at most 2 cells per frame, braked while calming. Details:
[Feedback and Colour](Feedback-and-Colour#turbulence).

### Memory glitch

**Look:** "circuit-bent" video memory: bands read from the wrong place (blocky repeats, XOR-scrambled tiles, slipped
rows) or with corrupted colour bits. The bent pixels are fed back, so the damage blends, decays and smears over the
following frames instead of flickering.

**Moved by:** its amount (a modulation target), drift of the kinds and XOR patterns, and the brain's **glitch
seasons**: a 1-in-4 chance, re-drawn every few minutes, that glitches may show at all.

Reduced flash: small amounts, address bends and slips only, off while calming. Details:
[Feedback and Colour](Feedback-and-Colour#memory-glitch).

### Trails: decay and mix

**Look:** how long things linger. High decay leaves long, smoky trails; low decay leaves the automaton crisp. The mix
sets how much of the old picture shows through the new palette colour. Both can vary across the picture (by the
noise field, the picture's own brightness, or the automaton's state), so some regions remember longer than others,
or bright things persist while dark ones fade.

**Moved by:** drift of mix, decay and their local depths. The **structure governor** lowers the decay whenever
the picture turns into flat haze or fine noise, until the automaton's structure shows again.

Reduced flash: raised floors on both (more smoothing between frames). Details:
[Feedback and Colour](Feedback-and-Colour#decay-mix-and-the-local-field).

### Colour shift

**Look:** colours cycling through the spectrum as they are fed back, so trails become rainbows.

**Moved by:** drift.

Reduced flash: small steps that stop at full brightness instead of wrapping; paused while calming. Details:
[Feedback and Colour](Feedback-and-Colour#colour-shift).

### Blend modes

**Look:** how the automaton's colour and the fed-back picture combine: smooth trails (mix), glowing additive-looking
trails (max), bright posterised wraps (add), hard digital patterns (xor), edges and inverted ghosts (difference), or
the automaton keyed over a feedback background. The **local blend** uses a second mode in patches, so harsh modes
can appear in part of the picture only.

**Moved by:** drift jumps.

Reduced flash: mix and max only; mix everywhere while calming. Details:
[Feedback and Colour](Feedback-and-Colour#blend-modes).

### Truchet tiles

**Look:** woven knots and rivers (quarter arcs) or mazes (diagonals) laid over the picture. The lines glow with the
blended picture and the spaces between them show the fading feedback. When the picture's own brightness picks the
tiles, the pattern feeds on itself through the feedback's motion.

**Moved by:** drift of the style, tile size, line width and pattern source; the brain widens the lines for a few
frames on each locked beat.

Reduced flash: slower pattern flips, gentler fade, no beat pulse. Details:
[Feedback and Colour](Feedback-and-Colour#truchet-tiles).

### Write-back filter

**Look:** one of three textures, applied to the stored frame (what the next frame is built from):

- **blur**: smoke and soft gradients;
- **band-pass** (blur plus sharpening at a larger distance): Turing-like spots and stripes growing out of the
  picture;
- **thermal erosion**: the picture treated as a landscape whose steep grain slides downhill, leaving plateaus,
  slopes and terraces.

**Depth of field** blurs the parts of the picture that are out of focus, with the depth taken from the noise field,
the picture, the automaton, or the Mode 7 distance.

**Moved by:** the filter strength (a modulation target) and drift of the talus, focus and depth source.

Reduced flash: no sharpening while calming. Details: [Feedback and Colour](Feedback-and-Colour#write-back-filter).

### Palette

**Look:** the automaton's colours, slowly cycling. Each state's colour comes from three triangle waves, so the states
form a smooth gradient that drifts through hues.

**Moved by:** five modulation targets (offset, step, and the red, green and blue phases) plus drift of the speed and
frequencies.

Reduced flash: colours change slowly and are pulled toward the mean brightness, so a state change shifts hue rather
than brightness. Details: [Feedback and Colour](Feedback-and-Colour#palette).

### Generation crossfade

**Look:** a slow automaton morphing smoothly from one generation to the next instead of jumping and then holding.

**Moved by:** the generation rate; it acts whenever the automaton runs slower than one generation per frame.
Details: [Feedback and Colour](Feedback-and-Colour#generation-crossfade).

---

## Geometry programs

The geometry engine runs a row program and a column program together. The rest of this section covers them: the
families the brain draws from, every program, the shared snippets and the pairing rules.

Some consequences of the [order of the stages](#order-of-the-stages):

- **The row program acts first.** Its walk decides what is in the line buffer. The column program then picks
  columns out of that buffer, so a column effect applies on top of the row effect. A drum (rows) under a mirror
  (columns) gives a mirrored drum.
- **Row programs also move columns.** A row program that moves the picture sideways (floor, parallax, wobble,
  lens, pulse, reels, water2's wiggle and others) hands a column scale `m14` and shift `m15` to the column
  program, which builds them into its own column mapping. On the processor the row program's handler runs first
  in each event, then the column program's, so the column program always sees this line's values.
- **The mirror is a fold.** The left-right mirror is the column program `mirror`: a mirrored repeat of the line,
  applied after the row stage and before the light.
- **Light multiplies whatever was fetched.** A lit drum or a glass rod's rim brightens the fetched picture after
  every geometric step.

Terms used below:

- **Amount**: P15 for row programs, P31 for column programs, 0 .. 256. At 0 every program shows the picture
  unchanged.
- **Full amount**: the energy axis does not scale the amount (see
  [Geometry Engine](Geometry-Engine#the-amounts)). For all other programs the amount is scaled from 62 % (calm
  music) to 100 % (intense).
- **Walked**: the parameter is random-walked within a range by the director.
- **Fixed per appearance**: a walk with step 0. The value is drawn at random each time the program comes in and
  held while it shows.
- **Drift field**: the brain's drift engine sets the value through a display field (see [Brain](Brain) and
  [Register Map](Register-Map)).
- Music parameters: P8 snare / timbre, P9 bar phase, P10 tension, P11 kick / hats, P12 bass / treble, P13 beat
  pulse / beat phase (see [Geometry Engine](Geometry-Engine#music-parameters)).

---

## Families

The brain's drift engine chooses a geometry slot; the director draws a program from that slot's family. Repeated
names make a program more likely.

| Slot (drift field) | Family (draw list) |
|---|---|
| rows: plain | rows_plain x6, pulse, concertina, equaliser, nod, drops |
| rows: water | water2 x2, wobble |
| rows: floor | floor x2, parallax, reels, lifts |
| rows: drum | drum x2, glass, lens, ball |
| rows: tiles | tiles, kaleido, radial, prism, shuffle, tri, hex |
| columns: no mirror | cols_plain x4, wavy, sway, vlens, vdrum, vglass |
| columns: mirror | mirror |

Draw conditions:

- `pulse` and `equaliser` are **music-only**. They are not drawn in silence, and they glide out when the music
  stops.
- `drops` is **calm-only**. It is drawn only while energy is below 128 and kept until energy reaches 144.
- A draw only considers programs that can pair with the other side's current program (see
  [Pairing rules](#pairing-rules)).

---

## Overview table

Word counts are for the HDMI build. Two LCD programs differ by one word (drops 750, hex 753).

| Program | Side | Family | Words | Fetch | Lists written | Full amount | Partners allowed |
|---|---|---|---|---|---|---|---|
| rows_plain | row | plain | 27 | compositor's rows | | | all 7 |
| pulse | row | plain | 59 | line | | | all but vlens |
| concertina | row | plain | 81 | line | | | all but vlens |
| equaliser | row | plain | 159 | line | | | all but vlens |
| nod | row | plain | 92 | line | | | all but vlens |
| drops | row | plain | 751 | line | fetch + column | | cols_plain only |
| water2 | row | water | 223 | line | fetch | | all but vlens |
| wobble | row | water | 102 | line | | | all but vlens |
| floor | row | floor | 164 | line | | yes | all but mirror, vlens |
| parallax | row | floor | 111 | line | | | all but mirror, vlens |
| reels | row | floor | 83 | line | | | all but vlens |
| lifts | row | floor | 83 | line | | | all but vlens |
| drum | row | drum | 152 | line | | | cols_plain, mirror, wavy, sway |
| glass | row | drum | 150 | line | | yes | cols_plain, mirror, wavy, sway |
| lens | row | drum | 80 | line | | | cols_plain only |
| ball | row | drum | 528 | line | fetch + column | | cols_plain, sway |
| tiles | row | tiles | 74 | line | | | all but vlens |
| kaleido | row | tiles | 111 | row | | yes | all but vlens |
| radial | row | tiles | 503 | row | fetch | yes | cols_plain, mirror, wavy, sway |
| prism | row | tiles | 740 | row | fetch | yes | cols_plain only |
| shuffle | row | tiles | 461 | line | fetch + column | | cols_plain only |
| tri | row | tiles | 725 | line | fetch + column | | cols_plain only |
| hex | row | tiles | 752 | line | fetch + column | | cols_plain only |
| cols_plain | column | no mirror | 13 | | | | all 23 |
| wavy | column | no mirror | 64 | | | | all but lens, prism, drops, shuffle, tri, hex, ball |
| sway | column | no mirror | 54 | | | | all but lens, prism, drops, shuffle, tri, hex |
| vlens | column | no mirror | 151 | (turns the fetch on) | fetch + column | | rows_plain only |
| vdrum | column | no mirror | 359 | | column | | 13 row programs (see below) |
| vglass | column | no mirror | 477 | | column | yes | 12 row programs (see below) |
| mirror | column | mirror | 147 | | | | all but floor, parallax, lens, ball, prism, drops, shuffle, tri, hex |

In the Fetch column, "line" means line mode on HDMI, a fetch per line. On the LCD every program runs in row mode.
"row" means row mode on both builds.

---

## Row programs

### rows_plain

The picture as composed, with no geometry. The pair runs without `.rows` (unless the column program is `vlens`),
so the compositor's own rows fill the line buffer. Light 1, `m14 = 1`, `m15 = 0`. It is the identity partner for
every column program.

### pulse (music-only)

![pulse with the mirror](images/shots/pulse-mirror-2.jpg)

**Look:** the picture thumps with the music. On each confident beat and each clear kick it squashes vertically
(more of the picture on screen) and stretches sideways about the centre, then relaxes. Motion only, never
brightness.
**How:** in FRAME, `q = min(13.7 %, pulse x P0 + max(0, kick - 64) x P1)`, halved in reduced-flash mode and
scaled by the amount. Rows are scaled by `1 + q` about the middle row (line-precise, via `V0`), and columns by
`1 - q/2` about the centre column (pixel-precise, via `m14`/`m15`). This is the worked example in
[Geometry Engine](Geometry-Engine#worked-example-pulsegpa).
**Parameters:** P0 beat strength (fixed per appearance, 1500 .. 6000), P1 kick strength (fixed per appearance,
0 .. 4000), P13 beat pulse, P11 kick onsets.

### concertina

![concertina with the mirror](images/shots/concertina-mirror.jpg)

**Look:** the row spacing ripples. Bands of the picture bunch up and spread out like bellows (never folding
over), lit by how bunched they are.
**How:** a travelling wave modulates the row step down the screen. The depth stays below a full fold: about
41 % at the weakest setting (calm energy) and 82 % at the strongest. The treble deepens the wave, and the beat
pushes it along.
**Parameters:** P0 wavelength (walked), P1 depth (walked 170 .. 200), P2 speed (walked), P3 treble response
(fixed per appearance), P12 treble, P13 beat. Light through `_light.inc`.

### equaliser (music-only)

**Look:** four horizontal bands, each a magnifier on its own part of the picture, swelling with its own part of
the music: treble (top), hi-hats, kick, bass (bottom). A graphic equaliser made of the picture.
**How:** each band zooms rows and columns about its centre (line- and pixel-precise). It is quick to swell and
slow to settle, and the band edges are a little dimmer. Motion only. Reduced-flash mode halves it.
**Parameters:** P1 depth (fixed per appearance, 8000 .. 20000 / 65536 at full level), P11 kick / hats, P12
bass / treble.

### nod

**Look:** the picture sways like a head nodding to the music: a sideways figure of eight every two beats (every
four above about 140 BPM, half time), each beat landing at the low point of a loop.
**How:** from the beat phase in P13, `x = s sin a`, `y = (s/2) sin 2a`, written as positions every line.
Tension (P10) widens it by up to 1/8.
**Parameters:** P0 size (fixed per appearance, 60 .. 100 px at 1080p, scaled to the mode), P1 direction (fixed
per appearance), P10, P13.

### drops (calm-only)

**Look:** raindrops on a window. Up to 12 drops appear on the glass (4 .. 45 px, mostly small). Still drops grow.
A drop past its breakaway size (28 .. 44 px, varying like wetter and drier patches) slides with stick-slip: it
hesitates, wanders sideways, is drawn toward drops below it, and leaves beads behind. A moving drop stretches into
a teardrop and settles with a wobble. Touching drops merge.
**How:** each drop is a small 2-D lens on the **fetch list**. The picture behind it is pulled through the drop's
centre and flipped both ways, wide-angle, by a factor set by P1. A dark rim is drawn on the **column list**. All
drop state lives in the program's own table (`OUT TP/TW`), marked at index 255. The ROW program writes both lists;
the LINE program writes none. A line draws the drops of its 16-line band, at most 3. FRAME keeps every band at 3
or fewer: a move, growth, merge or new drop that would put a fourth drop in a band waits, so no drop is ever cut.
FRAME (sorting, merging, steering) takes up to about 42 000 clocks.
**Parameters:** P1 wide-angle factor (fixed per appearance, 300 .. 600), P2 drizzle rate (2048: a new drop on
about 1 frame in 32).

### water2

![water2: the picture reflected in perspective water](images/shots/water2-mirror.jpg)

**Look:** water in perspective. Below an axis (held between 40 % and 80 % of the height, never at the top), the
picture above is reflected as a water plane receding to a horizon at the axis. Ripples crowd and shrink toward
the horizon. Reflections wiggle sideways, Fresnel light dims the water from the surface down, and a soft sheen
lies under the waterline.
**How:**
- Rows below the axis show rows above it, mirrored, with a ripple whose phase goes as 1 / depth. The ripple is
  capped at twice the local wavelength / 2 pi: mild folds, never shreds.
- A per-line sideways wiggle (`m15`) breaks posts and edges into wavy lines. Neighbouring lines part by at
  most 4 px.
- A **cross ripple** on the fetch list makes the reflected rows wave along each line as well: parabolic halves,
  reloading the walk's `DV` and `DDV` at each crossing, travelling at P14. Its slope is capped at 0.47 rows per
  cell, and its half wavelength is at least `GW/16` cells, to protect both the fetch bandwidth and the line
  budget.
- Amount: the axis glides in from the bottom edge.

**Parameters (drift fields):** P0 axis (water axis field), P2 ripple height, P7 wiggle and P1 cross-ripple slope
(the ripple field), P3 / P4 wave counts and P6 cross-ripple half wavelength (the ripple-length field), P5 near
light 150 or 200 (the dark-water field), P14 cross-ripple speed +/-900 (the side field).

### wobble

![wobble with the mirror](images/shots/wobble-mirror.jpg)

**Look:** a wave travels down the screen. Each line slides sideways and stretches with it, each row bobs up and
down, the picture is shaded by the wave's slope, and the beat swells it.
**How:** sideways slide and stretch per line through `m14`/`m15` (pixel-precise), bob through `V0`, light
through `_light.inc`.
**Parameters, all walked:** P0 wavelength (150 .. 800 at 1080p; dense waves lose the picture's coherence), P1
speed, P2 sideways amplitude, P3 bob, P4 stretch, P5 shading. P13 beat.

### floor (full amount)

![floor: the picture laid out as a receding floor](images/shots/floor.jpg)

**Look:** Mode 7. The picture becomes a floor below the horizon with the camera gliding forward over it; above
the horizon, the plain rows. As a **corridor**, the area above becomes a ceiling (the floor mirrored). Haze
lightens toward the distance.
**How:**
- Each grid row gets the source row at depth `z = K / d` (`d` = the row's distance below the horizon).
- Each line's columns are scaled through `m14`/`m15` as `x -> (x - cx + pan) z / F`, so they are pixel-precise.
- There is no rotation (it would step at cell resolution); the view pans left and right instead.
- The corridor uses `z = F / d`, with F the farther edge's distance, receding through a gap at the vanishing
  line.

**Parameters:** P0 horizon (axis field), P1 K (depth field, `7500 << depth` scaled to the mode; in reduced-flash
mode raised so the nearest ground stretches the picture at most 8x), P2 speed (camera-speed field), P3 pan
(walked, +/-1200 px at 1080p), P4 fog, P5 margin at the vanishing line, P6 corridor (corridor field).
**Why full amount:** a partial amount blends each line with the plain picture, which made the floor's rows stand
still and fold back.

### parallax

![parallax with wavy columns](images/shots/parallax-wavy.jpg)

**Look:** a layered landscape gliding past. The screen is cut into K bands, far (top) to near (bottom). Band `i`
shows the picture zoomed out by `K / (i + 1)` and scrolling at `(i + 1) / K` of the speed, dimmer with distance.
**How:** one scroll accumulator, wrapped at the mirrored period times K, keeps every band seamless. The beat
pushes the scroll.
**Parameters:** P0 bands (fixed per appearance, 3 .. 8), P1 speed (walked), P2 fog (walked), P13.

### reels

![reels](images/shots/reels.jpg)

**Look:** horizontal bands scrolling alternately left and right, like slot-machine reels on their side. Band
edges are a little dimmer.
**How:** columns per line through `m14`/`m15` (pixel-smooth). One scroll, wrapped at the mirrored period
(2 x picture width). The beat pushes it (up to x1.5) and tension scales it (x0.5 .. 1.5).
**Parameters:** P0 reels (fixed per appearance, 2 .. 7), P1 speed (walked), P10, P13.

### lifts

**Look:** the vertical counterpart of reels. Horizontal bands, each a window onto the picture scrolling up or
down, alternating, like lifts passing in a row of shafts.
**How:** line-precise `V0` per band, one scroll wrapped at the mirrored period (2 x picture height). The beat
pushes it and tension scales it.
**Parameters:** P0 bands (fixed per appearance, 2 .. 6), P1 speed (walked), P10, P13.

### drum

**Look:** the picture wrapped round a horizontal drum, lit from the front.
**How:**
- Row `T` within radius R of the centre `c` shows `c + R' asin((T - c)/R) + camera`, with `R' = 1.664 R` so no
  row repeats at the middle. The asin and cos-light curves are in the table.
- Rows and columns repeat mirrored, so the surface is seamless.
- Shared rules in `_drumframe.inc`:
  - the size never changes while the drum shows (the radius is latched at amount 0, or when a travelling drum
    has wrapped off screen);
  - a parked drum rolls to a new axis at most a row a frame instead of jumping;
  - a travelling drum's surface rolls with the motion;
  - only a drum standing still spins.

**Parameters (drift fields):** P0 axis, P1 radius (depth field), P2 camera (camera-speed field), P3 travel
(travel field: 0 parked, otherwise rows per frame).

### glass (full amount)

**Look:** a horizontal glass rod. The picture behind it is seen through it, inverted and magnified in the middle,
squeezed toward the rim. The rim catches the light (a Fresnel-like table rising to about 2x at the edge).
**How:** the drum's geometry with a glass mapping and light table. Optics demand that the picture behind stays
put, so while the rod moves, its camera holds. Rows use the plain repeat (`FETCH = 1`), because the mirrored one
turned the surface backwards.
**Parameters:** as drum, plus P4 magnification (fixed per appearance, 128 .. 384 / 256).

### lens

**Look:** a horizontal glass bar drifting slowly up and down, magnifying the band behind it about a wandering
centre, its edge catching the light. The bass swells it.
**How:** inside the bar, `V0 = centre + (line - centre) / m` (line-precise rows), and columns `/ m` about the
centre column through `m14`/`m15` (pixel-precise). The glass is lit at 272 / 256 with a 6-line rim at 360.
**Parameters, walked:** P0 bar centre, P1 half height (fixed per appearance), P2 magnification (460 .. 600 / 256),
P3 centre column, P4 bass swell (fixed per appearance). P12 bass.

### ball

**Look:** a glass ball rolling around the picture, seen from above. It moves like a pool ball bouncing off the
walls: a confident downbeat strikes it, clear kicks push it, and friction brings it back to its base speed. Each
bar it bounces toward the camera (about 3x bigger at the top). Through it the picture is inverted and magnified,
with a bright rim.
**How:**
- Vertically, each line is refracted by the rod's curve of its distance from the centre (fetch list).
- Across the line, the fitted curve of `vglass` is scaled to the line's chord, as fetch-list knots.
- Light: `228 + 41 q` inside, two rim pieces rising to about 510 at the edge, on the column list.
- The ROW program writes the fetch list on even lines and the column list on odd ones (each stays in force for
  the next line); the LINE program writes none.

**Parameters:** P0 radius, P1 base speed (walked), P2 vertical / horizontal speed ratio (walked), P3 a downbeat's
strike (walked), P4 magnification (fixed per appearance), P5 bounce growth (walked), P11 kick, P13 beat pulse and
phase.

### tiles

**Look:** the picture shrunk into a grid of n x n tiles, the camera moving it down. Plain copies form a video
wall; mirrored copies flip neighbours, so every join is a mirror line with no seam, and the centre copy is
upright.
**How:** the 2-D fetch walks the picture at scale `s`, which glides from 1 to n with the amount. The variant
(plain or mirrored) is adopted only at amount 0, where both look the same, so it never switches in view.
**Parameters (drift fields):** P0 n (2, 3, 4, 4 from the depth field), P1 variant (side field), P2 camera
(camera-speed field).

### kaleido (full amount)

**Look:** looking down a square (or rhombic) tube of mirrors: a kaleidoscope with many reflected copies at about
1:1, darkened toward the tube's wall by a round vignette.
**How:** a **chamber** (`CW x CH` cells somewhere in the picture) in a mirrored repeat is the tube. The walk
crosses it at a fixed angle and shear, which turns the tube and makes it rhombic (60 degrees gives a triangular
look). The screen's centre sits on a mirror corner. Everything is fixed while it shows: the picture moving inside
the chamber is the motion, since turning live would step at cell resolution. Row mode (`FETCH = 7`) gives slanted
walks their longer window. The vignette is the per-pixel second-order light ramp.
**Parameters, all fixed per appearance:** P0 angle, P1 zoom (192 .. 384 / 256), P2 shear, P3 / P4 chamber size,
P5 vignette, P6 / P7 chamber position.
**Why full amount:** a partial amount stretched the tube to about 5x its height.

### radial (full amount)

**Look:** a mandala. A kaleidoscope with n-fold symmetry about a centre: 2n wedges, each the base wedge's picture
rotated or reflected. The opening wedge is the picture itself (its own place, zoom 1, no turn); the walls only
mirror it.
**How:**
- The **fetch list** carries it. A line crosses each mirror at most once, and at each crossing an entry switches
  to the next wedge's steps while keeping the source point continuous (its reflection).
- Wedge maps and per-mirror crossing data are precomputed in the table.
- Row mode. Each 4-line band works out its list once, and the band's lines share out the mirror calculations.
- A round vignette sits about the centre.
- The amount blends every wedge toward plain.

**Parameters:** P2 mirrors (2 .. 6), P3 mirrors' turn, P4 / P5 centre, P14 vignette (all fixed per appearance).
P0 and P1 are held at 0 and 256 so the opening stays unaltered.

### prism (full amount)

**Look:** the classic three-mirror kaleidoscope. The plane is tiled by equilateral triangles, each reflecting the
base triangle's picture.
**How:**
- Three families of mirror lines at 120 degrees. Each triangle maps its corners onto the base triangle by label:
  six affine maps.
- The mirrors lie at 0 or 30 degrees, so every line repeats along x with a period of a whole number of cells. The
  fetch list carries one period, and the program sets the column `PERIOD`/`FOLD` itself to repeat it
  pixel-exactly. That is why it pairs with `cols_plain` only.
- Row mode, with bands staged like radial's.
- The amount grows the triangles and eases the picture's turn, zoom and point back to plain: at amount 0 the base
  triangle covers the screen, and as the amount rises the mirrors close in from outside.

**Parameters, all fixed per appearance:** P0 the picture's turn, P1 zoom, P2 triangle height, P3 mirror angle
(0 or 30 degrees), P4 / P5 centre, P6 / P7 the picture's point at the centre, P14 vignette.

### shuffle

**Look:** the picture as an 8 x 6 grid of tiles. One at a time, a random tile row or column slides 1 or 2 places,
wrapping round, like a 2-D Rubik's cube: an eased glide, then a pause. The permutation accumulates into a mosaic
of the picture. Dark 4-pixel tile lines move with the slides.
**How:**
- Row slides are pixel-precise: whole cells on the fetch list, the rest as the column shift `m15`. Column slides
  are line-precise.
- Each line's fetch list starts a tile at each tile boundary (at most 8 entries).
- The permutation lives in the table (mark at 255), and the per-tile sources are blended by the amount once a
  frame.
- Tile lines: the horizontal ones are the line's light, and the vertical ones go on the column list. A line only
  writes a column list when its list differs from the one in force, which keeps the line budget.

**Parameters:** P1 pause between slides (walked 20 .. 90 frames), P2 frames per tile of slide (walked 8 .. 24),
P3 tile-line light (160; 256 = none).
A slide starts on the first beat after the pause (P13's pulse), or 60 frames (2 s) later without music. Tri and
hex work the same way.

### tri

**Look:** the shuffle on a triangle grid wrapped round a torus (4 periods across, 4 rows, 32 triangles). One at a
time, a horizontal row slides by 1 or 2 periods, or every strip of one slant slides along itself by 1 or 2 lattice
steps. Strips have straight edges, so triangles move whole, with no gaps or overlaps.
**How:** a line is cut into bands between one slant's lines, two triangles each. Every tile's displacement times
the amount is precomputed once a frame into an extended table, so the lines only read and add. Row slides are
pixel-precise; strip slides are line-precise down and cell-precise across. The slanted tile lines go on the column
list and the horizontal ones are the line's light. The amount is scaled x1.6 and capped at 1.
**Parameters:** P1 pause (walked), P2 frames per step (walked 10 .. 24), P3 tile-line light.

### hex

**Look:** the shuffle on a grid of flat-topped hexagons on a torus (6 columns of 3). One at a time, a column of
hexes slides up or down by 1 or 2, or a diagonal chain slides by 1 or 2 steps. Each moving hex keeps its window
and the picture slides through it, so nothing tears, and every hex is whole again at the end.
**How:** a line meets every hex column once; the piece edges zigzag. A static table (every column and row,
including wrapped copies) and a chain table are precomputed per frame. A chain's pieces are cut by the
perpendicular bisectors between its centres. Zigzag tile lines go on the column list. The amount is scaled x1.6
and capped at 1.
**Parameters:** P1 pause (walked), P2 frames per step (walked), P3 tile-line light.

---

## Column programs

### cols_plain

Plain columns, or the row program's own column scale and shift: `START = m15`, `DU = m14` per line, in a mirrored
repeat over the screen width (`FOLD = 2`, `PERIOD = W`), so columns past the edges reflect instead of smearing.
The identity partner for every row program.

### wavy

**Look:** rippled glass or heat haze. Every line's pixel spacing swells and shrinks with a wave down the screen
and bends across the line. The beat swells it.
**How:** per line, `DU` and a second-order `DDU` from a travelling sine of the line, built into the row program's
`m14`/`m15`.
**Parameters, walked:** P16 swell, P17 wavelength, P18 speed, P19 bend. P13 beat.

### sway

![sway](images/shots/sway.jpg)

**Look:** each line shifts sideways on two slow waves down the screen, like a hanging cloth in a draught. The bass
stirs it.
**How:** `START = (sin wave 1 + sin wave 2) x swing x m14 + m15`, `DU = m14`. Pixel-precise and smooth. It sets
`SHIFT = 0` itself rather than inheriting one.
**Parameters, walked:** P16 / P17 amplitudes (up to 60 / 30 px at 1080p), P18 / P19 wavelengths, P20 / P21
speeds. P22 bass response (fixed per appearance). P12 bass.

### vlens

**Look:** a vertical glass bar drifting slowly left and right, magnifying the strip behind it equally in both
directions, a touch brighter, with a 6 px rim catching the light. The bass swells it.
**How:**
- Across the line, the column list sets `u` and `du / m` inside the bar and reloads the plain mapping outside it.
- Down the screen, its ROW handler runs after `rows_plain`'s and writes a fetch list so that the cells under the
  bar come from row `cy + (row - cy) / m`. It carries `.rows` so that this fetch runs.
- The glass and rim light are lifts on the row program's light (`m13`), so the bar keeps a hazy floor's or
  water's light. Under radial, which uses `m13` for its own state, it takes 256 instead (P20 = 0).
- At amount 0 the magnification is 1, so there is no seam when it glides.

**Parameters:** P16 bar centre (walked), P17 half width (fixed per appearance), P18 magnification (walked
460 .. 600 / 256), P19 bass swell (fixed per appearance), P21 vertical centre (walked), P20 light hand-off
(director). P12 bass.

### vdrum

![vdrum: the picture wrapped round vertical drums (here with parallax)](images/shots/parallax-vdrum.jpg)

**Look:** the picture wrapped round a vertical drum: drum turned on its side, with the same rules (size latched,
rolling with travel, rolling to a new axis, spinning only when parked).
**How:**
- Column `x` within R of the centre shows `c + R' asin_n((x - c)/R) + camera`, with `R' = 1.665 R`.
- Each half is two quadratics joined smoothly at a knot, written as column-list breakpoints (plain | left half |
  right half | plain).
- The drum's light (256 at the middle down to 32 at the rim) is a column-list light segment, built on the row
  program's line light (`m13`).
- Every line writes its column list, mapped through the row program's line map. When the drum is cut by the left
  edge, the list starts at `x = 0`.

**Parameters (drift fields, in pixels):** P16 axis, P17 radius (depth field), P18 camera, P19 travel, P20 light
hand-off (0 under radial).

### vglass (full amount)

**Look:** a vertical glass rod: vdrum's rod made of clear glass. The picture behind it is inverted and magnified
through the middle and squeezed to the rim. The rod is a touch darker through the middle, brightening to a thin
bright edge.
**How:** vdrum's breakpoints, knots, size and travel rules, with a glass mapping. The light on each side is two
pieces fitted to glass's table: `228 + 41 t^2` inside, then a steep rim to about 500. While the rod moves, the
camera holds, so the inverted picture streams through it at `(1 + m)/m` times the rod's speed. It keeps scratch
values in the table at 192 and above.
**Parameters:** as vdrum, plus P20 magnification (fixed per appearance, 128 .. 384 / 256), P21 light hand-off.

### mirror

**Look:** the left-right mirror. One side of the picture is reflected onto the other (side 1: left onto right;
side 2: the reverse) about an axis that can tilt and wave. With a strip width S below the screen width, it becomes
repeated mirror strips. A wave on the fold's phase (sine to square) scrolls down the screen and makes bands and
checkerboards.
**How:** `source x = A + B + tri_S(x - A + PHI(y))`, a mirrored repeat (`FOLD = 2`, `PERIOD = S`), where:
- A is the axis plus tilt plus axis wave;
- PHI is the phase base plus the scrolling phase wave;
- B is a shift.

The row program's pan is added to the shift. The line's shift is reduced by whole periods so every column stays
within the engine's one reflection at the screen edge. The amount glides the axis in from the edge and S down from
2048 (one mirror).
**Parameters (drift fields, the mirror group):** P16 axis, P17 strip S (2048 = one mirror; always one mirror in
reduced-flash mode), P18 phase base, P19 shift, P20 tilt, P21 axis wave, P22 its speed (300), P23 its wavelength,
P24 side, P25 phase-wave amplitude (capped so neighbouring lines part by at most about 4 px), P26 its period,
P27 its shape, P28 its scroll. P16 .. P21, P23 and P25 .. P27 glide 1/16 of the way per frame. A change of side
glides the mirror out and back in.

---

## Snippets

These are helper files included with `.use`. They are not programs of their own.

- `_rowout.inc`: blends a row program's `V0 U0 DUC DVC` toward the plain row by P15. Used by floor, drum, glass,
  wobble, parallax and kaleido.
- `_light.inc`: blends the line's light toward 1 by P15, stores it in `m13` for the column program and writes
  `S0` (`DS = DDS = 0`). Used by floor, drum, glass, wobble, parallax, concertina, reels, lifts, equaliser and
  shuffle.
- `_drumframe.inc`: the drum family's FRAME logic (latched radius, travel and wrap, rolling to the axis, the camera
  wrapped into the surface's period). Used by drum and glass.

---

## Pairing rules

A row program and a column program may run together only if `pair_ok(rows, cols)` in `tools/host_gp.py` (and
`pair_ok` in `firmware/bl616_brain/gp_dir.c`) is true. With 23 row programs and 7 column programs there are 161
combinations, of which **96 pairs are allowed**, on both the HDMI and the LCD build. `tools/check_gp_progs.py`
checks exactly these 96, with the walked parameters and the brain's own settings at their extremes.

### The rules

1. **Never two column-list writers.** `CL_WRITERS` = ball, drops, shuffle, tri, hex (rows) and vlens, vdrum,
   vglass (columns). The column list is one list per line: entries from two programs would interleave out of
   order, which the hardware cannot read.
2. **Solo row programs pair with `cols_plain` only.** `SOLO_ROWS` = prism, drops, tri, hex, shuffle.
   - drops and shuffle leave too little of a line's clock budget for any other column program;
   - tri and hex leave too little program memory;
   - prism sets the columns' `PERIOD` and `FOLD` itself to repeat its fetched period.
3. **Both programs must fit in program memory:** row words + column words + 1 (the shared `END`) must be at most
   768. It rules out ball, radial and shuffle with vdrum or vglass, and prism, drops, tri and hex with any
   column program except cols_plain. Rule 2 also excludes most of these pairs.
4. **No drum, rod or lens across another.** None of drum, glass, lens (rows) pairs with any of vdrum, vglass, vlens
   (columns), not even with its own kind. Crossed cylinders and lenses were judged not to read as an object.
5. **The two lenses pair only with the plain program.** lens and vlens are meant to magnify equally both ways:
   - `vlens` magnifies vertically through the fetch list over `rows_plain`'s rows, so it pairs with `rows_plain`
     only;
   - `lens` magnifies horizontally through the column scale it hands on (`m14`), which `mirror` drops (it carries
     only the pan), `wavy` squeezes unevenly and `sway` shears, so it pairs with `cols_plain` only.
6. **Floor and parallax not with the mirror.** Their sideways scale goes through `m14`, and the mirror carries only
   the pan, so under the mirror they would lose their perspective across the line.
7. **Ball not with mirror or wavy.** Together they run about 6 % over a line's clock budget. (Ball with sway fits,
   because ball's column list carries only its light.)
8. **Floor not with vglass.** With floor's corridor on (the floor mirrored as a ceiling), the pair runs over a line's
   clock budget.

Rules 4 to 8 are the explicit `NO_PAIRS` list. Rule 1 also excludes ball with vlens, vdrum and vglass; rule 3
excludes some of these too.

### The allowed pairs

| Row program | cols_plain | mirror | wavy | sway | vlens | vdrum | vglass |
|---|---|---|---|---|---|---|---|
| rows_plain | yes | yes | yes | yes | yes | yes | yes |
| water2 | yes | yes | yes | yes | | yes | yes |
| floor | yes | | yes | yes | | yes | |
| drum | yes | yes | yes | yes | | | |
| tiles | yes | yes | yes | yes | | yes | yes |
| wobble | yes | yes | yes | yes | | yes | yes |
| parallax | yes | | yes | yes | | yes | yes |
| glass | yes | yes | yes | yes | | | |
| kaleido | yes | yes | yes | yes | | yes | yes |
| pulse | yes | yes | yes | yes | | yes | yes |
| lens | yes | | | | | | |
| concertina | yes | yes | yes | yes | | yes | yes |
| reels | yes | yes | yes | yes | | yes | yes |
| lifts | yes | yes | yes | yes | | yes | yes |
| equaliser | yes | yes | yes | yes | | yes | yes |
| nod | yes | yes | yes | yes | | yes | yes |
| ball | yes | | | yes | | | |
| radial | yes | yes | yes | yes | | | |
| prism | yes | | | | | | |
| drops | yes | | | | | | |
| shuffle | yes | | | | | | |
| tri | yes | | | | | | |
| hex | yes | | | | | | |

Totals: rows_plain 7; water2, tiles, wobble, kaleido, pulse, concertina, reels, lifts, equaliser and nod 6 each;
parallax 5; floor, drum, glass and radial 4 each; ball 2; lens, prism, drops, shuffle, tri and hex 1 each.
That is 96 pairs.

The director only draws a program that pairs with the other side's current program, so a family can shrink for a
while. With vdrum showing, for example, no member of the drum family can pair: drum, glass and lens are out by
rules 4 and 5, and ball by rule 1. The row side then falls back to `rows_plain` until the columns change.

---

## Finishing stages

### Smoothing

**Look:** soft bilinear interpolation between cells instead of visible 4 × 4 (or 2 × 2 on the LCD) blocks.

**Moved by:** nothing; it is always on.

**Display only.** The automaton and the feedback always work on crisp cells. Details:
[Feedback and Colour](Feedback-and-Colour#smoothing).

### Output glitch

**Look:** sharp, pixel-exact tears on the finished picture: rows slipped sideways, rows repeated as streaks, colour
bit-crush and XOR, horizontal pixel blocks. Bands start at random or where the picture has strong horizontal edges
(on Truchet rows or drum edges they line up into regular lines). Unlike the memory glitch they are not fed back, so
they appear and vanish cleanly.

**Moved by:** its amount (a modulation target), drift of the kinds and trigger, and the glitch seasons. A token
budget keeps glitched rows to about an eighth of the picture on average.

**Display only.** Reduced flash: small amounts, no colour kind, and band layouts held for 16 frames; off while
calming. Details: [Feedback and Colour](Feedback-and-Colour#output-glitch).
