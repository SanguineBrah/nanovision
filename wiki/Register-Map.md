# Register Map

Everything the FPGA does is steered by **96 control registers** of 16 bits. Its state is reported
in **35 read-only status words**. The [Brain](Brain.md) reads and writes them over a UART. While the
brain is not running, the same link is reachable from a computer through the board's USB serial
port; the development tools `tools/gp_load.py`, `tools/host_gp.py` and `tools/host_drift.py` use it
(see [Programming](Programming.md)).

This page is reference material: the link protocol, every control register, every status word.
Sources: `src/ctrl_regs.v` (protocol), `src/top.v` (register numbers, masks, defaults),
`src/defaults_look.vh` (the power-on look), `tools/regfields.py` (field names).

---

## The link protocol

Serial 8N1 on the FPGA's control UART. The link starts at **115200 baud**: 74.25 MHz / 644 clocks
per bit.

Every command is **4 bytes**:

| Command | Bytes | Reply | Meaning |
|---|---|---|---|
| write | `'W'` addr hi lo | none | write `{hi, lo}` to control register `addr` (0..95) |
| read | `'R'` addr x x | `'r'` addr hi lo | read a control register (0x00..0x5F) or a status word (0x80..0xA2) |
| baud | `'B'` x hi lo | `'b'` 0 hi lo | after the reply (sent at the old rate), the bit time becomes `{hi, lo}` clocks; a value below 16 restores 115200 |
| samples | `'S'` x hi lo | `'s'` drops khi klo, then k samples | k = min(`{hi, lo}`, samples waiting); each sample 2 bytes, high byte first; `drops` = samples lost to a full FIFO (8 bits, wraps) |

**Framing and recovery:**

* A first byte other than `W`, `R`, `B` or `S` is ignored, so the parser re-synchronises on the
  next command letter.
* A gap of more than **2 ms** between the bytes of a command discards the partial command. A host
  can always resynchronise by pausing.
* **Rate fallback:** at any rate other than 115200, about **2 s** without a complete command returns
  the link to 115200. A host that lost the fast link, or restarted, finds the board at 115200
  again.

**Reading:**

* Reads of control registers return the FPGA's **read-back RAM**. It holds all 16 bits as last
  written, including bits the hardware does not implement (see "Bits" below).
* Reads of 0x60..0x7F and of 0xA3..0xFF return 0.

**Pipelining:**

* A command that completes while the previous reply is still being sent gets no reply.
* A 4-byte reply finishes within the time a 4-byte command takes at the same rate, so back-to-back
  reads work. The brain keeps at most 8 requests in flight, because 8 replies fill the BL616's
  receive FIFO.
* An `'S'` reply blocks other commands until its last sample is out.

**Rates used:**

* The brain moves to **2.007 Mbaud** (divider 37) right after start-up.
* Any divider works within the UART's tolerance: rate = 74.25 MHz / divider. Keep within about 2 %
  of the rate you want.

**Write side effects:**

