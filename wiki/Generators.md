# Generators

A generator is anything that puts new structure into the picture. Every frame the feedback loop
(see [Feedback-and-Colour](Feedback-and-Colour.md)) carries the old picture forward. A generator
supplies something new for it to carry. The picture is a mix of two kinds of source:

| Source | Module | How it enters the picture |
|---|---|---|
| Cellular automaton | `cyclic_ca.v` | every cell's state → palette colour → **blended** with the feedback pixel |
| Strange attractor / mandala / music phase portrait | `attractor.v` | points written as **light** into the stored frame, added to the feedback pixel when read |
| Noise field | `noise_field.v` | **indirect**: steers the CA and where compositor effects differ; can be shown in grey for diagnosis |
| Picture layer | `feedback.v` → `noise_field.v` | **indirect**: the previous composite fed back into the field |

The geometry engine, the smoothing and the output glitch only rearrange or filter what these
sources made. They are display stages, described on [Geometry-Engine](Geometry-Engine.md) and
[Feedback-and-Colour](Feedback-and-Colour.md).

In short: **the CA draws, the feedback remembers, the attractor adds light, and the noise field
and picture layer decide where things differ.**

Register numbers below are decimal; the full map is on [Register-Map](Register-Map.md). In the
release, most continuous values are written every frame by the [Brain](Brain.md). The brain adds
its modulation (audio, Lorenz, LFOs, oscillators) to a base value before writing, so the value
the FPGA sees is already modulated.

## Cellular automaton (`cyclic_ca.v`)

![Cyclic automaton spirals and diamonds, nothing else on](images/shots/ca-cyclic.jpg)

### Grid and storage

The CA runs on the cell grid: 480 × 270 cells on HDMI, 400 × 240 on the LCD. It is a torus: the
left edge wraps to the right and the top to the bottom. Each cell has 4 bits of state (0..15).
The grid lives in SDRAM, eight cells to a 32-bit word, row *r* at word `0x100000 + 64 r`.

**One generation per frame**, in step with the display. While grid row *s* is on screen, the
engine loads row *s* + 3 into a ring of 7 row buffers. If this frame steps, it also computes the new
row *s* from old rows *s*−3..*s*+3 through a 7 × 7 window and writes it back in place. Row *s*
has already been copied into the compositor's buffer, so a frame always shows one complete,
consistent generation, and the new one appears next frame. During vertical blanking the engine
preloads the wrap-around rows (GH−3..GH−1 and 0..2).

The seven ring buffers and three wrap-around copies (ten row buffers in all) are packed four to a
block RAM (`lane_ram.v`). The count of matching neighbours uses seven 7-bit popcounts and a sum,
one cell per clock.

### Rules

**Family 0: cyclic** (Griffeath). With *N* states, a cell in state *s* advances to (*s* + 1) mod *N*
when at least *T* of its neighbours are already in state (*s* + 1) mod *N*. From random noise this
self-organises into spirals, travelling waves, mazes and turbulence, depending on *N*, *T* and the
neighbourhood.

**Family 1: generations** (birth/survival ranges). State 0 is empty, 1 alive, 2..*N*−1 dying.
An empty cell is born when its alive neighbours number *T*..*b_hi*. An alive cell survives with
*s_lo*..*s_hi* alive neighbours, otherwise it starts dying. Dying cells age by one state per
generation and return to 0 after state *N*−1. With *N* = 2 there are no dying states. This family
covers Brian's Brain and Star Wars style sparks and gliders as well as "larger than life" majority
blobs.

**Neighbourhoods** (register 58): radius 1..3 and one of four shapes. The centre never counts.

| Shape | Rule | r = 1 | r = 2 | r = 3 |
|---|---|---|---|---|
| 0 von Neumann | \|dx\| + \|dy\| ≤ r | 4 | 12 | 24 |
| 1 Moore | max(\|dx\|, \|dy\|) ≤ r | 8 | 24 | 48 |
| 2 cross | dx = 0 or dy = 0 | 4 | 8 | 12 |
| 3 circle | dx² + dy² ≤ r² + r | 8 | 20 | 36 |

**Rule B regions** (registers 92–94). A second rule can apply in regions. It has its own family,
threshold or birth range, and survival range, and shares the states, neighbourhood and field
modulation with rule A. The regions are where the noise field is above a threshold, or, with
`R_RULEB[1]`, where the **previous picture** is brighter than `R_PICTHR`. In the second case the
automaton's own output redraws the territories of its two rules.

