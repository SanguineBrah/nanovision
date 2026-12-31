# Geometry Engine

The geometry engine decides **where on the stored picture each displayed pixel comes from**, and how bright it
is. It is a programmable display stage: a small processor (`src/gp.v`) runs short assembly programs on every
frame, grid row and line, and fixed hardware around it (`src/geng.v`) turns the processor's outputs into a
per-line SDRAM fetch, a per-pixel column and a per-pixel brightness. Every display-side geometry effect is one of
these programs: mirrors, water reflections, drums, glass rods, lenses, kaleidoscopes, tile shuffles, raindrops.
New effects are new programs, and adding one does not need an FPGA rebuild.

The engine is **display only**. It reads the frame the compositor stored in SDRAM, but never writes it back. The
feedback loop (see [Feedback and Colour](Feedback-and-Colour.md)) does not see the geometry, so a geometry effect
cannot build up through feedback. This keeps strong geometry from compounding, frame after frame, into
fine-grained noise, as harsh whole-picture operations do inside a feedback loop.

Contents:

1. [Where it sits](#where-it-sits)
2. [What a pixel shows](#what-a-pixel-shows)
3. [The processor](#the-processor)
4. [Instruction set](#instruction-set)
5. [Inputs and outputs](#inputs-and-outputs)
6. [The row fetch](#the-row-fetch): line mode, row mode, the fetch list, chambers
7. [The column stepper and the light](#the-column-stepper-and-the-light): the column list
8. [Timing budget](#timing-budget)
9. [SDRAM fetch bandwidth](#sdram-fetch-bandwidth)
10. [Assembler syntax and directives](#assembler-syntax-and-directives)
11. [Row and column programs: conventions and composition](#row-and-column-programs-conventions-and-composition)
12. [Programs at a glance](#programs-at-a-glance)
13. [Pairing rules](#pairing-rules)
14. [Parameters, music and the director](#parameters-music-and-the-director)
15. [The brain's write port](#the-brains-write-port)
16. [Worked example: `pulse.gpa`](#worked-example-pulsegpa)
17. [Writing and checking a new program](#writing-and-checking-a-new-program)

Numbers below are given for the HDMI build (1920 x 1080 shown as a 480 x 270 grid of 4 x 4-pixel cells) with
the LCD build (800 x 480 shown as 400 x 240 cells of 2 x 2 pixels) in brackets where it differs. The 720p
build is composed as the HDMI build, so its numbers are the same. All run the pixel clock at 74.25 MHz.

---

## Where it sits

```
 compositor (CA, feedback, generators)  ──►  SDRAM: stored frame (one 32-bit word per cell:
                                                    R, G, B + a deposit byte)
                                                         │
                          ┌──────────────────────────────┘
                          ▼
  geng.v  row fetch: one walk through the stored frame per line (or per grid row)
          ──► display line buffer (cells)          ◄── or the compositor's own rows, when the engine's rows are off
                          │
  geng.v  column stepper: per pixel, which line-buffer column to show
  geng.v  light: per pixel, a brightness multiplier (256 = 1)
                          │
  feedback.v display stage: line buffer[column] x light
                          ▼
  smooth.v (output smoothing) ─► oglitch.v (output glitch) ─► HDMI encoder / LCD output
```

`geng.v` is instantiated inside `feedback.v`; its row fetch is an SDRAM client and its column and light feed the
display stage at the end of `feedback.v`. See [Video Pipeline](Video-Pipeline.md) for the stages before and after.

Two control bits switch the engine:

- **run** (control bit 0): the processor runs events, and the column stepper and the light are in force. When it
  is off, every pixel shows its own column at brightness 1.
- **rows** (control bit 1): the engine's row fetch writes the display line buffer instead of the compositor. It
  takes effect only while the stored frames are being written, which happens when feedback is on or reduced-flash
  mode is on (`use_fb` in `geng.v`). The switch happens between rows, never inside one.

The brain sets **rows** whenever the loaded pair of programs asks for it (the `.rows` directive below). It also
holds feedback on while a row program other than `rows_plain` is loaded, so the fetch has frames to read.

---

## What a pixel shows

Per grid row (or per line, see [line mode](#line-mode-and-row-mode)), the **row fetch** fills the line buffer
by walking through the last stored frame:

```
line buffer cell k  <-  stored cell (u0 + k*du, v0 + k*dv)        (second order with the fetch list: du += ddu ...)
                        folded or wrapped round the picture's edges, plus that cell's deposited light
```

`du = 1, dv = 0` is a plain source row. Any other values rotate, skew or zoom the picture at cell resolution.
The fetch list can change `u, v, du, dv, ddu, ddv` at any cell, so a row can be bent, refracted or cut into
pieces.

Then, for each display pixel `x` of line `y`:

```
column   u <- START;  per pixel: u += du; du += ddu      (second order: lenses, barrels, rods)
         c = bounce( fold(u) + SHIFT )                    fold: none | repeat over P | mirrored repeat over P
light    s <- S0;     per pixel: s += ds; ds += dds       (256 = 1, clamped to 0 .. 511)
pixel    = line buffer[c >> CELL_LOG2]  x  s / 256        (per channel, saturated at 255)
```

The column list can change `u, du, ddu` and the light at any pixel. All of `START`, `DU`, `PERIOD` and the
rest are **outputs of the program**: the program sets the row ones per row and the line ones per line.

The column is pixel-precise even though the line buffer holds cells. A column program can therefore slide or
stretch the picture smoothly by sub-cell amounts. Vertical motion is line-precise in line mode.

### Offsets are positions

Every output is a **position**: where the walk starts and what its step is. None of them is a velocity. The
engine keeps nothing from one line or frame to the next except what the program stores in its scratch memory.
To move something, a program keeps a phase or a camera in memory, advances it in the FRAME event and writes
the resulting position every row or line. For example, `nod.gpa` traces a figure of eight as
`x = s sin a, y = (s/2) sin 2a` from the beat phase `a`. Writing those values as per-frame speeds would trace
a U instead.

---

## The processor

`src/gp.v` is a small sequential processor. It sleeps until an event, runs that event's handler from its entry
address until `END`, and goes back to sleep.

### Events

| Event | When it fires | What its program prepares |
|---|---|---|
| FRAME | once per frame, in vertical blanking | per-frame state: cameras, glides, tables, constants for the lines |
| ROW | at the start of every display line, for the next line (line 0's right after FRAME) | the row fetch's walk: `V0 U0 DUC DVC`, `FETCH`, chamber, fetch list |
| LINE | at the start of line `y - 1`, for line `y` | the column stepper and the light: `START DU DDU PERIOD FOLD SHIFT S0 DS DDS`, column list |

When several events are pending at once, FRAME runs first, then ROW, then LINE. An event that arrives while a
program is running waits in its pending flag. The ROW event fires on every line. A program in row mode only
starts a fetch on the lines where one is due (see below), so it can spread a row's work over that row's lines.

`IN ROW` reads `(y + CELL - 1) >> CELL_LOG2` for the line `y` being prepared: the grid row that the row-mode
fetch on that line serves. `IN Y` reads the line being prepared (for line-mode programs on the LCD, see
[line mode and row mode](#line-mode-and-row-mode)).

### State

- 16 registers `r0 .. r15`, 24 bits, two's complement. No register is hard-wired to zero. Registers keep their
  values between events, but row and column programs share them, so treat them as scratch within an event.
- 32 scratch words `m0 .. m31`, 24 bits, accessed with `LD`/`ST`. They keep their values between events and
  frames, and also across program loads: a new program finds whatever the previous one left there.
- Program memory of 768 words of 32 bits (addresses 0 .. 767) and a table of 256 words (TBL reads 24 bits;
  the brain loads 16-bit values, a program's own writes are 24 bits). Program and table share one memory.
- 32 parameters `P0 .. P31`, 16 bits each, written by the brain at any time and read with `IN rd, Pn`.
- A 24-bit Galois LFSR (`x^24 + x^23 + x^22 + x^17 + 1`), stepped once on each `IN rd, RAND` read. Because
  it moves one bit per read, two reads in a row are strongly correlated. `drops.gpa` runs its own LCG for that
  reason.

### Clocks per instruction

From `src/gp.v` and the clock model in `tools/check_gp_progs.py`:

| Instruction | Clocks |
|---|---|
| any instruction followed by the next word in sequence | 3 (the decode prefetches `pc + 1`) |
| taken branch, `JMP`, `CALL`, `RET` | 4 |
| `TBL` | 5 |
| `SHL`, `SHR`, `SAR` | as any other ALU operation (one-clock barrel shifter) |
| `MUL rd, ra, rb, sh` | about `8 + bits(abs(rb)) + sh`: one step per bit of `abs(rb)`, so **put the small factor in rb** |
| `DIV rd, ra, rb, sh` | about `31 + sh` (24 restoring steps after `sh` pre-shifts) |

A runaway guard ends any event after 8191 instructions. The real limit is the clock budget (see
[Timing budget](#timing-budget)), which `tools/check_gp_progs.py` checks.

---

## Instruction set

The instruction word is `op[31:27] rd[26:23] ra[22:19] rb[18:15] imm[14:0]`. `imm` is sign-extended where it
is a number. Branch and jump targets are `imm[9:0]`, a word address.

| op | Assembly | Effect |
|---|---|---|
| 0 | `NOP` | |
| 1 | `LDI rd, imm` | `rd = sext(imm)`. The assembler turns a constant outside -16384 .. 16383 into `LDI` + `LUI` (two words, any 24 bits) |
| 2 | `LUI rd, imm` | `rd[23:15] = imm[8:0]`, low 15 bits kept |
| 3 | `ADD rd, ra, rb` | `rd = ra + rb` |
| 4 | `SUB rd, ra, rb` | `rd = ra - rb` |
| 5 | `ADDI rd, ra, imm` | `rd = ra + sext(imm)`. The immediate must lie in -16384 .. 16383, or the assembler reports an error |
| 6 / 7 / 8 | `AND` / `OR` / `XOR rd, ra, rb` | bitwise |
| 9 | `SHL rd, ra, n` | `rd = ra << n` (n = 0 .. 31) |
| 10 | `SHR rd, ra, n` | logical right shift |
| 11 | `SAR rd, ra, n` | arithmetic right shift |
| 12 / 13 | `MIN` / `MAX rd, ra, rb` | signed |
| 14 | `ABS rd, ra` | |
| 15 | `MUL rd, ra, rb, sh` | `rd = (ra * rb) >> sh`: signed 48-bit product, arithmetic shift |
| 16 | `DIV rd, ra, rb, sh` | `rd = (ra << sh) / rb`: signed, truncated. Overflow or `rb = 0` saturates to +/-0x7FFFFF |
| 17 | `SIN rd, ra` | `rd = sin(2 pi ra[15:0] / 65536) * 32385` from the shared 64-entry quarter-wave table (127 x 255 at the peak) |
| 18 | `TBL rd, ra` | `rd = table[ra[7:0]]` |
| 19 | `IN rd, k` | `rd = input k` (see below) |
| 20 | `OUT k, ra` | `output k = ra` (see below) |
| 21 | `LD rd, n` | `rd = m[n]` |
| 22 | `ST n, ra` | `m[n] = ra` |
| 23 / 24 / 25 / 26 | `BLT` / `BGE` / `BEQ` / `BNE ra, rb, label` | signed compare, branch |
| 27 | `JMP label` | |
| 28 | `END` | the event is over |
| 29 | `CALL label` | `link = pc + 1`, jump. Only one level: a subroutine may not `CALL` |
| 30 | `RET` | jump to `link` |
| 31 | `CLM n` / `FLM n` | append `m[n]` to the column list (`CLM`) or the fetch list (`FLM`, imm bit 5) |

There is no flag register. Every comparison is a branch, and `MIN`/`MAX` give branch-free clamps. Fixed point is
by convention: most quantities are x 256 (positions) or x 65536 (steps), and `MUL`/`DIV` take the shift that
renormalises the result.

---

## Inputs and outputs

### Inputs (`IN rd, k`)

| k | Name | Value |
|---|---|---|
| 0 | `Y` | the line being prepared |
| 1 | `ROW` | the grid row being prepared |
| 2 | `FRAME` | a frame counter (16 bits) |
| 3 | `RAND` | the LFSR, stepped on each read |
| 4 | (`BEATPH`) | reserved: reads 0 (tied off in `geng.v`); the assembler has no name for it |
| 5 | (`BEAT`) | reserved: reads 0 (tied off in `geng.v`); the assembler has no name for it |
| 6 | (`LEVEL`) | reserved: reads 0 (tied off in `geng.v`); the assembler has no name for it |
| 7 | (`BARS`) | reserved: reads 0 (tied off in `geng.v`); the assembler has no name for it |
| 8 | `WIDTH` | the picture width in pixels (1920 [800]) |
| 9 | `HEIGHT` | the picture height in grid rows (270 [240]) |
| 10 | `PICW` | the picture width in cells (480 [400]) |
| 11 | `SAFE` | 1 in reduced-flash mode (see [Photosensitivity](Photosensitivity.md)) |
| 32 .. 63 | `P0 .. P31` | the parameters |

Music reaches programs **through parameters** (P8 .. P13, written by the brain every frame; see
[below](#music-parameters)). Inputs 4 .. 7 are decoded by the processor but wired to zero in the engine, and the
assembler gives them no names, so a program can't read them by mistake. To act on a beat, read P13: its high
byte is exactly 192 on a beat frame and 255 on a downbeat, and its decay never returns to either value
(see `shuffle.gpa`).

### Line outputs (`OUT k, ra` in a LINE program)

The hardware latches these at `x = XL` of the line before (1936 [3696]). An output that is not written keeps its
previous value, including across program loads.

| k | Name | Meaning (units) |
|---|---|---|
| 0 | `START` | the column at the first pixel (px x 256) |
| 1 | `DU` | the column step per pixel (px x 65536; 65536 = 1) |
| 2 | `DDU` | the step's change per pixel (x 2^24) |
| 3 | `PERIOD` | the fold period P (px, 12 bits; 0 = no wrap) |
| 4 | `FOLD` | 0 none, 1 repeat over P, 2 mirrored repeat (period 2P, reflected back) |
| 5 | `S` | latched by `gp.v`, unused by the engine |
| 6 | `SHIFT` | added after the fold (px x 256; only the integer part is used) |
| 7 | `S0` | the light at the first pixel (256 = 1; low 16 bits) |
| 8 | `DS` | the light's step per pixel (x 65536) |
| 9 | `DDS` | the step's change per pixel (x 2^24) |

### Row outputs (`OUT k, ra` in a ROW program)

The hardware latches these when the ROW program ends, and the fetch starts then.

| k | Name | Meaning (units) |
|---|---|---|
| 16 | `V0` (alias `SRCROW`) | the walk's start row (rows x 256) |
| 17 | `U0` | the walk's start column (cells x 256) |
| 18 | `DUC` | u step per cell (x 65536) |
| 19 | `DVC` | v step per cell (x 65536) |
| 20 | `FETCH` | bit 0: columns repeat mirrored (else plain copies); bit 1: rows repeat mirrored; bit 2: row mode |
| 21 / 22 | `CW` / `CH` | the chamber's size in cells / rows (0 = the whole picture) |
| 23 / 24 | `CX` / `CY` | the chamber's corner |

At reset, `DU` and `DUC` are 1, `S0` is 256, `FETCH` is 3 and everything else is 0.

Limits: `|DUC| < GW`, `|DVC| < GH`. The start point must lie within about 60 wraps of the picture, because the
fetch spends 64 clocks folding it into range with one add or subtract per clock.

### List and table outputs

| k | Name | Effect |
|---|---|---|
| 40 | `CL` | append `ra` to the column list |
| 41 | `FL` | append `ra` to the fetch list |
| 42 | `TP` | set the table pointer |
| 43 | `TW` | write `ra` (24 bits) to the table at the pointer, then step the pointer |

With `TP`/`TW` a program can keep state for many objects in its table, such as the twelve raindrops of
`drops.gpa` or the tile permutation of `shuffle.gpa`. Programs that do this write a mark word at table index 255.
When the mark is missing, the table belongs to another program and the program starts fresh.

---

## The row fetch

### Line mode and row mode

- **Line mode** (`FETCH` bit 2 clear, HDMI only): every line gets its own fetch. The ROW event for line `y + 1`
  runs during line `y`. When it ends, the fetch fills the line buffer half chosen by `y + 1`'s parity. Vertical
  motion is line-precise, but each fetch has less than one line (2200 clocks) to finish.
- **Row mode** (`FETCH` bit 2 set, and **always on the LCD build**): one fetch per grid row, started on the
  row's first line event (line `4T - 3` for row `T` on HDMI, every other line on the LCD). The line buffer half is
  chosen by the row's parity. The fetch gets a whole grid row of time: 8800 clocks on HDMI, 7920 on the LCD.
  Steep or slanted walks need this longer window. `kaleido.gpa`, `radial.gpa` and `prism.gpa` use row mode on HDMI.

On the LCD (2 × 2 cells), a line-mode program still fetches only once per grid row, but it sees `IN Y` change on
every line: its ROW events read `IN Y` as y + 1 (line 0 stays 0), so a program can still split its work by line
parity. `ball.gpa`, for example, writes its fetch list on even lines and its column list (its light) on odd ones.

A fetch that has not finished when the next one starts is cut short. The engine counts the cut (status
`miss`, plus the line of the last cut), and the unfetched cells keep the line buffer's old contents, which shows
as streaks on the right side of the picture.

### Repeat, fold and chamber

`u` and `v` carry 16 fraction bits and are kept in range by one add or subtract per step. That is why
`|du| < GW` and `|dv| < GH`. Past the picture's edges the walk repeats:

- **plain** (`FETCH` bit clear): the picture is a torus, and copies meet edge to edge. A seam shows wherever the
  picture itself does not wrap.
- **mirrored** (bit set, the usual choice): the period is twice the size, and the second half is folded back,
  so neighbouring copies are reflections and no seam shows anywhere.

A **chamber** (`CW x CH` cells at `CX, CY`) repeats only that part of the picture instead of the whole picture.
A small mirrored chamber is a kaleidoscope's square tube of mirrors (`kaleido.gpa`). The program must keep
`CX + CW <= GW` and `CY + CH <= GH`.

Each fetched word's top byte (the deposited light of the attractor, see
[Generators](Generators.md)) is added to R, G and B with saturation as the word enters the line buffer, the same way
the compositor adds it.

### The fetch list

A ROW program can append entries to a fetch list with `OUT FL` / `FLM`. When the program ends, the list is
handed over, and the next fetch to start uses it. Each entry is a header word followed by the fields it names:

```
header  {flags[17:12], x[11:0]}          x: the cell at which the entry applies (increasing, >= 1)
fields  in this order, only those whose flag bit is set:
        bit 0 U    (cells x 256)
        bit 1 V    (rows x 256)
        bit 2 DU   (x 65536 per cell)
        bit 3 DV   (x 65536 per cell)
        bit 4 DDU  (x 2^24 per cell^2)
        bit 5 DDV  (x 2^24 per cell^2)
```

At cell `x` the named fields are reloaded and the rest carry on. The walk is second order, so a `DDU`/`DDV`
entry bends it. A reloaded `(u, v)` must already lie within the wrap range. The fetch waits for any entry it
cannot see yet, so the fetch list has no spacing rule. Each list holds up to 128 words, in two banks (one being
written while the other is used).

With the fetch list a row can refract in two dimensions inside a region: a raindrop, a glass ball, the wedges of
a mandala, the tiles of a shuffled grid. The row program writes its own base mapping back after the region.

**A fetch list only acts on the engine's own row fetch.** A pair of programs that writes one must turn the
row fetch on with `.rows`. Otherwise the compositor's rows are shown and the list is ignored.

---

## The column stepper and the light

### Per pixel

The column stepper is a second-order accumulator: `u` (16 fraction bits), `du` and `ddu` (24 fraction bits).
The stepper starts about 250 clocks before the line, so a far-away `START` has time to be wrapped into range. The
wrap is one add or subtract per pixel, so `|du|` must stay below the wrap range. Each pixel then goes through
three registered stages:

1. **Fold**: with `FOLD = 2`, a `u` in the second half of the `2P` period is reflected (`2P - 1 - u`).
2. **Shift**: `+ SHIFT`.
3. **Bounce**: a column left of 0 or right of the last pixel is reflected once at the screen edge. A column
   beyond that reflection is clamped to the edge pixel and smears.

The result indexes the line buffer at `column >> CELL_LOG2`.

The light runs alongside it: `s += ds; ds += dds`, clamped to 0 .. 511 (up to about 2x), and multiplied into
R, G and B with saturation. Light 256 is exact.

### The column list

A LINE program (or a ROW program, see below) appends entries with `OUT CL` / `CLM`. The list is handed over when
the program ends and **stays in force for every following line** until a program writes another, so a FRAME
program can write one list for the whole frame. While the engine is stopped no list is used.

```
header  {back[18], flags[17:12], x[11:0]}
fields  in this order, only those named:
        bit 0 U    (px x 256)
        bit 1 D    (x 65536)
        bit 2 DD   (x 2^24)
        bit 3 S    (light, 256 = 1)
        bit 4 DS
        bit 5 DDS
```

At pixel `x` the named fields are reloaded and the rest carry on: `u` keeps stepping with the old `du`, `du`
with the old `ddu`. A breakpoint, a knot (`DD` alone) and a light change are all the same kind of entry. The
light fields drive a **second** light stepper, which then replaces the line's light (`S0/DS/DDS`, usually set
by the row program). Header bit 18 (`back`) hands the light back to the line's stepper.

Rules (checked by `tools/check_gp_progs.py`):

- `x` increases. `x >= 2`, except that the first entry may have `x = 0`, meaning in force from the first pixel
  (a shape cut by the left screen edge).
- Each entry lies at least `(its field count + 3)` pixels after the one before. The engine reads ahead through a
  4-word FIFO and parses one word per clock.
- A reloaded `u` must already lie within the wrap range.

The list memory is one block RAM: two banks of 128 words for the column list and two for the fetch list. Its read
port serves the column reader first.

The rods (`vdrum`, `vglass`) write their list on every line. The ball and the raindrops write theirs from the
ROW program and nothing from the LINE program, so each list stays in force for the following line.

---

## Timing budget

| Budget | HDMI | LCD | Why |
|---|---|---|---|
| ROW + LINE programs, per line | ~1 900 clocks (checker: 1896) | ~3 650 (checker: 3656) | the line's outputs are latched at `x = XL` (1936 [3696]); the events fire at `x = 0` |
| FRAME program | 44 000 clocks (checker) | 79 200 (checker) | FRAME runs in vertical blanking, and ROW for line 0 waits behind it; the checker allows half the slack |
| any event | 8191 instructions | | the hardware's runaway guard ends the event there |
| row fetch, line mode | < 2200 clocks minus the ROW program's time and 64 pre-wrap clocks, for 480 cells | n/a | the next line's fetch cuts it |
| row fetch, row mode | ~8800 clocks for 480 cells | ~7920 for 400 cells | one fetch per grid row |

Both programs of a pair share the per-line budget, which is the main reason some pairs cannot run together (see
[Pairing rules](#pairing-rules)). Six row programs pair only with `cols_plain`: `drops` and `shuffle` leave a
line too little time for any other, `tri` and `hex` leave too little program memory, `prism` sets the column fold
itself, and `lens` hands on a horizontal magnification that only `cols_plain` carries. Expensive work such as sorting drops,
precomputing a tile table or staging a band's mirror list goes into FRAME or is spread over several lines.

---

## SDRAM fetch bandwidth

The row fetch issues at most one 32-bit read per clock. It competes with the other SDRAM clients in this fixed
priority order (`src/top.v`):

1. the cellular automaton
2. the compositor
3. **the geometry engine's row fetch**
4. (LCD build) the LCD's stored-frame reader when no deadline is near. Near a deadline it goes ahead of
   everything.
5. the attractor's deposits

The 720p build puts the geometry engine's row fetch first; its stored frames use the clocks left over (see
[Video-Pipeline](Video-Pipeline.md#720p-output)).

The SDRAM (2M x 32, 4 banks of 2048 rows of 256 words, CAS latency 2) keeps one row open per bank. Reads in an
open row stream at one per clock. A read in another row costs a precharge and an activate. The controller tiles
the stored picture (`TILE = 1` in `src/sdram.v`): an SDRAM row holds a 16 x 16-cell tile, and the four banks
form a 2 x 2 checkerboard of tiles. A walk in any direction therefore stays in open rows most of the time.

Even so, a walk that crosses many tiles per row pays many row openings. Examples are steep slants, a high
`|dv|` per cell, or a fetch list that jumps around the picture. Such a fetch can run out of time, which shows as
streaks on the right of the picture. Ways to stay inside the budget:

- Use **row mode** for slanted or rotated walks (four times the window on HDMI).
- Keep `|dv|` per cell small. `water2.gpa` caps its cross ripple's slope at 0.47 rows per cell, and the 2 x 2
  build forces row mode for the same reason.
- Keep jumps on the fetch list within a few tiles.

The fetch only counts its cuts; it never stalls the display. Watch the `miss` count (see
[Register Map](Register-Map.md)) when testing a new row program with the deposit engines running.

---

## Assembler syntax and directives

`tools/gp_asm.py` is the assembler and an instruction-accurate model of the processor. `tools/gp_load.py`
reads program files, expands directives and composes programs. Program files are `gp/*.gpa`, and snippets are
`gp/_*.inc`.

### Syntax

```
; a comment
label:  OPCODE operand, operand, ...      ; one instruction per line; labels may share the line
```

- Registers `r0 .. r15`. Numbers in decimal, `0x..`, or negative.
- Input and output names may replace the numbers: `IN r1, P13`, `IN r2, Y`, `OUT START, r1`, `OUT FL, r3`.
- **Mode constants** in any number field: `W`, `H` (the picture in pixels), `GW`, `GH` (in cells), `CELL`
  (pixels per cell: 4 [2]) and `CL2` (its log2). Expressions can use `+ - * // << >>` and brackets, for example
  `LDI r1, W*128` or `ADDI r1, r1, 128//CELL`. One source file assembles for both builds: the constants follow
  `NV_VIDEO=lcd` in the environment (default HDMI).
- A label may be defined only once. A program longer than 768 words is an error.

### Entry labels

A program has up to three handlers, labelled `frame:`, `row:` and `line:`. Each handler is the contiguous region
from its label to the next entry label. A missing handler is fine: that event goes to the partner program, or to
a shared `END`.

### Directives

| Directive | Meaning |
|---|---|
| `.p N value` | P`N`'s value when the program is loaded (16 bits) |
| `.rows` | turn the engine's row fetch on (otherwise the compositor's rows are shown) |
| `.table i v v v ...` | table words from index `i` on |
| `.use NAME` | inline the snippet `gp/_NAME.inc`; its labels get a `_u<k>` suffix per use |
| `.walk N lo hi step` | the director random-walks P`N` within `lo .. hi` by at most `step` per frame. `step = 0` picks a random value when the program is drawn and keeps it while the program shows. Expressions must not contain spaces |

Snippets in this release:

- `_rowout.inc`: a row program's row outputs (`V0 U0 DUC DVC`) blended toward the plain row by the amount P15.
  Used by floor, drum, glass, wobble, parallax and kaleido.
- `_light.inc`: the line's light, blended toward 1 by P15, handed on in `m13` and written to `S0`, with `DS` and
  `DDS` set to 0. Used by floor, drum, glass, wobble, parallax, concertina, reels, lifts, equaliser and shuffle.
- `_drumframe.inc`: the drum family's FRAME logic (latched radius, travel and wrap, rolling to the axis, the camera
  wrapped into the surface's period). Used by drum and glass.
- `_drift.inc`: a camera or scroll that drifts (see [Offsets that drift](#offsets-that-drift)). Used by floor, tiles,
  reels and lifts.
- `_swaplists.inc`: ends the lists an outgoing program left in force. Used by the two stand-ins (see
  [Replacing a program](#replacing-a-program)).

---

## Row and column programs: conventions and composition

Every loaded image is **one row program plus one column program**:

| | Row program | Column program |
|---|---|---|
| owns | the row outputs (`V0 U0 DUC DVC FETCH CW..CY`), the fetch list, and the line's light (`S0 DS DDS`) | the column outputs (`START DU DDU PERIOD FOLD SHIFT`) and the column list |
| parameters | P0 .. P15 (P15 = its **amount**) | P16 .. P31 (P31 = its **amount**) |
| scratch memory | m0 .. m15 | m16 .. m31 |
| hands to the column program | `m13`: the line's light; `m14`: a column scale (x 65536); `m15`: a column shift (px x 256) | reads `m13 m14 m15` |

P8 .. P13 lie in the row range but are written by the brain with the music (see below). Row programs read
them, and column programs may too.

The **amount** (0 .. 256) is how much of the effect shows. At amount 0 every program is the identity: plain rows,
light 1, every column `x -> x`, whatever its other parameters say. The checker verifies this for every pair, which
lets the brain glide effects in and out without a jump. So *everything* a program does must be scaled by the amount:
a tilt or a phase left at full strength still bends the picture at amount 0, and it jumps when the program changes.

#### Offsets that drift

A camera or scroll that keeps moving must not be shown as `position x amount`. The position may be many turns from
home, so the picture would race through all of them during a glide, and it would jump at every wrap while the amount
is below 1. Keep the offset *as shown* instead (`_drift.inc`): it moves at `speed x amount`, wraps at the picture's
seamless period, and shrinks in proportion while the amount falls, so it is home by the shortest way when the
effect is gone.

**Horizontal motion from a row program** goes through the column stepper, so it stays pixel-precise. The row
program writes a column scale `m14` and shift `m15` per line. `cols_plain` applies them as `START = m15 + 128` (half a pixel, so shifts round to the nearest one),
`DU = m14`. The other column programs compose their own mapping with them: `sway` and `wavy` scale and offset
their mapping by them, and `vdrum`/`vglass` map their breakpoints through them. `mirror` carries only the row
program's pan (`m15 + (m14 - 1) W/2`), because its fold has no room for a scale; the scale comes back as the mirror's amount goes to 0.

### Composition

The two programs are concatenated into one image:

```
0                      : row program
...                    : free
767 - C                : column program (its branch targets moved there)
767                    : a shared END
```

With the two at opposite ends, either can be replaced while the other stays where it is. (`gp_load.py` run by hand
packs the column program right behind the row program instead; the behaviour is the same.)

Every `END` in the row program's `frame`, `row` or `line` region becomes `JMP` to the column program's handler
for the same event, if the column program has one. Each entry address is the row program's handler if it has
one, else the column program's, else the shared `END`. The table is loaded from whichever program has one. No
active pair has two table users. The parameters are the union of both programs' `.p` values, overridden by what
the brain sets. Control bit 1 (rows) is set if either program has `.rows`.

The BL616 brain does this composition at run time from relocatable modules in
`firmware/bl616_brain/gp_tables.h` (`gp_tables_lcd.h` for the LCD build), generated by
`tools/gen_gp_tables.py`. The generator checks, for every allowed pair, that the run-time composition matches
`gp_load.py`'s word for word.

Two consequences of sharing:

- **Outputs persist across loads.** A pair inherits every output it never writes from the programs before it.
  Every program must set every output it depends on, for example `SHIFT` in `sway.gpa`'s FRAME. The checker
  fills the outputs with garbage before a run to catch this.
- **Memory persists across loads.** Programs must stay in range from any leftover `m` values. The checker also
  runs each pair from random memory contents.

---

## Programs at a glance

Word counts are for the HDMI build; two LCD programs differ by one word (drops 750, hex 753). In the Fetch column,
"line" means line mode on HDMI (on the LCD every program runs in row mode), and "row" means row mode on both
builds. What each program looks like, its family and its partners are on [Effects](Effects.md#overview-table).

| Program | Side | Words | Fetch | Lists written |
|---|---|---|---|---|
| rows_plain | row | 27 | compositor's rows | |
| pulse | row | 59 | line | |
| concertina | row | 81 | line | |
| equaliser | row | 159 | line | |
| nod | row | 103 | line | |
| drops | row | 751 | line | fetch + column |
| water2 | row | 223 | line | fetch |
| wobble | row | 102 | line | |
| floor | row | 180 | line | |
| parallax | row | 135 | line | |
| reels | row | 94 | line | |
| lifts | row | 93 | line | |
| drum | row | 163 | line | |
| glass | row | 163 | line | |
| lens | row | 80 | line | |
| ball | row | 528 | line | fetch + column |
| tiles | row | 87 | line | |
| kaleido | row | 113 | row | |
| radial | row | 503 | row | fetch |
| prism | row | 740 | row | fetch |
| shuffle | row | 463 | line | fetch + column |
| tri | row | 725 | line | fetch + column |
| hex | row | 752 | line | fetch + column |
| cols_plain | column | 14 | | |
| wavy | column | 65 | | |
| sway | column | 55 | | |
| vlens | column | 151 | (turns the fetch on) | fetch + column |
| vdrum | column | 396 | | column |
| vglass | column | 451 | | column |
| mirror | column | 165 | | |

---

## Pairing rules

A row program and a column program may run together only if `pair_ok(rows, cols)` in `tools/host_gp.py` (and
`pair_ok` in `firmware/bl616_brain/gp_dir.c`) is true. With 23 row programs and 7 column programs there are 161
combinations, of which **96 pairs are allowed**, on every build. `tools/check_gp_progs.py`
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
   (columns), not even with its own kind: crossed cylinders and lenses do not read as one object.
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

---

## Parameters, music and the director

### Music parameters

The brain writes these every frame, for every program (`firmware/bl616_brain/gp_dir.c`):

| P | High byte | Low byte |
|---|---|---|
| P8 | snare onsets | timbre |
| P9 | the phase through the bar (0 .. 255 per bar; bar length 2 .. 8 beats from the downbeats, 4 until one is seen) | |
| P10 | the music's tension: the level's short average against its long one (128 steady, higher in build-ups, lower in breaks) | |
| P11 | kick onsets | hi-hat onsets |
| P12 | bass | treble |
| P13 | the beat pulse: 255 on a confident downbeat, 192 on other locked beats, then decaying by about 1/8 per frame | the beat phase: 0 .. 255 per beat, running at the tempo and pulled toward 0 at each beat |

The bytes in P8, P11 and P12 are the brain's audio features (0 .. 127) doubled. See [Audio Analysis](Audio-Analysis.md) for how
they are measured.

### The amounts

`P15 = row amount x energy scale`, `P31 = column amount x energy scale`. The **amount** glides from 0 to 256 in about
1.4 s, starting and stopping softly (`3t^2 - 2t^3`). The **energy scale** follows the brain's calm-to-intense energy axis
(see [Brain](Brain.md#energy-chapters)), smoothed and linear, from 62 % (energy 0) to 100 % (energy 255). Programs in `FULL_AMOUNT` (floor, parallax, kaleido, radial, prism, glass,
vglass) skip the energy scale and only glide: their amount blends each line with the plain picture, and a partial
blend folds or stretches them.

### How the director picks and glides programs

The brain's drift engine keeps choosing a geometry "slot" through director fields: a row mode
(plain / water / floor / drum / tiles) and the mirror on or off. See [Brain](Brain.md) and
[Register Map](Register-Map.md). The director (`gp_dir.c`, mirrored by `tools/host_gp.py`) maps each slot to a
**family** of programs and draws one at random. The family lists are in [Effects](Effects.md#families).

Each frame, for each side (rows, columns):

1. **Filter the family.** Leave out music-only programs (`pulse`, `equaliser`) in silence, and calm-only programs
   (`drops`: drawn below energy 128, kept until 144). Also leave out any program that cannot pair with the other
   side's current program (`pair_ok`, see [Pairing rules](#pairing-rules)). If nothing is left, use the family's pairable programs, and failing that,
   the plain program. While feedback is off (and reduced-flash mode is off), rows are always `rows_plain`.
2. **Switch only through zero.** If the current program is no longer allowed, or a phrase boundary asked for a
   redraw, the amount glides down to 0. At 0 a new program is drawn, its walked parameters get random starting
   values, and it is loaded (see [Replacing a program](#replacing-a-program)). It then glides in from 0. A phrase boundary triggers a redraw with
   probability 1/4 per side, only at full amount and only if the family has more than one program.
3. **Walk the parameters.** Each `.walk` parameter steps toward a random target by at most `step` per frame and
   picks a new target when it arrives. Busy music (the kick or hi-hat onset density) adds steps, up to twice the
   pace. A chord change (harmonic change above 64, at most once every 2 s) sends every walk to a new target.
4. **Map drift fields.** Some programs take parameters from drift fields instead of walks: water2, floor, drum,
   glass, tiles, vdrum, vglass and mirror (see each in [Effects](Effects.md)). The mirror's parameters additionally
   glide 1/16 of the way per frame, and a change of mirror side glides the mirror out and back in.
5. **Write only what changed.** Parameters are written in runs of consecutive numbers.

The director uses its own xorshift32 random generator.

---

## The brain's write port

The brain loads everything through three control registers:

| Register | Name | Write |
|---|---|---|
| 63 | `GP_ADDR` | the address (11 bits) |
| 81 | `GP_DATA_LO` | the low 16 bits |
| 82 | `GP_DATA_HI` | the high 16 bits. Writing it commits `{HI, LO}` at the address and steps the address |

A program word therefore takes two register writes, and consecutive words need no new address. The address space:

| Address | Contents |
|---|---|
| 0 .. 767 | program words |
| 768 .. 1023 | table |
| 1024 .. 1055 | P0 .. P31 (low 16 bits) |
| 1056 / 1057 / 1058 | entry addresses of FRAME / ROW / LINE |
| 1059 | control: bit 0 run, bit 1 rows |

### Replacing a program

One side usually changes while the other side's effect is showing, so the change must not disturb it. A program
takes longer to write than a frame lasts. If the engine simply stopped for it, the other effect would vanish for a
frame, which reads as a flash.

**The swap** (`swap_step` in `gp_dir.c` and `host_gp.py`) keeps the engine running. A small *stand-in* program
(`gp/swap_rows.gpa` or `gp/swap_cols.gpa`) is written into the free space between the two programs and takes the
outgoing side's place in the event chain. It behaves as the plain program while the new one is written over the old
one, then it hands each event to the new program, and at last it is taken out of the chain again. Every switch
happens at the start of a frame: FRAME copies P29 into a table word, and ROW and LINE follow that word. The swap
takes about 9 frames, all at amount 0. P29 and P30 are reserved for it.

**The stopped load** is used when both sides are plain or change together, or when the two programs and the
stand-in do not fit in 768 words. Control 0 stops the engine (the plain picture shows), then come the program words,
table and parameters, with FRAME as the only entry, and control 1. Two frames later, once the new program's FRAME has
run, the ROW and LINE entries and control `1 | (rows ? 2 : 0)` follow. Without that wait the lines would run on
whatever the previous program left in memory.

`python tools/check_gp_swaps.py` runs every swap the director can make on the model, with the register writes
arriving at the link's speed anywhere in a frame, and compares every line with one where nothing is being replaced.

The engine reports itself in status register `0x9E`: bit 15 is set on an engine bitstream,
and bits 14:0 hold the last event's instruction count. The brain checks bit 15 before running the director.

---

## Worked example: `pulse.gpa`

`pulse` is a row program from the plain family. On each confident beat and each clear kick, the picture squashes
vertically (more of the picture fits on the screen) and stretches sideways about the centre, then relaxes. It is
motion only, with no brightness change, and it pairs with any column program except `vlens`.

```
; Rows: pulse -- ...
; P0 beat strength   P1 kick strength   P11 / P13 music   P15 amount
.rows                       ; the engine's row fetch on (we move rows)
.p 0 3000                   ; defaults when loaded
.p 1 2000
.p 15 256
.walk 0 1500 6000 0         ; step 0: a random beat strength per appearance, fixed while it shows
.walk 1 0 4000 0            ; the same for the kick strength
```

The FRAME handler computes one squash factor `q` (x 65536) per frame:

```
frame:  LDI r14, 3
        OUT FETCH, r14      ; bits 0, 1: mirrored repeat both ways (no seams); bit 2 clear: line mode
        LDI r14, 0
        OUT CW, r14
        OUT CH, r14         ; no chamber: the whole picture repeats
        IN r1, P13
        SHR r1, r1, 8       ; r1 = the beat pulse (P13's high byte, 0 .. 255)
        IN r2, P0
        MUL r1, r1, r2, 8   ; r1 = pulse x beat strength / 256
        IN r3, P11
        SHR r3, r3, 8       ; r3 = kick onsets (P11's high byte)
        ADDI r3, r3, -64
        LDI r5, 0
        MAX r3, r3, r5      ; only kicks above 64 count: weak readings move nothing
        IN r4, P1
        MUL r3, r3, r4, 8   ; x kick strength / 256
        ADD r1, r1, r3      ; q = beat part + kick part (x 65536)
        LDI r5, 9000
        MIN r1, r1, r5      ; capped at 9000 / 65536 = 13.7 %
        IN r6, SAFE
        LDI r7, 0
        BEQ r6, r7, pfull
        SAR r1, r1, 1       ; reduced-flash mode: half the motion
pfull:  IN r8, P15
        MUL r1, r1, r8, 8   ; x the amount: q = 0 at amount 0 (the identity)
        LDI r9, 1
        SHL r9, r9, 16      ; r9 = 1.0 (x 65536)
        ADD r10, r9, r1
        ST 4, r10           ; m4 = 1 + q: the rows' scale, for the ROW handler
        SAR r11, r1, 1
        SUB r11, r9, r11
        ST 14, r11          ; m14 = 1 - q/2: the column scale handed to the column program
        SUB r12, r9, r11    ; q/2
        LDI r13, W//2
        MUL r12, r12, r13, 8
        ST 15, r12          ; m15 = (q/2)(W/2) px x 256: the shift that keeps the stretch centred
        LDI r1, 256
        ST 13, r1           ; m13 = light 1, handed to the column program
        OUT S0, r1          ; the line's light: 1 ...
        LDI r1, 0
        OUT DS, r1
        OUT DDS, r1         ; ... flat across the line
        OUT U0, r1          ; the walk starts at column 0 ...
        OUT DVC, r1         ; ... and stays on its row (dv = 0)
        LDI r1, 1
        SHL r1, r1, 16
        OUT DUC, r1         ; ... one cell per cell (du = 1)
        END                 ; composed: becomes JMP to the column program's frame handler
```

The outputs set in FRAME (`U0 DUC DVC S0 DS DDS FETCH CW CH`) persist, so the per-line work is tiny. The ROW
handler only has to move the source row:

```
row:    IN r1, Y            ; the line being prepared (line mode: a fetch per line)
        SHL r1, r1, 8-CL2   ; -> rows x 256 (a line is 1/CELL of a row)
        ADDI r1, r1, 128//CELL   ; + half a line: the line's centre
        LDI r2, GH//2
        SHL r2, r2, 8       ; c = the screen's middle row (rows x 256)
        SUB r1, r1, r2      ; line - c
        LD r3, 4            ; 1 + q (from FRAME)
        MUL r1, r1, r3, 16  ; (line - c)(1 + q)
        ADD r1, r1, r2      ; c + (line - c)(1 + q): lines spread out from the centre
        OUT V0, r1          ; the walk's source row: the fetch starts when this handler ends
        END
```

`pulse` has no LINE handler. With `cols_plain` as the partner, `cols_plain`'s LINE handler writes
`START = m15 + 128` (half a pixel, for rounding) and `DU = m14` on every line, so the horizontal stretch `u = m15 + x (1 - q/2)` keeps the screen's
centre column fixed.

**Cost:** the ROW handler is 10 single-clock-class instructions (about 3 clocks each) plus one `MUL` whose
`rb = 1 + q` has 17 bits (about 8 + 17 + 16 = 41 clocks): roughly 75 clocks, against a budget of about 1 900. At
amount 0, `q = 0`, so `V0` is each line's own row and `m14 = 1`, `m15 = 0`: the identity, as required.

---

## Writing and checking a new program

1. Write `gp/NAME.gpa`, following the row or column conventions above. Make amount 0 the identity, set every
   output you rely on, and use the mode constants (`W`, `GW`, `CELL` ...) so the program works on both builds.
2. Add it to `ROWS` or `COLS` and to a `FAMILY` in `tools/host_gp.py`. Add any pairing restriction
   (`CL_WRITERS`, `SOLO_ROWS`, `NO_PAIRS`) or `MUSIC_ONLY`/`CALM_ONLY` membership.
3. Run `tools/check_gp_progs.py`, then again with `NV_VIDEO=lcd`. Over whole frames, for every allowed pair and
   amounts 0, 128 and 256, with walked parameters at both ends of their ranges, it checks:
   - the per-line and FRAME clock budgets
   - the row-step and start-point ranges
   - the column-list and fetch-list rules
   - the identity at amount 0, with the director's settings at their extremes
   - inherited outputs and memory

   Busy programs (ball, drops, the shuffles) also get a long stress run, and the rods get a sweep of every
   position near the screen edges.
4. Run `tools/check_gp_swaps.py --only NAME`, which replaces the program and its partners in every combination
   (`--cover`: each program once out and once in beside each partner, much quicker).
5. Run `tools/gen_gp_tables.py`, then again with `NV_VIDEO=lcd`, to regenerate `gp_tables.h` and
   `gp_tables_lcd.h`. Rebuild and flash the brain (see [Programming](Programming.md)).
6. If the program takes parameters from drift fields, or belongs in `FULL_AMOUNT`, also edit
   `firmware/bl616_brain/gp_dir.c` (`params()` and the `FULL_AMOUNT` test), which are written out by hand.

The checker catches what the hardware cannot do, not what looks bad. Keep motion smooth (no stepping at cell
resolution, no live rotation of the row walk), keep repeats mirrored so no seams show, and keep the weakest setting
visible and the strongest within reason.
