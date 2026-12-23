# Feedback and colour

This page covers everything between "the CA has a state for this cell" and "a pixel leaves the
board": the feedback loop and its effects (`feedback.v`), the palette, the generation crossfade
(`xfade.v`), the display-side smoothing (`smooth.v`) and output glitch (`oglitch.v`), drift, and
the hardware part of reduced-flash mode.

For each effect the page gives what it looks like, how it works, its registers (decimal number,
`[bits]`), whether it is **in the loop** (it compounds frame after frame) or **display only**, and
what it is coupled to. The exact stage order is on [Architecture](Architecture.md#order-of-stages).

> **In the loop vs display only.** The compositor writes its result back to SDRAM and reads it
> again next frame through the transform. An effect applied before that write-back is applied
> again to its own result every frame, 30 times a second: a 2° rotation becomes a spiral, a slight
> blur becomes smoke, a colour shift becomes a rainbow. Display-only effects (the geometry engine,
> smoothing, output glitch) change only what you see. Switch them off and the underlying picture
> is unchanged.

## Modulation and the brain

In the release, the [Brain](Brain.md) writes most continuous registers every frame. For 19 of them
(the **modulation targets**) it adds a modulation to a base value: base + source × depth / 128,
where the source is one of 31 signals or none (Lorenz x/y/z, two LFOs, CA activity, the activity and
structure governors' levels, feedback brightness, audio level/bass/mid/treble/beat, roughness, contrast, beat ramp and wave, novelty, energy,
spectral features, coupled oscillators). Each target's route register holds `[4:0]` the source and
`[15:8]` the signed depth.

| Target | Register affected | Route register |
|---|---|---|
| 0–4 palette offset, step, phase R/G/B | 17, 16, 20, 21, 22 | 32–36 |
| 5–7 CA noise, threshold, states | 5, 3, 2 | 37–39 |
| 8–13 feedback zoom, rotation, shift x/y, centre x/y | 14, 15, 27, 28, 30, 31 `[7:0]` | 40–45 |
| 14 picture weight | 62 | 66 |
| 15 output glitch amount | 83 `[7:0]` | 67 |
| 16 memory glitch amount | 69 `[7:0]` | 72 |
| 17 turbulence strength | 73 `[7:0]` | 75 |
| 18 write-back filter | 74 `[15:8]` | 76 |

The FPGA itself sees only the final values. The routes, the [drift](#drift) of base values and the
couplings described below all happen in the brain; the hardware limits all happen in the FPGA.

## Feedback transform

**Looks like**: the whole picture zooming into or out of a point, spinning, sliding. Because it
is iterated, a steady zoom gives a tunnel and zoom plus rotation gives a spiral vortex.

**How**: for every cell (c, r) of the new frame, the compositor reads the previous frame at

    (u, v) = C + s·R(θ)·((c, r) − C) + (tx, ty) + dither

with s = 1 + zoom/512, θ = rot/1024 rad (cos θ ≈ 1 − θ²/2), and C the centre. The products are
formed once per frame and once per row on one shared sequential multiplier. Along a row the source
point then steps by a constant (s·cos θ, s·sin θ) per cell, in Q12.16 fixed point. The source is
wrapped round the torus and rounded down to a cell, with **no interpolation**: the read is
nearest-cell.

**Sub-cell dither** (`R_FB[4]`): motion slower than half a cell per frame would round to zero and
freeze. Each frame a fraction of a cell is added to the source point, taken from low-discrepancy
sequences (steps of 1/√2 and √2 − 1). Rounding errors then cancel, and slow motion happens at
near-regular intervals instead of in bursts.

| Reg | Field | Meaning |
|---|---|---|
| 11 | [0] | feedback on (forced on in reduced-flash mode) |
| 11 | [4] | sub-cell dither |
| 14 | [7:0] signed | zoom: scale 1 + zoom/512 per frame (negative = zoom in) |
| 15 | [7:0] signed | rotation: rot/1024 rad per frame (up to ~7° per frame) |
| 27, 28 | [7:0] signed | shift x, y: 1/16 cell per frame |
| 30, 31 | [7:0] signed | centre: (GW/2 + 2·cx, GH/2 + cy) cells |

**In the loop.** Couplings: modulation targets 8–13. Drift drives them from sources such as the Lorenz
system, the LFOs or the beat's phase (ramp and wave); where a jump would pick a level envelope, it uses the
beat's phase instead, so motion pulses with the tempo. While the flash
governor is calming, zoom, rotation and shift are scaled down by >> 2, 4 or 6 according to the
calm level (a fast transform reshuffles the picture, and a high mix alone cannot hold it still).

### Mode 7 (perspective in the loop)

**Looks like**: streaks and beams pouring toward or away from a horizon line, like a floor or
ceiling rushing past. Because the perspective is applied to the fed-back picture every frame, the
effect is a flow toward the vanishing line, not a static textured floor.

**How**: each row's read is scaled about the centre by σ(r) = 1/D with
D = 1 + p·(r − horizon)·8/65536 on both builds. This needs one serial division per row. The tilt p and the horizon glide one step per frame toward their register values. σ is capped, and
rows past the cap become a flat band.

| Reg | Field | Meaning |
|---|---|---|
| 11 | [8] | on (off: the tilt glides back to 0, at which point the transform is bit-exact with the plain one) |
| 11 | [10:9] | cap: σ ≤ 1.25, 1.5, 2, 3 |
| 11 | [11] | fog: depth of field by distance (σ) instead of its own source |
| 12 | [15:8] signed | tilt p (> 0 floor, < 0 ceiling) |
| 13 | [15:8] | horizon row × GH/256 |

**In the loop.** The brain sets the horizon from the tilt (a floor's at the top, a ceiling's at the
bottom). Reduced flash: σ ≤ 1.5 and σ ≥ 1/2. While calming, the tilt glides to 0.

### Turbulence

**Looks like**: the picture swirling and folding like stirred liquid or heat haze. With meander
and storms the regular sine lattice breaks into patches of calm and gusty weather.

**How**: two shears on the source point. Each **row** moves sideways by A·sin(φy + k·row) and each
**column** up or down by A·sin(φx + k·col). Each shift depends only on the other coordinate, so the
map preserves area. Iterated through the feedback it mixes chaotically, like Chirikov's standard
map. The phases drift every frame (y at 1.5 × the speed of x).

- **Meander**: each row's shear phase is itself bent along the row by B·sin(φm + k2·col) (and
  likewise for columns), with φm creeping at half the wind speed. The straight lattice lines
  become wandering ones.
- **Storms**: the amplitude is scaled per cell by 2·(v − 16·threshold), clamped to 0..1, where v
  comes from the row above: the noise field, the picture's brightness, the CA state, or field XOR
  picture. Turbulence then appears only in some regions.

| Reg | Field | Meaning |
|---|---|---|
| 73 | [7:0] | amplitude A: 1/32 cell per unit (255 ≈ 8 cells) |
| 73 | [15:8] | scale: k = 16n/65536 turn per cell (wavelength 4096/n cells) |
| 74 | [7:0] signed | phase speed: 16n/65536 turn per frame |
| 27 | [11:8], [15:12] | meander amount B (n/32 turn), meander wavenumber (wavelength 2048/n cells) |
| 28 | [8] on, [10:9] source, [11] invert, [15:12] threshold | storms |

**In the loop.** Couplings: target 17 (strength). The brain's **gusts** set the phase speed: it
jumps on locked beats and now and then reverses, and intense music adds a level. Reduced flash:
A ≤ 64 (2 cells per frame), and it is braked like the transform while calming.

## Memory glitch

**Looks like**: "circuit-bent" video memory. Horizontal bands of the picture are read from the
wrong place (blocky repeats, XOR-scrambled tiles, slipped rows) or with corrupted colour bits.
Because the bent pixels are fed back, the damage is blended, decayed and smeared over the following
frames rather than flickering.

**How**: per grid row, a band starts with probability amount/256 and lasts up to 4·band + 4 rows.
Within a band the enabled kinds apply to every read:

| Reg | Field | Meaning |
|---|---|---|
| 69 | [7:0] | amount (band start probability / 256 per row) |
| 69 | [9:8] | band length |
| 69 | [12] | address bends: low address bits cleared (71 `[2:0]`), XOR on column (70 `[7:0]`) and row (70 `[15:8]`) |
| 69 | [13] | data bends: low colour bits cleared (71 `[5:3]`), XOR (71 `[15:8]`), channel rotation (71 `[7:6]`) |
| 69 | [15] | slip: a random column offset per band |

Bits 69 `[11:10]` and `[14]` are unused. Bends that would land outside the picture read the cell unbent.

**In the loop.** Couplings: target 16. The brain also rations glitches into "seasons": a 1-in-4
chance, re-drawn every 3–8 minutes, that glitches may show at all. Reduced flash: amount ≤ 48,
address bends and slips only, off while calming.

## Deposits

Attractor light is added to the feedback pixel here, before decay. See
[Generators](Generators.md#how-deposits-combine).

## Decay, mix and the local field

**Decay** multiplies the feedback pixel by decay/256 every frame. It sets how long trails last:
at 250 a trail halves in about a second, at 200 in about 3 frames. **Mix** is the feedback's weight
against the palette colour (blend mode 0).

**Local mix and decay**: both can vary per cell with a local value v (0..255):

    mix_local   = mix   + (v − 128) × R_NF_MDEPTH / 128
    decay_local = decay + (v − 128) × R_NF_DDEPTH / 128

v comes from `R_NF_CTRL[9:8]`: 0 the noise field (regions of long and short memory drift
across the picture), 1 the feedback pixel's **own brightness** (a nonlinear feedback gain: bright
things can persist while dark ones fade, or the reverse), or 2 the CA state (each state its own
persistence).

| Reg | Field | Meaning |
|---|---|---|
| 12 | [7:0] | mix (feedback weight; in mode 2: the CA's weight is (255 − mix)/256) |
| 13 | [7:0] | decay (/256) |
| 52 | [9:8] | local value source: 0 field, 1 feedback brightness, 2 CA state |
| 55, 56 | [7:0] signed | local mix depth, local decay depth |

Floors: reduced-flash mode holds mix ≥ 128 + calm/2 and decay ≥ max(160, calm). The generation
crossfade raises the mix floor and holds decay at 255 (below). **In the loop.**

### Structure governor

**Purpose**: strong feedback can turn the picture into flat haze or into fine noise. The
structure governor detects both and lowers the decay until the automaton's structure shows again.

**How**: every frame the compositor measures, both on the composite and on the CA's palette
colours alone:

- **contrast**: mean |L − mean L|
- **roughness**: mean |L(k) − L(k−1)| / mean |L(k) − L(k−4)| along rows (128 = 1.0, which means
  neighbouring cells are uncorrelated, i.e. noise)

If the composite is rougher than the CA by more than the margin, or its contrast falls below a
fraction of the CA's, the governor level rises by `rate` per frame (up to `max`). Otherwise it
falls by 1 per frame. The decay used is decay × (1 − level/256).

| Reg | Field | Meaning |
|---|---|---|
| 59 | [0], [7:4], [15:8] | on, rate, maximum level |
| 60 | [7:0], [15:8] | minimum contrast (fraction of the CA's / 256), roughness margin (/128) |

Statistics are in the status words (contrast and roughness 0x95 composite, 0x96 CA; brightness
0x98; level 0x97). The brain uses them as modulation sources and for its own curation.

## Colour shift

**Looks like**: colours cycling through the spectrum as they are fed back, so trails become
rainbows.

**How**: the feedback pixel gets +s, +2s, +3s added to R, G, B every pass. The 8-bit channels wrap
around, which is what makes the hues cycle.

| Reg | Field | Meaning |
|---|---|---|
| 29 | [7:0] | s |

**In the loop.** Reduced flash: s ≤ 2, and the channels stop at 255 instead of wrapping (a wrap
turns a bright channel dark in one frame). It is paused during a crossfade and while calming.

## Blend modes

The palette colour c of the cell's CA state and the decayed, shifted feedback pixel f combine:

| Mode (11 `[3:1]`) | Result | Look |
|---|---|---|
| 0 mix | c + (f − c)·mix/256 | smooth trails, the default |
| 1 max | per channel max(c, f) | glowing, additive-looking trails without overflow |
| 2 add | f + c·(255 − mix)/256, wrapping | bright, banded, posterised wraps |
| 3 xor | c XOR f | hard digital patterns |
| 4 difference | \|c − f\| | edges and inverted ghosts |
| 5 key | f where the CA state is 0, else c | the automaton over a feedback background |

Modes 6 and 7 behave as 5.

**Local blend** (register 95): where a mask value is at or above a threshold, the cell uses a
second blend mode. Harsh modes (add, xor) can then appear in patches instead of over the whole
picture.

| Reg | Field | Meaning |
|---|---|---|
| 95 | [0] | on |
| 95 | [3:1] | the alternative mode |
| 95 | [5:4] | mask source: 0 noise field, 1 feedback brightness, 2 CA state |
| 95 | [13:6] | threshold |

**In the loop.** Reduced flash allows only mix and max (both the main and the local mode); while
calming every cell uses mix.

## Truchet tiles

**Looks like**: woven knots and rivers (quarter arcs), or mazes (diagonals), laid over the
picture. The lines glow with the blended picture and the spaces between them show the decaying
feedback.

**How**: the grid is cut into square tiles of 4, 8 or 16 cells. Each tile shows one of two
mirror-image patterns, and neighbouring tiles' lines join up. The pattern bit comes from a source
(below), XORed with a fixed pseudo-random bit per tile (a maze even where the source is uniform) or
with a checkerboard (a regular weave). It is latched at the tile's first cell, so a tile keeps one
pattern for the frame. On the lines the cell shows the normal blend. Off the lines it shows the
feedback alone, faded (or black with feedback off).

| Reg | Field | Meaning |
|---|---|---|
| 23 | [1:0] | style: 0 off, 1 quarter arcs, 2 diagonals, 3 arcs inverted (the lines cut out) |
| 23 | [3:2] | tile: 4 << n cells (n = 3 as 2) |
| 23 | [5:4] | line width (1..4 eighths of the tile) |
| 23 | [7:6] | which bit of the source picks the pattern (CA state bit n; brightness or field bit 4 + n) |
| 23 | [8] | 0 hashed per tile, 1 checkerboard |
| 23 | [10:9] | off-line fade per frame: ×1, ×7/8, ×3/4, ×1/2 |
| 23 | [12:11] | pattern source: 0 CA state, 1 the feedback picture's brightness, 2 the noise field |

With source 1 the lines' own glow decides the next tiles, a loop through the feedback's zoom and
rotation.

**In the loop.** Couplings: the brain widens the lines for a few frames on each locked beat (not in
reduced-flash mode). Reduced flash: the bit select [7:6] is limited to 2 or 3 (higher bits, slower flips),
and the fade is at most ×3/4.

## Write-back filter

Applied to each row as it is written back to SDRAM, one row late (it needs the row below). The
display shows the **unfiltered** composite. Only the stored frame is filtered, but that is what the
next frame is built from (and what the geometry engine's row fetch shows).

**Blur / sharpen** (register 74 `[15:8]`, signed f), per channel:

    out = C + (k1·L1 − k2·L2) / 512,   Ld = (sum of the 4 neighbours at distance d) − 4C

- f > 0: k1 = min(f, 64), k2 = 0. This is diffusion: smoke and soft gradients. k1 ≤ 64 keeps it
  stable, so no spatial pattern changes sign between frames and it never flickers.
- f < 0: k1 = 64, k2 = |f|. Blur at distance 1 and sharpening at distance 2 make a band-pass:
  patterns about 4 cells across grow (Turing-like spots and stripes) while the one-cell
  checkerboard is damped.

**Thermal erosion** (register 88 `[8]` = 1, replacing blur/sharpen): each channel is treated as a
height field. Across each edge to the 4 neighbours, the part of the height difference above the
talus T slides downhill:

    out = C + k·Σ sign(n − C)·max(|n − C| − T, 0) / 512,   k = min(|f|, 64)

Steep one-cell grain collapses, while plateaus, slopes at the talus angle and terraces remain.
T = 0 is plain blur.

**Depth of field**: each cell gets a blur level 0..3 from the distance between its depth value
and a focus value. The depth comes from the noise field, the picture, the CA or field XOR picture
(or, with Mode 7 fog, the perspective distance). Out-of-focus cells get a blur strength k1 of at
least 16, 32 or 64 (levels 1, 2, 3); sharpening is halved at level 1 and dropped at levels 2 and 3.
Depth of field does not act while erosion is on.

| Reg | Field | Meaning |
|---|---|---|
| 74 | [15:8] signed | filter f |
| 88 | [7:0], [8] | talus T; erosion instead of blur/sharpen |
| 29 | [8] on, [10:9] depth source, [12:11] zone depth (0 deep..3 shallow) | depth of field |
| 30 | [15:8] | focus |

**In the loop.** Couplings: target 18. Reduced flash: no sharpening while calming (blur and erosion
stay, since they only flatten).

## Palette

**Looks like**: the colours of the automaton's states, slowly cycling.

**How**: 16 entries, rebuilt in vertical blanking every frame (`cyclic_ca.v`). For state i:

    t   = i·step + offset + drift        (drift += speed every frame)
    R,G,B = tri(freq_c·t + phase_c)       tri: 8-bit triangle wave 0..255..0

The step is capped so that N·step·max(freq) ≤ 512: the N states span at most two cycles of the
fastest channel. Otherwise neighbouring states land far apart in colour and the automaton's waves
read as noise. All products are shift-and-add.

| Reg | Field | Meaning |
|---|---|---|
| 16 | [7:0] | step |
| 17 | [7:0] | offset |
| 18 | [7:0] signed | speed (drift per frame) |
| 19 | [3:0], [7:4], [11:8] | frequency multipliers R, G, B |
| 20, 21, 22 | [7:0] | phases R, G, B |
| 52 | [3] | show the noise field in grey instead of the palette (not in reduced-flash mode) |

**In the loop** (the palette colour is what gets blended and fed back). Couplings: targets 0–4. In
reduced-flash mode the brain moves these targets by at most 3 steps per frame, and the compositor
pulls every palette colour 3/4 of the way toward the automaton's mean brightness (register 68 `[5:4]` lowers
this to 11/16, 5/8 or 1/2, except while calming). The offset is the
same on R, G and B, so the hue stays and state changes shift hue rather than brightness. Saturated
red is softened (green and blue raised to at least ~0.44 × red). Register 68 `[3:2]` adds back
colour strength at the same brightness (0, 1/4, 1/2, 1 × each channel's distance from the colour's
luminance); it is off while calming.

## Generation crossfade

**Looks like**: a slow automaton morphing smoothly from one generation to the next, instead of
jumping and then holding (a visible stutter).

**How** (`xfade.v`): with one generation every N frames, the mix gets a floor of 256 − 256/r,
where r is the number of frames left in this step (up to 16). The automaton's weight therefore runs
1/N, 1/(N−1), ..., 1: a straight-line fade to the new generation. While it runs, decay is held at
255 (otherwise the mostly-fed-back picture dims during the step and recovers at its end, a sawtooth
flicker), the local mix modulation and colour shift pause, and the mix rounds to nearest instead of
down.

| Reg | Field | Meaning |
|---|---|---|
| 4 | [8] | crossfade on (only acts when the frame divider 4 `[7:0]` is non-zero) |

**In the loop.**

## Display stages

### Geometry engine

Mirrors, kaleidoscopes, lenses, drums, tiles, floors, light sweeps and vignettes are all programs
on the geometry engine, which sits between the compositor and the smoothing. It can replace a row of
the line buffer with a fetch along any line through the stored frame, choose the cell column shown
at each pixel, and multiply each pixel's brightness. **Display only.** See
[Geometry-Engine](Geometry-Engine.md) and [Effects](Effects.md).

The mirror settings (registers 78, 89 `[5:4]` and `[15:8]`, 90, 91) are not read by the FPGA
hardware. They are the brain's settings for its mirror programs on the geometry engine.

### Smoothing

**Looks like**: soft interpolation between cells instead of visible 4 × 4 (or 2 × 2) blocks.

**How** (`smooth.v`): each pixel blends its cell with the cell to its left (and, bilinear, the cell
above, from a one-row cell buffer). The weights are (2s + 1)/(2·cell size) for the pixel's position
s inside the cell. The picture moves half a cell right and down, and the left column and top row
use their own cell. The latency is a fixed 8 clocks in every mode, so switching never shifts the
syncs.

| Reg | Field | Meaning |
|---|---|---|
| 11 | [6:5] | 0 off (blocks), 1 horizontal, 2 (or 3) bilinear |

**Display only.** The feedback and the CA always see crisp cells.

### Output glitch

**Looks like**: sharp, pixel-exact tears on the finished picture: rows slipped sideways, rows
repeated as streaks, colour bit-crush and XOR, horizontal pixel blocks. Unlike the memory glitch
these are not fed back. They appear and vanish cleanly.

**How** (`oglitch.v`, after smoothing): rows are glitched in bands. A band picks a random
non-empty subset of the enabled kinds and a random horizontal offset:

| Kind (83 `[13:10]`) | Effect |
|---|---|
| [10] slip | the band is shifted sideways, wrapping (from a one-row pixel buffer) |
| [11] hold | the row buffer stops updating: the band repeats the row above it (streaks) |
| [12] colour | low bits cleared (84 `[2:0]`), XOR (84 `[15:8]`), channel rotation (84 `[7:6]`) |
| [13] pixel | sample-and-hold every 2^(pix+1) pixels (84 `[5:3]`; one step smaller on the LCD) |

**Triggers** (83 `[15:14]`):

- 0: random. A band starts with probability amount/256 per pixel row.
- 1: picture edges. A band starts where a row's mean brightness differs from the row above's by
  more than a threshold that falls as the amount rises. On 1080p that is about (255 − amount)/30
  on the r + 2g + b scale. The LCD's rows are shorter, so there the threshold is about
  (255 − amount)/12.5. Tears then follow horizontal structure in the picture.
- 2: random or edges.
- 3: random or edges, and the slip follows the row's brightness instead of chance (bright rows tear
  further).

Band length (83 `[9:8]`): up to 7, 31, 127 or 255 rows. A **token budget** (one token per 8 rows,
at most 135 saved) limits glitched rows to about 1/8 of the picture on average, in bursts. Only
while the amount is ≥ 192 (a modulation peak) is the budget lifted, so whole-screen glitching stays
rare.

| Reg | Field | Meaning |
|---|---|---|
| 83 | [7:0] | amount |
| 83 | [9:8], [13:10], [15:14] | band length, kinds, trigger |
| 84 | [2:0], [5:3], [7:6], [15:8] | colour crush, pixel size, channel rotation, colour XOR |

**Display only.** Couplings: target 15 and the brain's glitch seasons. Reduced flash: amount ≤ 24,
no colour kind, and **steady** layouts: the random band layout is replayed for 16 frames, so bands
change about twice a second, not 30 times. Picture-triggered bands still follow the picture. The
flash governor's calm stops it entirely. The flash governor measures the compositor's output and
cannot see this stage, so these rules are its only limits.

## Drift

Drift keeps the system from settling: it walks the base values of the settings, and the brain then
modulates them. It runs on the [Brain](Brain.md). Its table is generated from `tools/drift_table.py`.

- **Walkers**: four walkers each pick one of ~137 continuous settings from the enabled groups,
  choose a random target inside that setting's allowed range, glide there one step per period, and
  pick another.
- **Groups**: colour (palette), feedback (mix, decay, transform, turbulence, filter, erosion, local
  blend, depth of field, Mode 7, mirror and camera settings), texture (noise field weights, CA
  noise, picture weight, attractor, Truchet), motion (modulation depths, LFO and Lorenz speeds,
  oscillators, mirror geometry, Truchet geometry), rule (rule B, activity floor) and glitch (amounts and XOR
  patterns).
- **Jumps**: at intervals (and, with music, on section changes, timed to a downbeat or phrase
  start when the brain hears a stable bar), a discrete setting changes at once: a curated CA rule,
  glitch kinds or patterns, the blend mode, a palette frequency, a noise-field switch, the picture
  layer's channel, or a modulation source.
- Loud music doubles the walking speed.

The brain adds more on top (curation, rule discovery, energy chapters). See [Brain](Brain.md).

## Reduced-flash mode

Reduced-flash mode **reduces** the risk of photosensitive reactions. It does not make the output
safe. Read [Photosensitivity](Photosensitivity.md) first.

| Reg | Field | Meaning |
|---|---|---|
| 68 | [0] | on |
| 68 | [1] | automatic: on from power-up until something on the control link first writes register 68, and whenever nothing has arrived on the control link for 10 s; unless the full-flash jumper is fitted |
| 68 | [3:2] | chroma boost (above) |
| 68 | [5:4] | brightness pull: how far each palette colour moves toward the mean brightness (0 3/4, 1 11/16, 2 5/8, 3 1/2; always 3/4 while calming) |

The **full-flash jumper** (FPGA pin 85, J6 pin 4, to GND; sampled every frame, 8 frames alike to
change; status 0x85 bit 15) turns off the automatic default. The standalone brain reads it once at
start-up and sets bit 0 unless the jumper is fitted. See [Hardware](Hardware.md).

### Hardware limits while on

| Effect | Limit |
|---|---|
| Feedback | always on (a temporal low-pass) |
| Blend | mix or max only (main and local mode) |
| Mix, decay | mix ≥ 128 (rising toward 255 with calm), decay ≥ 160 |
| Palette | pulled 3/4 toward the mean brightness (less with register 68 `[5:4]`); red softened; rate-limited by the brain |
| Colour shift | ≤ 2, saturating instead of wrapping |
| Turbulence | ≤ 2 cells per frame |
| Mode 7 | σ between 1/2 and 1.5 |
| Truchet | bit select [7:6] limited to 2 or 3; fade ≤ ×3/4 |
| Memory glitch | amount ≤ 48; address bends and slips only |
| Output glitch | amount ≤ 24; no colour kind; layouts held 16 frames |
| Attractor light | ≤ 96 |
| Picture weight | ≤ 128 |
| Geometry engine | receives the flag and applies its own limits (see [Geometry-Engine](Geometry-Engine.md)) |

### Flash governor

The flash governor follows the general-flash rule of ITU-R BT.1702 / WCAG 2.3.1: it counts
brightness transitions per screen area. It works on the compositor's output (`feedback.v`):

1. The picture is cut into tiles: 16 × 9 tiles of 30 × 30 cells on 1080p, 10 × 12 tiles of
   40 × 20 cells on the LCD. Each tile covers about the same share of the screen. Each frame
   gives a tile's mean brightness.
2. A **transition** is counted when the mean moves away from the last extreme, in the opposite
   direction to the last transition, by at least 20 levels (16 when that extreme is 150 or more,
   12 when it is 200 or more: about 0.1 in relative linear luminance, since the mean is
   gamma-coded).
3. Each tile keeps a leaky count: +16 per transition, and it loses 1/32 of its value every frame.
   A tile is **at risk** at a
   count ≥ 64, which is about 1.9 flashes per second or a burst of 4 transitions.
4. If 2 or more tiles are at risk, `calm` rises by 32 per frame (up to 255). Otherwise it falls by
   1 per frame. It is 0 when reduced-flash mode is off.

While calm ≥ 64 (**calming**), on top of the limits above:

- every blend becomes mix, with the mix floor at 128 + calm/2 and the decay floor at max(160,
  calm)
- zoom, rotation, shift and turbulence are braked (>> 2, 4 or 6)
- the CA slows by up to 3 frames per generation
- the colour shift, chroma boost and sharpening stop, and the brightness pull returns to 3/4
- the memory glitch, the output glitch, the attractor and the picture layer are switched off
- the Mode 7 tilt glides back to 0

Status 0x9B holds calm `[7:0]` and the number of tiles at risk `[15:8]`.

The governor measures the composite, before the geometry engine, smoothing and the output glitch.
The display stages are limited by their own reduced-flash rules (above and on
[Geometry-Engine](Geometry-Engine.md)), not by the governor's measurement.
