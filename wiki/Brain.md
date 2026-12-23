# The Brain (BL616 firmware)

The FPGA draws the picture. The **brain** decides what it should draw. It is a C program on the
Tang Nano 20K's onboard **BL616** RISC-V microcontroller (`firmware/bl616_brain`). Thirty times a
second it reads a handful of status words from the FPGA, analyses the music, and writes back
whatever registers should change. Nothing in it is a hand-made "effect": it explores the FPGA's
parameter space with random walks, jumps, searches and a curator, and the music sets the pace.

This page covers the brain's start-up, its frame loop and every mechanism that moves a register.
For the audio features it uses, see [Audio-Analysis](Audio-Analysis). For the registers
themselves, see [Register-Map](Register-Map).

| File | Job |
|---|---|
| `main.c` | boot, UART link, frame timer, recovery, diagnostics |
| `brain.c` / `brain.h` | the frame loop: drift, energy, curator, novelty, governor, modulation, glitch seasons |
| `brain_tables.h` | generated: drift entries, curated automaton rules, modulation source list |
| `audio.c`, `beat.c`, `spectral.c`, `music.c`, `metre.c`, `tone.c` | audio analysis ([Audio-Analysis](Audio-Analysis)) |
| `osc.c` | coupled oscillators (modulation sources 29..31) |
| `ca_search.c` | background search for good cellular-automaton rules |
| `attr_search.c` | background search for strange-attractor parameters that draw well |
| `gp_dir.c`, `gp_tables.h`, `gp_tables_lcd.h` | the geometry director: chooses, loads and glides geometry-engine programs |
| `nv_mode.h` | screen size and cell size (HDMI 1920×1080 in 4×4 cells, LCD 800×480 in 2×2 cells) |
| `nv_quiet.h` | forced into every source: `printf`/`puts` compile to nothing (nothing reads the console) |

During development the C brain was checked register-for-register, frame by frame, against a
reference model of the same logic in Python. That is why the code is integer-only wherever
bit-exactness mattered, and why each module draws from its own xorshift generator.

---

## Boot and take-over

### Where it lives and when it runs

* Sipeed's **debugger firmware stays at flash `0x0`**. It provides USB-JTAG programming and the
  USB serial port. Never overwrite it.
* The brain image goes at **`0x40000`** (the secondary-boot slot). See [Programming](Programming).
* At power-up the debugger checks for a **USB host**. With a computer attached, it stays a
  debugger and the brain never starts. Powered from a charger or a power-only cable, it hands
  over to `0x40000`.
* If no register write reaches the FPGA within 20 s of configuration, the bitstream draws a
  caption: "BRAIN NOT RUNNING / POWER FROM A USB CHARGER, NOT A COMPUTER". The first write
  removes it for good. Standalone, the brain's first write comes about 12 s after power-up.

### Start-up sequence (`main.c`)

0. **Watchdog:** an 8 s hardware watchdog resets the BL616 if the brain stops (fed during start-up and once per
   frame), so a hung brain restarts instead of leaving the picture frozen in its last state.
1. **UART1** on GPIO11 (TX) / GPIO13 (RX) at **115200 baud**. This is the FPGA's control link
   (the same 4-byte protocol as everything else; see
   [Register-Map](Register-Map#the-link-protocol)). The BL616's JTAG lines to the FPGA (GPIO10,
   12, 14, 16) are set to floating inputs so the FPGA sees no stray edges.
2. **Find the FPGA:** read status `0x80` every 200 ms until it returns the marker `0x4E56`. The
   FPGA configures itself from its own flash at power-up, so this can take a moment.
3. **Fast link:** send `'B'` with divider 37. The FPGA answers at 115200, then switches to
   74.25 MHz / 37 = **2.007 Mbaud**. The brain checks three marker reads at the new rate; two good ones pass. If
   they fail, it goes back to 115200, waits 2.5 s for the FPGA's own fallback (the FPGA returns to 115200 after
   ~2 s without a complete command) and tries again, up to three times before it runs at 115200.
   **Reduced flash:** as soon as the link is up, the brain sets `R_SAFE[0]`. If the jumper turns out to be fitted
   (step 7), it puts the register back.
4. **Audio stream probe:** up to 10 zero-length `'S'` requests, 50 ms apart.
5. **`brain_init`:**
   * read all 96 control registers into the **shadow**,
   * probe whether the bitstream has the *generations* automaton family (write `0x3F` to
     register 86, read it back, restore),
   * seed every generator from the BL616's **true random number generator** XOR the microsecond
     timer, so no two power-ups look alike.