* Writing register **1** reseeds the automaton (nothing is stored).
* Writes to **63, 81, 82** feed the [geometry engine's program port](#geometry-engine-port-63-81-82).
* Writes to **0x70** set the audio mailbox (below).

---

## Conventions

* **Bits** lists the fields. Signed fields are two's complement.
* **Default** is the power-on value as a read returns it: the hardware defaults in `top.v`,
  overridden by the baked power-on look in `defaults_look.vh`. The logic sees only the bits that
  exist (see the last point below). The brain randomises most
  look registers at take-over (see [Brain](Brain.md#boot-and-take-over)), so the defaults mainly
  matter for the first seconds and as a starting point.
* **Mod. target** marks registers whose first field the brain rewrites every frame as
  `base + modulation` (see [Brain](Brain.md#modulation)). The board then holds the modulated value;
  the base lives in the brain.
* **Director** marks fields the FPGA ignores in this release. Only the brain's geometry director
  reads them, as inputs that select and shape geometry programs.
* **Brain** marks fields only the brain reads.
* Bits not listed are unused. Each register's implemented-bit mask (`REG_MASK` in `top.v`) is
  given where it matters.

---

## Control registers 0..95

### Cellular automaton

| # | Name | Bits | Meaning | Default |
|---|---|---|---|---|
| 0 | `R_CTRL` | `[0]` run | advance the automaton | `0x0001` |
| 1 | `R_RESEED` | (strobe) | any write fills the grid with random states; nothing stored. The activity governor writes it as a last resort. | – |
| 2 | `R_STATES` | `[4:0]` states | number of states N, 2..16. **Mod. target 7** | 8 |
| 3 | `R_THRESH` | `[5:0]` threshold | neighbours in the next state needed to advance (cyclic) / birth lower bound (generations), 1..48. **Mod. target 6** | 5 |
| 4 | `R_DIV` | `[7:0]` frame_div, `[8]` ca_xfade | advance every (n + 1) frames (the flash governor adds up to 3 while braking); `[8]` crossfades each generation into the next over its frames. The brain's energy axis sets `[8]` = 1 and `[7:0]` ∈ {0, 1, 3, 7, 15}. | `0x0000` |
| 5 | `R_NOISE` | `[15:0]` | probability that a cell takes a random state per generation, /65536. **Mod. target 5** (plus the activity governor's level) | `0x018B` |
| 58 | `R_NBHD` | `[1:0]` radius 1..3, `[3:2]` shape | shape: 0 von Neumann, 1 Moore, 2 cross, 3 circle | `0x0006` (Moore, radius 2) |
| 86 | `R_CAF` | `[5:0]` birth upper bound, `[6]` family | family: 0 cyclic, 1 generations (empty / alive / dying); generations are born with threshold .. `[5:0]` alive neighbours | `0x0000` |
| 87 | `R_CAG` | `[5:0]` survive lo, `[13:8]` survive hi | generations: an alive cell survives with lo..hi alive neighbours (lo > hi: never) | `0x0000` |
| 92 | `R_RULEB` | `[0]` on, `[1]` regions from the picture, `[2]` family, `[8:3]` threshold / birth lo, `[14:9]` birth hi | rule B: in regions, cells follow a second rule. Regions come from the noise field, or with `[1]` from the previous picture's brightness. | `0x0000` |
| 93 | `R_RULEB2` | `[5:0]` survive lo, `[11:6]` survive hi | rule B generations survival range | `0x0000` |
| 94 | `R_PICTHR` | `[7:0]` | rule B regions: where the field (or picture) is above this | `0x0000` |

### Activity governor (runs in the brain)

Registers 6..9 are **Brain only: no flip-flops in the FPGA; reads return the last value written.**

| # | Name | Bits | Meaning | Default |
|---|---|---|---|---|
| 6 | `R_GOV` | `[0]` enable | the brain keeps activity inside [lo, hi] | `0x0001` |
| 7 | `R_GOV_LO` | `[9:0]` | minimum activity, × 128 cells | 28 |
| 8 | `R_GOV_HI` | `[9:0]` | maximum activity, × 128 cells (1013 = no limit) | 1013 |
| 9 | `R_GOV_RATE` | `[7:0]` | how fast the noise level ramps | 16 |

### SDRAM

| # | Name | Bits | Meaning | Default |
|---|---|---|---|---|
| 10 | `R_SDRAM` | `[2:0]` manual read capture, `[3]` run memory test, `[4]` sweep capture settings, `[5]` auto calibration | `[5]` set: the read capture is calibrated at power-up, and writing the register re-runs calibration (see [Video-Pipeline](Video-Pipeline.md#read-capture-calibration-sdram_calv)). `[2:0]` is used when `[5]` is off or nothing passed. `[3]`/`[4]` act only in a `memtest` build (`build.tcl memtest`, development only); status 0x88..0x90 then hold the test's error and pass counts. | `0x0025` |

### Feedback

| # | Name | Bits | Meaning | Default |
|---|---|---|---|---|
| 11 | `R_FB` | `[0]` fb_enable, `[3:1]` fb_mode, `[4]` dither, `[6:5]` smooth, `[8]` m7, `[10:9]` m7_cap, `[11]` m7_fog, `[12]` unused | video feedback through the SDRAM. Mode: 0 mix, 1 max, 2 add (wrap), 3 xor, 4 difference, 5 key. `[4]` adds sub-cell motion (spread per-frame fraction). `[6:5]` output smoothing: 0 blocks, 1 horizontal, 2 bilinear. `[8]` Mode 7: feedback read through a perspective plane. `[10:9]` its shrink cap ×1.25 / 1.5 / 2 / 3. `[11]` fog. | `0x0053` |
| 12 | `R_FB_MIX` | `[7:0]` mix, `[15:8]` m7_tilt (signed) | feedback weight (mix) / CA reduction (add); Mode 7 tilt (> 0 floor, < 0 ceiling) | `0x0040` |
| 13 | `R_FB_DECAY` | `[7:0]` decay, `[15:8]` m7_horizon | brightness per pass /256; Mode 7 horizon row × height / 256 | `0x00EA` |
| 14 | `R_FB_ZOOM` | `[7:0]` signed | scale 1 + n/512 per frame (negative zooms in). **Mod. target 8** | -12 |
| 15 | `R_FB_ROT` | `[7:0]` signed | rotation n/1024 rad per frame. **Mod. target 9** | -30 |
| 27 | `R_FB_TX` | `[7:0]` signed tx, `[11:8]` turb_meander, `[15:12]` turb_meander_scale | drift x, n/16 cell per frame. **Mod. target 10.** Turbulence meander (shear bands bend into jets), wavelength 2048/n cells. | -2 |
| 28 | `R_FB_TY` | `[7:0]` signed ty, `[8]` turb_storm, `[10:9]` storm source, `[11]` storm inverted, `[15:12]` storm threshold | drift y. **Mod. target 11.** Storms: turbulence strength follows a local value (0 field, 1 picture, 2 automaton, 3 field xor picture), threshold n × 16. | 8 |
| 29 | `R_FB_SHIFT` | `[7:0]` colour shift, `[8]` dof, `[10:9]` dof source, `[12:11]` dof depth | colour shift per pass (×1, ×2, ×3 on R, G, B); depth of field: cells far from the focus are blurred (depth source as storms; 0 deep .. 3 shallow) | 6 |
| 30 | `R_FB_CX` | `[7:0]` signed cx, `[15:8]` dof focus | zoom/rotation centre x, 2n cells from the middle. **Mod. target 12.** The depth in focus. | -47 |
| 31 | `R_FB_CY` | `[7:0]` signed cy, `[9:8]` dr_mode, `[10]` dr_side, `[15:11]` dr_speed (signed) | centre y, n cells from the middle. **Mod. target 13.** `[15:8]` Director: geometry family (0 plain, 1 water, 2 floor, 3 drum/tiles), side / mirrored copies, camera speed 1/8 row per frame. | 63 |
| 59 | `R_FGOV` | `[0]` enable, `[7:4]` rate, `[15:8]` max | structure governor: when the feedback dissolves into noise or washes out, lowers the decay by level/256 | `0xA021` |
| 60 | `R_FGOV2` | `[7:0]` min contrast (/256 of the automaton's), `[15:8]` roughness margin (/128) | structure governor thresholds | `0x1040` |
| 73 | `R_TURB` | `[7:0]` amplitude, `[15:8]` scale | turbulence: sine-flow strength n/32 cell per frame (0 off); wavelength 4096/n cells. **Mod. target 17** | `0x1800` |
| 74 | `R_TURB2` | `[7:0]` signed phase speed, `[15:8]` signed filter | turbulence wind (the brain's gusts replace `[7:0]` on the board); write-back filter: + blur, - sharpen. **Mod. target 18** (`[15:8]`) | `0x0006` |
| 88 | `R_ERODE` | `[7:0]` talus, `[8]` erosion | the filter becomes thermal erosion (brightness as height; slopes steeper than the talus slide down) at rate \|filter\| | `0x0000` |
| 95 | `R_LOCAL` | `[0]` on, `[3:1]` mode, `[5:4]` mask source, `[13:6]` threshold | local blend: cells where the mask source (0 field, 1 picture, 2 automaton) is ≥ threshold use another blend mode | `0x0000` |

### Palette

| # | Name | Bits | Meaning | Default |
|---|---|---|---|---|
| 16 | `R_PSTEP` | `[7:0]` | hue step between states. **Mod. target 1** | 41 |
| 17 | `R_POFF` | `[7:0]` | hue offset. **Mod. target 0** | 179 |
| 18 | `R_PSPEED` | `[7:0]` signed | palette rotation per frame | 3 |
| 19 | `R_PFREQ` | `[3:0]` R, `[7:4]` G, `[11:8]` B | channel frequencies | `0x0112` |
| 20 | `R_PPH_R` | `[7:0]` | red phase. **Mod. target 2** | 101 |
| 21 | `R_PPH_G` | `[7:0]` | green phase. **Mod. target 3** | 227 |
| 22 | `R_PPH_B` | `[7:0]` | blue phase. **Mod. target 4** | 121 |

### Truchet tiles

| # | Name | Bits | Meaning | Default |
|---|---|---|---|---|
| 23 | `R_TRU` | `[1:0]` style, `[3:2]` tile, `[5:4]` width, `[7:6]` pattern bit, `[8]` checkerboard, `[10:9]` fade, `[12:11]` source | style: 0 off, 1 quarter arcs, 2 diagonals, 3 arcs inverted (the blend shows only on tile lines). Tile 4 << n cells. Width 1..4 eighths. Pattern picked by an automaton state bit, by `[12:11]` (0 automaton, 1 feedback brightness, 2 noise field), flipped by a checkerboard (`[8]`) or a hashed bit. Off-line fade: none, ×7/8, ×3/4, ×1/2. | `0x0000` |

### Modulation sources (brain) and display fields

Registers 24..26 and 77 are **Brain only: no flip-flops in the FPGA; reads return the last value
written.**

| # | Name | Bits | Meaning | Default |
|---|---|---|---|---|
| 24 | `R_LOR` | `[3:0]` Lorenz speed, `[11:4]` dr_axis, `[13:12]` dr_depth | Lorenz steps per frame. Director: mirror / horizon / drum axis × height / 256; depth / radius / tile count. | `0x0001` |
| 25 | `R_LFO1` | `[15:0]` | LFO1 phase step per frame, /65536 turn | 138 |
| 26 | `R_LFO2` | `[15:0]` | LFO2 phase step per frame | 236 |
| 77 | `R_OSC` | `[3:0]` speed, `[7:4]` spread, `[11:8]` coupling, `[12]` beat kick, `[14:13]` turb_gust | Coupled oscillators (sources 29..31): period ~60 s (0) .. ~4 s (15). Gust level 0..3. | `0x0664` |

### Modulation routes (brain)

Each route is `[4:0]` source (0..31), `[15:8]` depth (signed). See [Brain](Brain.md#modulation) for
the source list. These registers are **Brain only: no flip-flops in the FPGA; reads return the last
value written.** The brain applies the routes itself and writes the modulated values.

| # | Target | Default (source, depth) |
|---|---|---|
| 32 | 0 palette offset | `0xF400` (0, -12) |
| 33 | 1 palette step | `0x9600` (0, -106) |
| 34 | 2 phase R | `0xCA00` (0, -54) |
| 35 | 3 phase G | `0xD100` (0, -47) |
| 36 | 4 phase B | `0xF000` (0, -16) |
| 37 | 5 noise | `0xAF0A` (10 bass, -81) |
| 38 | 6 threshold | `0x0000` |
| 39 | 7 states | `0x0000` |
| 40 | 8 feedback zoom | `0xA003` (3 Lorenz z, -96) |
| 41 | 9 feedback rotation | `0xFF00` (0, -1) |
| 42 | 10 feedback drift x | `0x280C` (12 treble, 40) |
| 43 | 11 feedback drift y | `0x4F00` (0, 79) |
| 44 | 12 centre x | `0x0000` |
| 45 | 13 centre y | `0x2100` (0, 33) |
| 66 | 14 picture weight | `0x0000` |
| 67 | 15 output-glitch amount | `0x0000` |
| 72 | 16 glitch amount | `0x0000` |
| 75 | 17 turbulence | `0x0000` |
| 76 | 18 filter | `0x0000` |

Source 0 means "none", so a depth with source 0 does nothing until a drift jump picks a source.

### Noise field and picture layer

| # | Name | Bits | Meaning | Default |
|---|---|---|---|---|
| 46 | `R_NF_W` + 0 | `[7:0]` | weight of the 64-cell noise layer | 23 |
| 47 | + 1 | `[7:0]` | 32-cell layer | 110 |
| 48 | + 2 | `[7:0]` | 16-cell layer | 23 |
| 49 | + 3 | `[7:0]` | 8-cell layer | 45 |
| 50 | + 4 | `[7:0]` | per-cell white noise | 3 |
| 51 | `R_NF_DRIFT` | `[7:0]` | noise field drift speed | 63 |
| 52 | `R_NF_CTRL` | `[0]` seed, `[1]` inject, `[2]` nbhd, `[3]` show, `[7:4]` gradient 64/32/16/8, `[9:8]` local source | reseed from the field; injected cells take the field's state; field ≥ 128 switches the neighbourhood; show the field (greyscale); per layer gradient (ridges) instead of value noise (blobs); what drives the local mix/decay: 0 field, 1 picture brightness, 2 automaton | `0x0073` |
| 53 | `R_NF_GATE` | `[7:0]` | inject noise only where the field ≥ this | 0 |
| 54 | `R_NF_TDEPTH` | `[7:0]` signed | field -> local threshold depth | 36 |
| 55 | `R_NF_MDEPTH` | `[7:0]` signed | field -> local feedback mix depth | -109 |
| 56 | `R_NF_DDEPTH` | `[7:0]` signed | field -> local feedback decay depth | 21 |
| 62 | `R_PIC` | `[7:0]` | weight of the picture layer in the field (the previous frame steers the automaton). **Mod. target 14** | 0 |
| 64 | `R_PIC_CTRL` | `[1:0]` channel, `[2]` invert, `[3]` dr_corridor, `[5:4]` dr_ripple, `[7:6]` dr_ripple_len, `[8]` dr_dark, `[9]` dr_kind, `[11:10]` dr_music, `[15:12]` dr_travel (signed) | picture layer: 0 brightness, 1 R, 2 G, 3 B; inverted. `[15:3]` Director: floor corridor, water ripple and its wavelength, dark reflection, drum (0) or tiles (1), music-camera level (Brain), drum travel. | `0x0000` |

### Generators: attractor and portrait

| # | Name | Bits | Meaning | Default |
|---|---|---|---|---|
| 65 | `R_ATTR` | `[7:0]` light, `[15:8]` density | strange attractor: light per point (0 off; n gives 48 + n/2), points per frame / 256. The brain boosts the light when fewer points are drawn than asked. | `0xC800` |
| 79 | `R_ATTR_AB` | `[7:0]` a, `[15:8]` b (signed) | map parameters (meaning depends on the family; de Jong: x' = sin(a y) - cos(b x), y' = sin(c x) - cos(d y)). The board holds base + motion. | `0xB34D` (a 77, b -77) |
| 80 | `R_ATTR_CD` | `[7:0]` c, `[15:8]` d (signed) | | `0xD633` (c 51, d -42) |
| 85 | `R_ATTR_M` | `[2:0]` motion depth, `[3]` portrait short window, `[4]` family bit 2 | a..d ride Lorenz x/y/z and LFO1 by depth/8 (applied by the brain: `[2:0]` has no flip-flops in the FPGA); portrait window (set by the brain); family bit 2: with family 1 a flame, 2 a flame with one swirl, 0 or 3 dot mandalas | `0x0003` |
| 89 | `R_FORM` | `[1:0]` family, `[2]` portrait, `[3]` portrait manual, `[5:4]` mirror, `[7:6]` portrait low-pass, `[15:8]` mirror axis | map family: 0 de Jong, 1 Clifford, 2 IFS, 3 IFS + sine fold. Music phase portrait instead of the map; manual: delay 2\|a\| + 1 samples, gain \|b\|/16 (else from the music); low-pass off / ~500 / ~250 / ~120 Hz. `[5:4]`, `[15:8]` Director: mirror off / left onto right / right onto left; axis in 2-cell steps. | `0x7800` (axis 120) |

### Mirror shape (director)

| # | Name | Bits | Meaning | Default |
|---|---|---|---|---|
| 78 | `R_MIRROR3` | `[3:0]` phase amp, `[6:4]` period, `[8:7]` shape, `[12:9]` scroll, `[15:13]` base | Director: mirror fold phase wave down the screen (amplitude in 1/8 strips, period 2^(n+5) lines, sine .. square, scroll speed, base phase) | `0x0000` |
| 90 | `R_MIRROR` | `[5:0]` strip, `[8:6]` tilt, `[9]` tilt direction, `[12:10]` wave, `[15:13]` wave frequency | Director: repeats (panels n × 16 px; off in reduced flash), axis tilt n/16, axis wave up to n × 16 px at (n + 1)/4 cycles per screen | `0x0000` |
| 91 | `R_MIRROR4` | `[4:0]` shift (signed), `[6:5]` tint kind, `[9:7]` tint amount | Director: source shift in 16 px. `[9:5]` tint: reserved, no effect in this release (drift still moves these bits). | `0x0000` |


### Glitch

| # | Name | Bits | Meaning | Default |
|---|---|---|---|---|
| 69 | `R_GLITCH` | `[7:0]` amount, `[9:8]` band, `[12]` address, `[13]` data, `[15]` slip | memory glitch (in the feedback path): how often a glitched band of rows starts (/256 per row), band up to 4n + 4 rows, bend the read address / colour bits, sideways slip. `[11:10]` and `[14]` are unused. **Mod. target 16** | `0x0000` |
| 70 | `R_GLITCH2` | `[7:0]` column XOR, `[15:8]` row XOR | address XOR masks | `0x0000` |
| 71 | `R_GLITCH3` | `[2:0]` address crush, `[5:3]` data crush, `[7:6]` rotation, `[15:8]` data XOR | clear low address bits (blocky repeats) / colour bits (posterise); channel rotation 0 none, 1 rgb -> gbr, 2 rgb -> brg, 3 swap r/b | `0x0000` |
| 83 | `R_OGL` | `[7:0]` amount, `[9:8]` band, `[10]` slip, `[11]` hold, `[12]` colour, `[13]` pixel, `[15:14]` trigger | output glitch (on the finished picture): bands per pixel row amount/256, up to 7 / 31 / 127 / 255 rows; slip, repeat the row above, colour bends (not in reduced flash), pixel blocks; trigger 0 chance, 1 picture edges, 2 either, 3 either + slip from row brightness. **Mod. target 15** | `0x0000` |
| 84 | `R_OGL2` | `[2:0]` colour crush, `[5:3]` pixel size, `[7:6]` rotation, `[15:8]` colour XOR | pixel block width 2^(n+1), half that on the LCD; drift picks at most n = 4 | `0x0000` |

### Audio, drift, safety

Registers 57 and 61 are **Brain only: no flip-flops in the FPGA; reads return the last value
written.**

| # | Name | Bits | Meaning | Default |
|---|---|---|---|---|
| 57 | `R_AUDIO` | `[0]` AGC, `[7:4]` fixed gain, `[9:8]` beat sensitivity, `[15:10]` noise gate | Automatic gain; fixed gain shift when AGC is off; beat threshold 0 (×1.5) .. 3 (×2.25); gate n × 64 of 32768 (16 ≈ -30 dBFS). See [Audio-Analysis](Audio-Analysis.md). | `0x4101` |
| 61 | `R_DRIFT` | `[0]` on, `[5:1]` groups, `[6]` unused, `[7]` music, `[10:8]` speed, `[11]` glitch group, `[15:12]` jumps | Drift on; speed (a step every 2^(7 - n) frames), music (jump on section changes, faster when loud), a jump every n × 64 frames. The brain starts with drift on and always treats all groups as on. | `0x5DFE` |
| 68 | `R_SAFE` | `[0]` safe_mode, `[1]` safe_auto, `[3:2]` safe_chroma, `[5:4]` safe_pull | **reduced-flash mode**; automatic reduced flash from power-up until something on the control link first writes this register, and after 10 s with no traffic on the link (both ignored while the full-flash jumper is fitted); extra colour strength at the same brightness (0 off, +1/4, +1/2, +1×); how far colours are pulled toward the mean brightness (0 3/4, 1 11/16, 2 5/8, 3 1/2; 3/4 while calming). The brain sets `[0]` as soon as the link is up, and again every second, unless the jumper is fitted. See [Photosensitivity](Photosensitivity.md). | `0x0002` |

### Geometry-engine port (63, 81, 82)

These three registers are the brain's write port into the geometry engine's memories
(`src/geng.v`, `src/gp.v`). In `top.v` they are `R_GP_ADDR`, `R_GP_LO` and `R_GP_HI`. They hold no
value of their own: reads return the last value written.

| # | Role |
|---|---|
| 63 | address: `[10:0]` the engine word to write next |
| 81 | low 16 bits of the data word |
| 82 | high 16 bits; **writing it stores `{82, 81}` at the address and advances the address by one** |

Engine address space:

| Address | Contents |
|---|---|
| 0..767 | program (32-bit instructions) |
| 768..1023 | table (`TBL` reads the low 24 bits; the loaders write 16-bit values) |
| 1024..1055 | parameters P0..P31 (16 bits) |
| 1056, 1057, 1058 | entry addresses of the FRAME, ROW and LINE programs |
| 1059 | control: `[0]` run, `[1]` rows on |

Stop the engine (write 0 to 1059) before loading a program. See
[Geometry-Engine](Geometry-Engine.md) for the instruction set.

---

## Addresses 96..127

Addresses 96..127 (0x60..0x7F) are **not control registers**. Writes to them are not stored, and
reads return 0. Do not put new registers here.

| Address | Use |
|---|---|
| 0x60..0x6F | reserved for the planned control panel (pins provisional) |
| **0x70** | **audio mailbox**: `[7:0]` level, `[15:8]` beat. The brain writes it every frame. The FPGA lights **LED5** from bit 15 and reports the bytes in status `0x92 [7:0]` and `0x94 [7:0]`; `0x94 [8]` reads 1 while the level is non-zero. |
| 0x71..0x7F | reserved for the planned control panel (pins provisional) |

---

## Status words (read-only, 0x80..0xA2)

| Addr | Bits | Content |
|---|---|---|
| 0x80 | `[15:0]` | marker **`0x4E56`** ("NV"): a read that returns it proves the link works |
| 0x81 | `[15:0]` | automaton generation counter |
| 0x82 | `[15:0]` | activity: cells changed in the last generation, bits 15..0 |
| 0x83 | `[0]` activity bit 16; `[15:1]` | SDRAM accesses last frame / 128 |
| 0x84 | `[15:0]` | reserved, reads 0 |
| 0x85 | `[2:0]` reserved, reads 0; `[8:3]` compositor rows skipped last frame (saturates at 63); `[14:9]` automaton jobs lost last frame; **`[15]` full-flash jumper fitted** | |
| 0x86, 0x87 | `[15:0]` each | reserved, read 0 |
| 0x88..0x8F | | memory test error bits (`memtest` builds only); otherwise read 0 |
| 0x90 | `[15:0]` | memory test passes (`memtest` builds only); otherwise reads 0 |
| 0x91 | `[0]` SDRAM initialised; `[15:1]` reserved, reads 0 | |
| 0x92 | `[7:0]` level (from mailbox 0x70); `[15:8]` reserved, reads 0 | |
| 0x93 | `[15:0]` | reserved, reads 0 |
| 0x94 | `[7:0]` beat (from mailbox 0x70); `[8]` audio present (level ≠ 0); `[15:9]` display-fetch misses last frame (saturates at 127) | |
| 0x95 | `[7:0]` contrast; `[15:8]` roughness | of the **composite picture**. Contrast = mean \|luma - mean luma\|; roughness = 128 × (mean neighbour difference at 1 cell) / (at 4 cells), capped 255. Inputs to the brain's [curator](Brain.md#the-curator). |
| 0x96 | `[7:0]` contrast; `[15:8]` roughness | the same for the **automaton's own picture** (the structure governor compares the two) |
| 0x97 | `[7:0]` structure-governor level; `[8]` reserved, reads 0; `[15:9]` clocks an SDRAM client waited last frame / 16384 (saturates) | |
| 0x98 | `[7:0]` feedback brightness (mean luma of the last frame); `[8]` reduced-flash mode active; `[15:9]` reserved (reads 0) | |
| 0x99 | `[15:0]` | reserved, reads 0 |
| 0x9A | `[15:0]` | reserved, reads 0 |
| 0x9B | `[7:0]` flash governor `calm` (rises while ≥ 2 tiles flash faster than ~1.9 per second; the top 2 bits brake the picture); `[15:8]` tiles flashing faster than the limit last frame | |
| 0x9C | `[7:0]` SDRAM calibration: passing settings (one bit each); `[11:8]` reserved, reads 0; `[14:12]` chosen capture setting; `[15]` calibration succeeded | |
| 0x9D | `[15:0]` | attractor points drawn last frame |
| 0x9E | `[15]` geometry engine present; `[14:0]` instructions the engine ran in its last event | |
| 0x9F | HDMI: compositor overruns since power-up. LCD and 720p: `[7:0]` overruns, `[11:8]` lines (720p: chunks) not stored last frame, `[15:12]` output lines short last frame | |
| 0xA0, 0xA1 | | control-panel queue head / data (for the planned control panel; read 0 in this release; reading 0xA1 pops an entry) |
| 0xA2 | `[3:0]` SDRAM clock phase; `[7:4]` the last display-fetch cut's line / 128; `[11:8]` first passing phase, counted from the start of the sweep (0 = −4 sixteenths); `[15:12]` length of the passing window | |


### What the brain reads every frame

`0x80`, `0x81`, `0x82`, `0x83`, `0x92`, `0x93`, `0x94`, `0x95`, `0x97`, `0x98`, `0x99`, `0xA0`,
`0x9D`, plus `0x85` and `0x9E` at start-up. See [Brain](Brain.md#the-frame-loop-brain_frame).
The list still includes `0x93`, `0x99` and `0xA0`, which always read 0 in this release.