### Randomness

- **Noise injection**: each generation, each cell takes a random state with probability
  `R_NOISE` / 65536. Injection is gated to where the noise field is at least `R_NF_GATE`. With
  `R_NF_CTRL[1]` the injected state is the field's value scaled to 0..*N*−1 instead of a random
  one, so coherent patches appear rather than speckle.
- **Reseed**: a write to register 1 (any value) fills the whole grid with random states in the
  next generation, and also gives the noise field a new seed. With `R_NF_CTRL[0]` the reseed takes
  the field's states, giving large coherent regions instead of white noise. The grid is also
  reseeded once after configuration.
- Injected and reseeded cells do not count as activity.

### Field couplings

- **Local threshold**: *T* + (field − 128) × `R_NF_TDEPTH` / 512 (signed depth), clamped to 1..48.
  Regions of the field are harder or easier to advance, so waves slow or race through them.
- **Neighbourhood swap** (`R_NF_CTRL[2]`): where the field is ≥ 128 the shape's Moore bit is
  flipped (von Neumann ↔ Moore, cross ↔ circle).
- **Rule B regions** and **injection gate**, above.

### Registers

| Reg | Field | Meaning |
|---|---|---|
| 0 | [0] | run: the CA steps |
| 1 | (write) | reseed |
| 2 | [4:0] | states *N* (2..16) |
| 3 | [5:0] | threshold *T* (1..48); generations: lowest birth count |
| 4 | [7:0] | frame divider: one generation every *div* + 1 frames |
| 4 | [8] | generation crossfade (see [Feedback-and-Colour](Feedback-and-Colour.md#generation-crossfade)) |
| 5 | [15:0] | noise: injection probability / 65536 per cell per generation |
| 58 | [1:0], [3:2] | radius (0 = 1), shape |
| 86 | [6], [5:0] | family (0 cyclic, 1 generations); highest birth count *b_hi* |
| 87 | [5:0], [13:8] | survival range *s_lo*, *s_hi* |
| 92 | [0] on, [1] regions from the picture, [2] family, [8:3] threshold, [14:9] *b_hi* | rule B |
| 93 | [5:0], [11:6] | rule B survival range |
| 94 | [7:0] | rule B: field (or picture) threshold |
| 52 | [0], [1], [2] | reseed from field, inject field states, field picks neighbourhood |
| 53 | [7:0] | injection gate: field ≥ this |
| 54 | [7:0] signed | field → threshold depth |

In reduced-flash mode the flash governor slows the CA: while it is calming, up to 3 extra frames
per generation are added to the divider.

### Activity and the governor

The CA counts the cells **its rule** changed in each generation. The count is scaled to 1080p's
129 600 cells so that limits mean the same on the LCD grid, and reported in status 0x82/0x83
together with a generation counter (0x81). A cyclic CA tends either to freeze into a static maze or
to boil into noise. The **activity governor** in the brain keeps it on the edge between the two.
With too little activity it adds noise, then lowers the threshold, then reseeds. With too much it
backs off in the reverse order. Inside the band it relaxes slowly, so it keeps probing the edge
instead of locking in. The brain also guards against cyclic rules that would lock-step (its own
minimum threshold for the chosen neighbourhood and state count), and it discovers and curates new
rules. See [Brain](Brain.md).

## Strange attractor (`attractor.v`)

The attractor engine iterates a 2-D map or curve and plots up to `density` × 256 points per frame
(register 65 `[15:8]`; at most 65 280). Each point is a **deposit**: a one-byte write of light into
the top byte of the stored feedback word at its cell. The SDRAM byte mask leaves the colour
untouched.

![A de Jong attractor: a veil of points over the automaton](images/shots/attractor-dejong.jpg)

### How deposits combine

When the compositor reads a word, it adds the light byte to all three channels of the feedback
pixel, saturating, **before** decay, colour shift and blend. A deposit is therefore white light
that the feedback then tints, decays, zooms, rotates, smears and carries. Points glow, leave
trails and drift with the flow. The compositor's own write-back clears the light byte, so a
deposit counts once.

Where a point is written depends on where the compositor is in the frame:

- rows the compositor has already written back this frame: into the buffer it is **writing**, to be
  read next frame;
- rows more than 8 rows below the compositor's current row: into the buffer it is **reading**, to be
  read later this frame (and also seen by the geometry engine's row fetch);
- rows near the current row: skipped.

Points are **paced** over the frame: by compositor row *r*, at most (*r* + 1)/GH of the budget may
have been drawn, so no band of the picture gets more than its share. The attractor is the
lowest-priority SDRAM client. When starved it draws fewer points and never stalls anything else.
Status 0x9D reports the points actually drawn last frame. The brain uses it to keep the brightness
steady: when fewer points get through, it raises the light per point.

The attractor runs only while feedback is on (deposits need the stored frame).

### Families

Register 89 `[1:0]` and register 85 `[4]` select the family: the family number is {85 `[4]`, 89 `[1:0]`}.

![The mandala family](images/shots/mandala.jpg)

The parameters *a*, *b*, *c*, *d* are signed bytes (registers 79 and 80). The state is Q2.14 in
[−2, 2), and that range spans the screen (cells per unit = GW/4 horizontally, GH/4 vertically).
Points outside are skipped, not clipped.

| Family | Map | Look |
|---|---|---|
| 0 de Jong | x' = sin(a y) − cos(b x), y' = sin(c x) − cos(d y) | veils, curls, dust, collapsed points |
| 1 Clifford | x' = sin(a y) + c cos(a x), y' = sin(b x) + d cos(b y), drawn at half scale | denser flowing ribbons |
| 2 IFS | chaos game of z' = A z + 3/4 or z' = B z − 3/4, A = 0.75(a + ib)/128, B = 0.75(c + id)/128 | dragons, Lévy curves, spirals, dendrites |
| 3 IFS + sine fold | as 2, then x, y → sin(πx/2), sin(πy/2), drawn at twice the scale | folded, cushioned versions of 2 |
| 4, 7 mandala | dots on z(t) = g(e^{it} + r1 e^{i(k1 t + p1)} + r2 e^{i(k2 t + p2)}) | dotted rosettes, like spirograph or epicycle drawings |
| 5 flame | as 2 with offsets ±1, each result then turned by its own radius (the *swirl*): x' = x sin t − y cos t, y' = x cos t + y sin t, t = π r²/2 | galaxy-like whorls, folded veils |
| 6 flame, one swirl | as 5, with the swirl after the first map only | thin nested curls |

**Mandala**: n-fold rotational symmetry with n = 3 + *a*[4:2] (3..10). k1 = 1 + n·m1 and
k2 = 1 + n·m2, with m1 = *a*[7:5] and m2 = *c*[7:5] (signed); r1 = *b*/128, r2 = *d*/128. The two
phases p1 and p2 turn slowly at different rates, so the figure rotates and breathes. *t* steps by
the golden ratio of a turn per dot, starting from 0 each frame, so any dot count spreads evenly and
stays put. The x axis is scaled by GH/GW to keep the figure round. The scale g keeps its reach at
about 92 % of the half-height whatever the radii. The dot count follows a density walk (512 ×
(1 + density[6:3])) but never drops below what the curve's length needs to be made out, up to
16 384.

**Flames** (families 5 and 6) are two-map *fractal flames*: an IFS whose maps are followed by a non-linear
variation. The swirl reuses the IFS steps, so a swirled point takes three times as long as an IFS point.

![A flame with one swirl: nested curls of points](images/shots/flame.jpg)

All families share one multiplier and one quarter-wave sine table.

### Music phase portrait

With register 89 `[2]` set (overriding the family), each point is (s[t], s[t − d]) of the audio
itself: the FPGA's 24.2 kHz mono sample stream (`audio_tap.v`), with *t* random within the last
512 samples (21 ms), or 128 samples (5 ms) with register 85 `[3]`. A steady tone draws a closed
loop, chords draw braids, noise draws a cloud, and silence draws nothing (points within ~1/64 of
the centre are skipped).

- Register 89 `[7:6]`: two one-pole low-passes before the portrait (off, ~500, ~250, ~120 Hz), so
  it follows bass and voice fundamentals rather than cymbals.
- Register 89 `[3]` = 0: delay and gain follow the music. The delay is a quarter of the dominant
  period (from zero-crossing gaps), so a pure tone draws a circle. The gain, ×1..×8 in powers of
  two, brings the running peak to the outer half of the screen. With `[3]` = 1, the delay is
  2|*a*| + 1 samples and the gain |*b*|/16.

The brain steers the portrait: it picks the low-pass and the auto/manual mode from the music's
tonality, uses the short window for less noisy music, scales the light with onsets and locked beats,
raises the point count when the music is louder than usual, and switches the portrait off in silence.

### Registers

| Reg | Field | Meaning |
|---|---|---|
| 65 | [7:0] | light per point; 0 = off, *n* > 0 gives 48 + *n*/2 (off or clearly visible, never faint dust) |
| 65 | [15:8] | points per frame / 256 |
| 79 | [7:0], [15:8] | *a*, *b* (signed) |
| 80 | [7:0], [15:8] | *c*, *d* (signed) |
| 85 | [2:0] | motion depth of *a*..*d* (applied by the brain) |
| 85 | [3], [4] | portrait short window; family bit 2 (mandala, flames) |
| 89 | [1:0], [2], [3], [7:6] | family; portrait; portrait manual delay/gain; portrait low-pass |

Reduced-flash mode caps the light at 96, and the flash governor removes it entirely while it is
calming.

**Coupling**: the brain moves *a*..*d* every frame along the Lorenz
attractor's x, y, z and an LFO (depth from register 85 `[2:0]`), so the figure morphs continuously
between curves, veils, dust and points. Drift changes the family and density. See [Brain](Brain.md).

## Noise field (`noise_field.v`)

The noise field is one 8-bit value per cell. It is generated a row at a time, row *s* + 2 while
row *s* is on screen, into a ring of three row buffers. The CA (row *s*) and the compositor (row
*s* + 1) therefore always read finished rows. It is never shown directly (except with
`R_NF_CTRL[3]`, which displays it in grey). Instead it supplies **spatial variation**: slow,
drifting regions where the automaton and the feedback behave differently.

    field = saturate( sum over layers of weight × layer / 256 )

| Layer | Content | Weight register |
|---|---|---|
| 0 | noise on a 64-cell lattice | 46 |
| 1 | noise on a 32-cell lattice | 47 |
| 2 | noise on a 16-cell lattice | 48 |
| 3 | noise on an 8-cell lattice | 49 |
| 4 | white noise, new every frame | 50 |
| 5 | the picture layer (below) | 62 |

- Each lattice layer is either **value noise** (a random value per lattice point, smoothstep
  blended: soft blobs) or **gradient noise** (a random direction per lattice point, one of eight:
  flowing ridges and valleys without lattice-aligned plateaus). `R_NF_CTRL[7:4]` holds one bit per
  layer.
- The four lattices **drift** in different directions at `R_NF_DRIFT`/256 cell per frame
  (layer 0: (+d, +d/2), 1: (−3d/4, +d/2), 2: (+d/2, −d), 3: (−d, −d/4)), so the sum keeps changing
  shape rather than sliding.
- A write to register 1 picks a new random seed.
- Each cell also carries a ninth bit: "the picture is brighter than `R_PICTHR` here", used for the
  rule B regions.

Where the field is used:

| Consumer | Effect | Register |
|---|---|---|
| CA | local threshold, injection gate, injected state, neighbourhood swap, reseed source, rule B regions | 52, 53, 54, 92–94 |
| Compositor | local mix and decay (when `R_NF_CTRL[9:8]` = 0) | 55, 56 |
| Compositor | local blend mask (source 0) | 95 |
| Compositor | turbulence storms, depth of field, Truchet pattern (when selected as source) | 28, 29, 23 |

## Picture layer

The compositor keeps a downsampled copy of its own output: one byte per block of 2 × 2 cells
(240 × 135 blocks at 1080p, 200 × 120 on the LCD). Register 64 `[1:0]` selects brightness
((r + 2g + b)/4), red, green or blue, and `[2]` inverts it. A block is written while its rows are
composed, after the noise field has read that part of the frame, so the field always sees the
complete **previous** frame.

As layer 5 of the noise field, weighted by register 62, it closes a loop: **picture → field → CA
threshold, injection and rules → palette → picture**. Bright regions can speed up or slow down the
automaton under them, seed it, or switch it to rule B. Since the loop gain can be high, reduced-flash
mode caps the weight at 128 (half the maximum) and removes the layer while the flash governor is
calming.

## Overlay: the no-brain caption

`nobrain.v` is not a generator in the artistic sense, but it does write into the output. If no
register write has arrived 20 s after configuration, a white-on-black caption ("BRAIN NOT RUNNING /
POWER FROM A USB CHARGER, / NOT A COMPUTER") is drawn over the finished picture after the output
glitch, until the first write. It shows when the board is on a computer's USB port, where the
BL616 stays a debugger and the brain never starts.