6. **Engine check:** the geometry director runs once status `0x9E` bit 15 confirms the geometry
   engine is there.
7. **Full-flash jumper:** wait 500 ms (the FPGA needs 8 frames to settle the pin), then read
   status `0x85` bit 15 three times. Two of three set means the jumper (FPGA pin 85, J6 pin 4,
   wired to GND) is fitted. See [Photosensitivity](Photosensitivity) and [Hardware](Hardware).
8. **`brain_take_over`** (next section).
9. **Frame loop:** `brain_frame()` every 33 333 µs on the BL616's timer. If the loop falls more
   than 0.5 s behind, it does not try to catch up.

### What take-over switches off and on in the FPGA

The FPGA has no drift, modulation or governor of its own; the brain runs them. Their registers
still exist, and take-over writes plain values into them so the register file reads consistently:

| Register | Written | Why |
|---|---|---|
| `R_DRIFT` (61) | `[0]` and `[6]` cleared | the brain keeps its own copy of the setting |
| `R_GOV` (6) | `[0]` cleared on the board | the activity governor runs in the brain (the shadow keeps it enabled) |
| routes 32..45, 66, 67, 72, 75, 76 | 0 | the brain applies modulation itself and writes the results into the base registers |
| `R_ATTR_M` (85) | 0 | the brain moves the attractor parameters itself |
| `R_SAFE` (68) | `[0]` set, **unless the full-flash jumper is fitted**; set again every 30 frames | **reduced-flash mode on**, even if a write was lost on the link |

Why the brain forces reduced-flash mode: the FPGA's *automatic* mode (`R_SAFE[1]`) keeps reduced
flash on from power-up until a host first writes `R_SAFE`, and turns it on when no host has talked for 10 s.
But the FPGA counts any talking device as a host, including the brain, so the automatic mode would switch
off. With the jumper fitted, the brain
leaves `R_SAFE[0]` alone and the picture runs unconstrained. Read
[Photosensitivity](Photosensitivity) before fitting it.

Take-over ends with a **random start** (`start_shuffle`):

* every drift entry gets a random value in its range (biased by the energy axis, as a walk target
  would be), except the four attractor parameters, which keep a set known to draw;
* then one jump of each of the eight kinds is made.

All of this goes into the shadow, and the first frame writes it out.

### Recovery and diagnostics

* **Link lost:** if 30 frames in a row fail (about 1 s; for example, the FPGA was reprogrammed),
  the brain finds the FPGA again from scratch. It re-probes the stream and the engine flag,
  re-initialises from the board's registers and takes over again.
* <a name="diagnostics"></a>**Beat LED (LED5) as a diagnostic.** While audio is not flowing, the
  brain drives mailbox `0x70` itself:

  | LED5 | Meaning |
  |---|---|
  | slow blink (1 Hz) | the bitstream sends no sample stream |
  | fast blink | sample reads are failing |
  | steady on | stream present but no samples arriving (ADC not clocking or not wired) |

  With audio flowing, LED5 lights on beats. With no stream found, the brain probes again every
  ~5 s.

---

## Shadow, board and the write discipline

The brain keeps three views of the 128 register addresses:

* **`shadow[]`**: the *base* value of every register (what drift, the curator and the director
  decide). `dirty[]` marks changes.
* **`board[]`**: what was last written to the FPGA. A write is sent only when the value differs,
  so most frames send a few dozen bytes, not hundreds.
* **Modulated registers:** for the 19 modulation targets, the board holds `base + modulation`,
  not the base. Reading such a register back from the FPGA returns the modulated value.

Registers above 95 are not stored by the FPGA (see [Register-Map](Register-Map#addresses-96127)).
Many registers have no flip-flops in the FPGA at all: the modulation routes, drift, the activity
governor, the Lorenz/LFO and oscillator settings, the audio settings and the mirror and display
fields. Only the brain reads them, from the FPGA's read-back RAM, which holds all 16 bits of every
written address below 96.

## The frame loop (`brain_frame`)

Each frame runs these steps in order:

1. **Status read:** 13 status words in one batch (at most 8 requests in flight):
   * `0x80` marker,
   * `0x81` generation counter,
   * `0x82`/`0x83` automaton activity,
   * `0x92`..`0x94` audio,
   * `0x95` picture contrast/roughness,
   * `0x97` structure-governor level,
   * `0x98` feedback brightness,
   * `0x99` tempo,
   * `0xA0` external-control queue,
   * `0x9D` attractor points drawn.
2. **Audio:** take up to 2048 samples, run `audio.c`, `spectral.c` and the beat tracker. The audio
   bytes replace the board's (zero) audio status words.
3. **Free-running sources:**
   * Lorenz system, `R_LOR[3:0]` steps a frame,
   * two LFO phases, `R_LFO1`/`R_LFO2` added per frame,
   * coupled oscillators.
4. **Automaton guards:** the generations guard, then the **activity governor**. Both act only when
   the generation counter has moved.
5. **Music structure:**
   * `music.c` (novelty, sections),
   * `tone.c` (calm..intense, silence),
   * beat trust and steadiness,
   * `metre.c` (downbeats, phrases).
6. **External control and mailbox.** The external-control queue is reserved for a planned control panel
   that is not implemented yet. While
   audio is flowing, the brain writes the mailbox (`0x70`: level and beat byte, `0x71`: tempo,
   `0x72`: its own state); the FPGA lights LED5 from the beat byte.
7. **Background searches:** 256 attractor-map iterations, 2 automaton generations.
8. **Drift, curator, novelty, energy.**
9. **Modulation:** build the 32 source values, apply gusts, the music camera, the drop detector
   and glitch seasons, then compute and write the 19 targets.
10. **Attractor motion**, then every other changed register.
11. **Fixed music couplings:**
    * Truchet beat pulse,
    * portrait steering,
    * attractor light,
    * silence handling,
    * feedback hold for row programs.
12. **Geometry director.**

Steps 8 and 9 hold most of the behaviour. They are described below.

---

## Drift

Drift is the slow wandering of every continuous setting, plus occasional discrete **jumps**.

### Drift entries and groups

`brain_tables.h` lists **137 drift entries**. Each is a field of a register: register, bit shift,
width, signedness, range [lo, hi], step size and group. The six groups are switched by `R_DRIFT`,
but the brain forces all of them on:

| Group | `R_DRIFT` bit | Contains (examples) |
|---|---|---|
| colour | 1 | palette step, offset, speed, phases (16..22); mirror tint |
| feedback | 2 | mix, decay, zoom, rotation, drift, centre (12..15, 27..31), turbulence, filter, erosion, local blend, Mode 7, display-reader / geometry fields (24, 31, 64), mirror strip |
| texture | 3 | noise-field weights and depths (46..56), injected noise (5), picture weight (62), attractor light/density/parameters/family (65, 79, 80, 85, 89), portrait settings, Truchet style (23) |
| motion | 4 | modulation depths (route `[15:8]`), LFO rates, Lorenz speed, oscillators (77), mirror shape (78, 90, 91), Truchet details (23) |
| rule | 5 | governor minimum (7), rule B (92..94) |
| glitch | 11 | glitch and output-glitch amounts, masks (69..72, 83) |

The exact field-to-register mapping is in the [Register-Map](Register-Map).

**"Resting at zero".** Many entries have a range that extends below zero but are flagged so that
negative values clamp to 0. A glitch amount with range [-48, 48] therefore sits at exactly 0 for
about half the time a walker leaves it there. This is how drift switches features **on and off**
without a separate switch.

### Walkers

Four **walkers** move the entries:

* An idle walker picks a random entry. It skips entries that are disabled by group, already being
  walked, or held. It then picks a random target in the entry's range (biased by the energy axis,
  below).
* **Goals come first.** If the curator or the attractor library has queued target values, idle
  walkers take those first.
* **Attractor parameters:** when a walker picks one of the attractor's a..d, then 3 times in 4 it
  takes a whole parameter set from the attractor search's library for the current map family. It
  walks its own parameter and queues the other three as goals, so the set arrives together.
* Every period, each walker moves its field by at most `step` toward the target. When it arrives
  (or the entry becomes disabled), the walker goes idle.
* **Period** = 2^(7 - speed + slow) frames:
  * `speed` is `R_DRIFT[10:8]` (default 5, so 4 frames),
  * +1 speed while the music is *loud* (tone.off ≥ 24),
  * slower in calm chapters (+1 or +2 to the exponent).
* **Mix-blend guard:** while the feedback blend is *mix* (mode 0), the feedback decay is kept at
  180 or more. A short decay under mix runs the picture flat, so a decay target below 180 is
  raised by 70.

### Jumps

Jumps are discrete changes. There are eight kinds, each belonging to a group:

| Kind | Group | What changes |
|---|---|---|
| 0 | rule | the automaton rule: a library rule from the CA search (1 time in 4), otherwise one of 23 curated cyclic or 16 curated *generations* rules; sets family, shape, radius, states, threshold (and birth/survival ranges) |
| 1 | glitch | output-glitch (83) or memory-glitch (69) switches, band length, trigger |
| 2 | feedback | feedback blend mode: mix, max, difference or key (`R_FB[3:1]`); feedback on 7 times in 8 |
| 3 | colour | one palette channel frequency (`R_PFREQ`) |
| 4 | texture | noise-field control (52): local-mix source or one switch toggled |
| 5 | motion | one route's **source**: from the base list (none, Lorenz x/y/z, LFO1/2, activity, brightness, roughness, contrast, beat ramp/wave, novelty, slow loudness, structure governor); spectral sources 21..28 half the time when the audio stream is present; coupled oscillators 29..31 a quarter of the rest. **Feedback-motion routes (40..45) never get a level envelope:** sources 9..13, 20, 25..27 are replaced by beat ramp or wave. |
| 6 | glitch | colour crush / pixel size / rotation (84) or address/data crush (71) |
| 7 | texture | picture-layer channel or inversion (64) |

**What triggers a jump:**

* **The timer:** one every `R_DRIFT[15:12] × 64` frames (default 5, about 10.7 s). In calm
  chapters only every second timer jump fires.
* **The music:** a **section change** (with `R_DRIFT[7]`, default on).
* **The drop detector:** after a breakdown, two jumps at the drop (see
  [Coupling](#coupling-table)).

At most two jumps are pending at once.

**When a jump fires.** Jumps wait for the music:

| Bars trusted? | Section-change jump | Timer jump |
|---|---|---|
| yes | on the next **downbeat** (or, after 5 s, any beat; after 6 s, at once) | on the next **phrase start** (after 15 s any beat; after 16 s at once) |
| no | on the next beat; at once while beats are not trusted; at most 1 s late | same |

### Which jump: novelty and the learned map

A jump is not taken blindly. The brain makes **three candidate jumps** on copies of the shadow and
picks one:

* **Novelty:** every 20 s the current *discrete state* is archived (28 settings: rule, glitch
  switches, blend mode, palette frequencies, noise control, picture control and route
  **sources**). Up to 16 are kept. A candidate's novelty is its smallest Hamming distance to the
  archive.
* **Learned quality map:** a 1024-entry hashed table of (setting, value) -> how much the picture's
  quality tends to deviate from its running mean when that value is in force. It learns once a
  second (after a 5 s settling time following each jump) and fades by 1/16 every 64 s. A
  candidate's prediction is the sum over its settings.
* **Choice:** among the candidates whose prediction is not clearly worse than the best (within
  4 quality points), the **most novel** wins. The map can only veto bad states. It never steers
  toward familiar good ones, because the goal is surprise rather than preference.

---

## Energy chapters

A slow **calm..intense axis** runs underneath everything (`en_*` in `brain.c`), updated once a
second:

* A target energy 0..255 is drawn at random and held for **3 to 8 minutes**. The energy moves
  toward it **one step per second**, so crossing the whole range takes about 4 minutes. It starts
  at 160.
* The music's **tone** (`tone.off`, ±80; see [Audio-Analysis](Audio-Analysis#9-calm--intense-tonec))
  is added: `en_eff = clamp(energy + tone.off)`.
* After **60 s of silence**, targets below 128 are raised to 128 (no calm chapters without music).

What the effective energy changes (below 128 = calm, with `calm = (128 - e) × 2`):

| Effect | Intense (≥ 128) | Calm |
|---|---|---|
| automaton generation rate (`R_DIV[7:0]`) | every frame | every 2 / 4 / 8 / 16 frames (e ≥ 96 / 64 / 32 / below), always **crossfaded** (`R_DIV[8]` set) so slow generations blend rather than stutter |
| drift walk period | normal | ×2 (64..127), ×4 (< 64) |
| timer jumps | all | every second one |
| activity governor minimum | `gov_lo` | `gov_lo × 2e / 256` |
| curator "dull" threshold | 10 | 10 - (128 - e)/32 (down to 6) |
| novelty "stuck" kicks | allowed | only e ≥ 64 |
| walker targets for speeds, motion depths, LFO/Lorenz/oscillator rates, zoom/rotation/drift, glitch amounts, turbulence scale | full range | pulled toward 0 (or the range's low end) by (256 - calm)/256 |
| feedback filter target | as drawn | a sharpen target becomes blur with probability calm/256 |
| turbulence amplitude target | as drawn | at least a quarter of its range with probability calm/256 |
| geometry program amount | 100 % | down to ~62 % at e = 0 (mirrored / projected programs stay at full amount) |
| calm-only geometry programs (drops) | never | allowed while e < 128 (kept until 144) |

## Glitch seasons

Glitches are rationed by **seasons**. Every 3 to 8 minutes a new season is drawn, and **1 in 4**
is *open*. During a closed season, the modulated outputs of the memory-glitch amount (69) and the
output-glitch amount (83) are forced to 0, whatever drift has set.

---

## The curator

The curator watches the picture and intervenes when it stalls. Its inputs come from the FPGA's
per-frame picture statistics:

* **contrast** (status `0x95` low byte): mean |luma - mean luma| of the composite picture,
* **roughness** (`0x95` high byte): 128 × (mean neighbour difference at 1 cell) / (mean difference
  at 4 cells). High means fine-grained noise. While Truchet tiles are on, roughness is capped at
  100, because their fine weave would otherwise read as static.

Once a second, using the second's averages:

* **quality** = contrast × clamp(120 - roughness, 0, 12) / 12. Quality fades to 0 as roughness
  rises from 108 to 120, so **TV-static counts as dull**, however contrasty it is.
* **dull:** quality ≤ 10 (lower in calm chapters). **10 s** of dull -> intervene.
* **flat:** contrast 0 (a blank screen). **5 s** of flat -> intervene, even during a cool-down
  if the last intervention was an escape.
* **good:** quality ≥ 15 for 6 s, at least 30 s after the last snapshot -> **store** all 96
  registers in an archive of 8 (oldest dropped).

**Intervening.** If the last *return* went dull again within 60 s, that snapshot is forgotten.
Then, with even odds:

* **Return** to a random archived state. Discrete settings are restored **one every 15 frames**
  (staggered, so the picture changes in steps rather than all at once). Continuous fields become
  walker goals and glide back. Cool-down 40 s.
* **Escape:** two jumps and all walkers released. Cool-down 20 s.

**Stuck kicks (novelty).** If a 4-number summary of the picture (contrast, roughness,
brightness, log2 activity, coarsely quantised) has not moved by more than 3 in total for **60 s**,
the brain makes two jumps (cool-down 30 s). This catches pictures that are not dull but have
stopped changing.

## The activity governor

The activity governor keeps the cellular automaton alive. Its input is **activity** (status
`0x82`/`0x83`), the number of cells that changed state last generation (17 bits). It acts once
per new generation:

* **Too quiet** (activity < `gov_lo` × 128, lowered in calm chapters): a level rises by
  `gov_rate` + level/8 per generation, up to 2048. The level is **added to the injected-noise
  register** (5). When the level is at its maximum, every 31 generations it first lowers the
  automaton's threshold by one (up to 7 steps, never below 1). Once that is exhausted, it
  **reseeds** the grid (a write to register 1).
* **Too busy** (activity > `gov_hi` × 128): the level falls by the same step, then threshold
  steps are given back.
* **In range:** the level decays slowly, and threshold steps are given back one per 91
  generations.

Two guards protect the rules themselves:

* **Lockstep guard (cyclic rules):** below a certain threshold, every cell advances every
  generation. The pattern freezes and the whole screen steps through the palette. A table
  (by neighbourhood shape, radius 1..3 and 2..16 states) gives the lowest safe threshold, and
  the brain never writes a lower one.
* **Generations guard:** for a *generations* rule where at least 90 % of cells change every
  generation (lockstep, or boiling static) for 60 generations, the birth threshold is raised by
  one, then again every 30 generations. At most +8 steps, never past the birth upper bound. The
  raise is held until the rule changes.

---

## Modulation

Nineteen **targets** are recomputed every frame from their base value (the shadow) and one
**source**:

```
m = source × depth / 128          (route register: [4:0] source, [15:8] depth, signed)
```

| # | Target (register) | Kind |
|---|---|---|
| 0..4 | palette offset (17), step (16), phase R/G/B (20..22) | wraps; in reduced-flash mode the output may move at most 3 per frame |
| 5 | injected noise (5) | base + m × 256 + governor level, clamped 0..65535 |
| 6 | threshold (3) | base - governor offset + m/32, clamped 1..48, then the lockstep and generations guards |
| 7 | states (2) | base + m/16, clamped 2..16 |
| 8..13 | feedback zoom, rotation, drift x/y, centre x/y (14, 15, 27, 28, 30, 31) | signed, clamped -128..127 |
| 14 | picture weight (62) | base + m/4, clamped 0..255 |
| 15 | output-glitch amount (83) | clamped 0..255; 0 in a closed glitch season |
| 16 | memory-glitch amount (69) | clamped 0..255; 0 in a closed glitch season |
| 17 | turbulence amplitude (73) | clamped 0..255 |
| 18 | feedback filter (74 `[15:8]`) | signed |

Their routes are registers 32..45 (targets 0..13), 66, 67, 72, 75, 76.

**Sources** (signed bytes):

| # | Source | # | Source |
|---|---|---|---|
| 0 | none | 16 | beat ramp |
| 1..3 | Lorenz x, y, z | 17 | beat wave |
| 4, 5 | LFO1, LFO2 (triangles) | 18 | novelty |
| 6 | automaton activity | 19 | slow loudness |
| 7 | activity-governor level | 20 | structure-governor level (status `0x97`) |
| 8 | feedback brightness (status `0x98`) | 21..28 | timbre, noisiness, harmony, tonality, kick, snare, hats, harmonic change |
| 9..13 | level, bass, mid, treble, beat byte | 29..31 | oscillator wave, sync, voice |
| 14, 15 | picture roughness, contrast | | |

**Free-running sources:**

* **Lorenz:** σ = 10, ρ = 28, β = 8/3 in fixed point, dt = 1/256 per step, `R_LOR[3:0]` steps a
  frame.
* **LFOs:** a 16-bit phase advanced by `R_LFO1`/`R_LFO2` per frame (1/65536 turn).
* **Coupled oscillators** (`osc.c`, `R_OSC`): eight Kuramoto-style phase oscillators.
  * Base speed from `[3:0]`: periods of about 60 s down to about 4 s.
  * Natural speeds spread by `[7:4]`.
  * Coupling `[11:8]` pulls them into step once it exceeds the spread.
  * `[12]` kicks their phases together on each beat.
  * Outputs: the mean wave (29), how synchronised they are (30), and one oscillator's own sine (31).

**Attractor motion.** The attractor's four parameters are moved by Lorenz x, y, z and LFO1 times
`R_ATTR_M[2:0]` / 8. The brain writes the moved values into registers 79/80 and keeps the bases
in its shadow.

---

## Background searches

### Automaton rule search (`ca_search.c`)

While the picture runs, the brain simulates candidate automaton rules on its own **96 × 64
torus**, 2 generations per frame:

* Each candidate runs **240 generations** (about 4 s). It is either a mutation of a library rule
  (half the time) or a fresh random rule: cyclic with 3..16 states, or *generations* with 5..16
  states.
* Over the last 80 generations the search measures:
  * the change rate,
  * the share of equal neighbours against what chance would give (*structure*),
  * the period-2 share (blinkers).
* **Kept** if:
  * 0.5 % ≤ change rate ≤ 60 %,
  * the state distribution is not degenerate,
  * structure ≥ 0.15 above chance,
  * the rule is not a fast blinker.
* **Score** = structure × min(change, 15 %) / 15 %.
* **Library:** 8 rules per family (cyclic, generations). A near-twin (same family, shape and
  radius, parameters within 2 in total) keeps only the better score.
* Drift's rule jumps take a library rule **1 time in 4**.

### Attractor search (`attr_search.c`)

The same fixed-point maps as the FPGA's attractor generator are iterated in the background, 256
steps per frame. The four map families are tested in turn:

* de Jong,
* Clifford,
* a two-map IFS,
* the IFS with a sine fold.

Each candidate draws 8192 points after 256 warm-up steps (about 1.1 s). It is plotted on a
quarter-resolution grid and scored by coverage:

* at least 90 % of points must land on screen,
* 40..1300 coarse (8-cell) blocks covered,
* the ratio of fine (4-cell) to coarse blocks between 2.0 and 3.8. Filaments score; blobs and
  dust do not.

**Score** = min(coarse, 800) × (100 - |ratio - 2.9| × 100) / 100. Each family keeps 8 sets, with
near-twins merged. New candidates are mutations (±8 per parameter) of library sets half the time.

---

## The geometry director (`gp_dir.c`)

The director chooses two **geometry-engine programs**: a *row* program (how
display rows are fetched) and a *column* program (how each line's columns are fetched). It loads
them into the engine, walks their parameters, and **glides** between them. See
[Geometry-Engine](Geometry-Engine) for the engine and the programs themselves.

**Choosing a family.** The director reads the drifted "display" fields as family selectors:

| Field | Family |
|---|---|
| `dr_mode` = 0 (31 `[9:8]`) | plain rows: plain ×6, pulse, concertina, equaliser, nod, drops |
| `dr_mode` = 1 | water: perspective water ×2, wobble |
| `dr_mode` = 2 | floor: floor ×2, parallax, reels, lifts |
| `dr_mode` = 3, `dr_kind` = 0 (64 `[9]`) | drum: drum ×2, glass, lens, ball |
| `dr_mode` = 3, `dr_kind` = 1 | tiles: tiles, kaleidoscope, radial, prism, shuffle, triangles, hexagons |
| `mirror` = 0 (89 `[5:4]`) | plain columns: plain ×4, wavy, sway, vertical lens, vertical drum, vertical glass |
| `mirror` ≠ 0 | mirror |

Repeated entries weight the draw. Tables are generated from the program sources into
`gp_tables.h` (HDMI) and `gp_tables_lcd.h` (LCD sizes).

**Pairing rules.** A row and column program can run together only if:

* they do not both write the column list,
* "solo" row programs (prism, drops, shuffle, triangles, hexagons) get plain columns only,
* the pair is not on the row program's exclusion list,
* together they fit the engine's **768-word** program memory.

**Other limits on the choice:**

* After 10 s of silence, **music-only** programs (pulse, equaliser) are excluded.
* **Calm-only** programs (drops) need energy < 128.
* Row programs other than plain need the feedback on (or reduced-flash mode). The engine fetches
  rows from the stored frames. While a row program is loaded, the brain holds `R_FB[0]` on at the
  board, even if drift turns the feedback off, until the rows have glided out.

**Gliding.** Each side has an **amount** 0..256 (P15 rows, P31 columns):

* A change of program first glides the amount out (9 per frame, about 1 s), then loads the new
  pair while stopped, then glides in.
* On a **phrase start**, each side has a 1-in-4 chance to redraw another program of the same
  family.
* Mirror settings glide by 1/16 of the difference per frame. A change of mirror side glides the
  mirror out and in.

**Parameters each frame:**

* **Walked parameters:** each program declares parameters with ranges and step sizes. They walk
  to random targets. Busy music (kick and hats onset density) walks them up to twice as fast, and
  a **harmonic change** sends every walk to a new target.
* **Derived parameters:** from the drifted fields (axis, depth, ripple, camera speed and so on),
  scaled to the screen size. In reduced-flash mode, the floor's magnification and the camera speed
  are limited.
* **Music parameters:**

  | Parameter | Content |
  |---|---|
  | P8 | snare, timbre |
  | P9 | bar phase (0..255 per bar) |
  | P10 | tension: the level's short vs long average, 128 = steady |
  | P11 | kick, hats |
  | P12 | bass, treble |
  | P13 | beat clock: phase in the low byte; the high byte jumps to 255 on a downbeat or 192 on a beat, then decays |

Only changed parameters are sent. The engine's write port is registers 63 (address), 81 (low
word) and 82 (high word, writes and advances); see [Register-Map](Register-Map#geometry-engine-port-63-81-82).

---

## Other per-frame couplings

| Mechanism | Registers | Behaviour |
|---|---|---|
| **Mode 7 horizon** | 13 `[15:8]` | follows the tilt's sign: a floor (tilt ≥ 0) gets its horizon at the top, a ceiling at the bottom |
| **Truchet beat pulse** | 23 `[5:4]` | on a trusted beat, line width +1 for 4 frames (not in reduced-flash mode). Tiles picked by the feedback picture never use the checkerboard. |
| **Turbulence gusts** | 74 `[7:0]` | when `R_OSC[14:13]` (gust level 1..3) is set, the wind is multiplied by a wandering factor (±1, Q8). Trusted beats push it. It reverses roughly every 70 s (level 1) to 23 s (level 3). Loud music adds a level. Clamped ±40 in reduced-flash mode. |
| **Music camera** | 31 `[15:11]`, 24 `[11:4]` | with `dr_music` (64 `[11:10]`) set and a display mode active: camera speed scaled by the tone; the mirror axis rides a sine over two beats, pulled into phase on each trusted beat and fading when beats stop. Speed ±2 in reduced-flash mode. |
| **Portrait steering** | 89 `[3]`, `[7:6]`; 65; 85 `[3]` | while the music phase portrait is on and there is music: tonality picks one of four low-pass/auto settings (with hysteresis); onsets (kick/snare/hats, or a trusted beat) flash its light; the loudness ratio sets its density; noisiness picks the short window |
| **Attractor light** | 65 `[7:0]` | if the attractor drew fewer points than its density asks (status `0x9D`), its light is boosted up to 3× |
| **Drop detector** | – | the level's short average below 55 % of its long average for 3 s arms it (for 30 s). When the short average comes back above 110 % (and above 20), the brain makes a **fresh look** (an escape: two jumps), then rests 10 s. |
| **Silence** | 89 `[2]`, energy, director | see [Audio-Analysis](Audio-Analysis#silence) |

## Reduced-flash mode in the brain

Besides forcing `R_SAFE[0]` at take-over, the brain applies its own limits when `R_SAFE[0]` is set:

* palette outputs move at most 3 steps per frame,
* gusts are clamped to ±40,
* music-camera speed is limited to ±2,
* there is no Truchet width pulse,
* the portrait's onset flash is gentler (a higher base light, a quarter of the flash),
* the geometry floor's magnification is capped,
* mirror repeats are off.

The FPGA does the rest (palette limits, blend limits, the flash governor). See
[Photosensitivity](Photosensitivity).

---

## Coupling table

| Input | What it changes |
|---|---|
| timer (`R_DRIFT[15:12]` × 64 frames) | a jump, landing on a phrase start / trusted beat |
| section change (music.c) | a jump, landing on a downbeat / trusted beat |
| trusted beat | jump timing; Truchet pulse; gusts; music camera; portrait flash; geometry P13 |
| downbeat / phrase start | jump timing; geometry P9; geometry redraw (1 in 4 per phrase) |
| drop (breakdown -> return) | fresh look (escape) |
| loudness (level) | modulation source 9; drop detector; portrait density; geometry P10 |
| bands, beat byte | sources 10..13; geometry P12; oscillator kick |
| spectral features | sources 21..28; geometry P8, P11; geometry walk speed; harmonic change -> new walk targets; tonality -> portrait low-pass; noisiness -> portrait window, tone |
| beat ramp / wave | sources 16, 17; the only sources drift gives feedback-motion routes from the beat family |
| tone.off (calm..intense) | energy axis; "loud" flag (faster drift, stronger gusts/camera); camera speed |
| silence (tone.quiet) | beats untrusted; no music-only programs (10 s); no calm chapters, portrait off (60 s) |
| energy axis | automaton generation rate + crossfade; walk speed; jump rate; governor minimum; curator threshold; walker target bias; geometry amount; calm-only programs |
| glitch season | glitch amounts forced to 0 when closed |
| automaton activity (0x82/0x83) | activity governor -> injected noise, threshold, reseed; source 6 |
| generation counter (0x81) | governor and generations guard pacing |
| contrast, roughness (0x95) | curator (store / return / escape); novelty stuck kick; learned quality map; sources 14, 15 |
| feedback brightness (0x98) | novelty summary; source 8 |
| structure-governor level (0x97) | source 20 |
| attractor points drawn (0x9D) | attractor light boost |
| CA search library | 1 in 4 rule jumps |
| attractor search library | 3 in 4 attractor-parameter walks |
| full-flash jumper (0x85 `[15]`) | whether take-over forces reduced-flash mode |
| `R_SAFE[0]` | the brain's own reduced-flash limits (above) |
| Lorenz, LFOs, oscillators | sources 1..5, 29..31; attractor motion |

## Building for HDMI or LCD

The same source builds both images. With `NV_VIDEO=lcd` in the environment, `NV_LCD` is defined:

* 800 × 480 in 2 × 2 cells,
* LCD program tables (`gp_tables_lcd.h`),
* the beat lead grows by 3 hops (the LCD path shows each frame one frame later).

Without it, the build is for HDMI (1920 × 1080 in 4 × 4 cells). Flash the image that matches the
bitstream. See [Building](Building) and [Programming](Programming).

**Memory note:** the beat tracker's state and the CA search's padded grid live in the BL616's
otherwise unused Wi-Fi RAM (`.wifi_ram` sections). There is no heap: everything is static.
