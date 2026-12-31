# Video pipeline

This page covers the plumbing: video timing, the SDRAM (layout, controller, calibration,
arbitration), how the feedback frame moves through it, the geometry engine's line fetch, and the
two output paths (HDMI/TMDS and the LCD). For the order of the image stages, see
[Architecture](Architecture.md). For what the stages do to the picture, see
[Feedback-and-Colour](Feedback-and-Colour.md).

## Video timing

`video_timing.v` is a plain counter pair. It produces `x`, `y` (counting through blanking), `de`,
`hsync`, `vsync` and a frame-start pulse on the pixel clock. Every other module works from these
counters. The CA, the noise field, the compositor and the geometry engine all derive "grid row
*s* comes on screen" and "vertical blanking starts" from `x`/`y` themselves. They do not exchange
handshakes, so they stay in step by construction.

Two modes are supported. `build.tcl` selects one and writes it into `src/build_config.vh`:

| Option | Mode | Active | Total (H × V) | Pixel clock | Refresh | CEA VIC | Cell grid |
|---|---|---|---|---|---|---|---|
| (default) | 2 | 1920 × 1080 | 2200 × 1125 | 74.25 MHz | 30 Hz | 34 | 480 × 270 (4 × 4 px) |
| `lcd` | 4 | 800 × 480 | 3960 × 625 | 74.25 MHz | 30 Hz content, ~60 Hz panel | (none) | 400 × 240 (2 × 2 px) |

Notes on the modes:

- The HDMI mode uses standard CEA-861 timing with positive syncs.
- In the LCD mode the "video timing" is the composition timing, not the panel's. Its 625 lines of
  3960 clocks last exactly as long as one 1080p frame (2 475 000 clocks). Each grid row of the
  finer 2 × 2 grid therefore gets 1.8 × the time of a 2200-clock line.
- `src/top.v` also contains other `VIDEO_MODE` values (0, 1, 3) and NTSC-rate, vshift and plain-DVI
  paths. They are untested leftovers, `build.tcl` never selects them, and they are not supported.

### Display latency

The display path carries `x`, `y`, `de`, `hs` and `vs` alongside the pixel through every stage, so
the syncs stay aligned with the picture: compositor and geometry engine output (5 clocks),
smoothing (8 clocks), output glitch (3 clocks), HDMI encoder (2 clocks), serialiser.

## SDRAM

The GW2AR-18 has a 64 Mbit SDR SDRAM in the package: 2M words × 32 bits, 4 banks × 2048 rows ×
256 columns. Addresses in the design are 21-bit **word** addresses.

### Memory map

| Word address | Size | Contents | Written by | Read by |
|---|---|---|---|---|
| `0x000000` | 256K words | feedback frame A | compositor (write-back), attractor (light byte) | compositor, geometry engine |
| `0x040000` | 256K words | feedback frame B | as above | as above |
| `0x080000` | 256K words | LCD build: output frame A | `lcd_out` | `lcd_out` |
| `0x0C0000` | 256K words | LCD build: output frame B | `lcd_out` | `lcd_out` |
| `0x080000` | 450K words | 720p build: output frame A | `hd_out` | `hd_out` |
| `0x110000` | 450K words | 720p build: output frame B | `hd_out` | `hd_out` |
| `0x100000` | 64 words × rows | CA grid: row *r* at `0x100000 + 64 r`, GW/8 words a row, 8 cells × 4 bits a word | CA | CA |
| `0x1FFF00` | 256 words | calibration scratch | calibration | calibration |

A feedback frame word is `{light[31:24], R[23:16], G[15:8], B[7:0]}` at address
`base | {v[8:0], u[8:0]}` for cell column *u* and row *v*. The light byte holds attractor deposits.
The compositor writes whole words with a zero light byte, so a deposit lives until its cell is next
written back.

### Address tiling

A picture row mapped straight onto an SDRAM row costs a precharge and an activate (PRE + ACT)
whenever a reader changes picture row. Steep walks through the stored frame, as in kaleidoscopes
or rotated fetches, do that on almost every word. `sdram.v` therefore permutes the address bits
(`TILE = 1`, the default):

- an SDRAM row holds a 16 × 16-cell tile: column = `{v[3:0], u[3:0]}`
- the four banks form a 2 × 2 checkerboard of tiles: bank = `{v[4], u[4]}`
- row = the remaining bits

A 32 × 32-cell block then has one row index in all four banks, and a walk in any direction stays
mostly in open rows. The permutation is the same for every client, so nothing else needs to know
about it. `TILE = 2` gives 8 × 32 tiles and `TILE = 0` maps straight.

### Controller (`sdram.v`)

- Burst length 1, a 2-entry request queue. `ready` comes from a register, so clients' handshake
  paths stay short. Reads return in order.
- One row is left open per bank, so a run of accesses within an open row issues one READ or WRITE
  per clock. Row-hit flags are computed when a request enters the queue.
- Timing at 99 MHz: CL 2, tRP 2, tRCD 2, tRAS 5, tWR 2, tRFC 7 clocks.
  An all-bank refresh is due every 1400 clocks (14.1 µs). Power-up waits 30 000 clocks.
- READ → WRITE turnaround is CL + 4 clocks.
- Every output pin leaves through an ODDR in its I/O cell. Read data is captured by IDDRs on both
  clock edges. `build.tcl` also forces I/O registers into the IOBs. Together these keep the read
  window from moving between builds.
- The SDRAM's clock pin is driven from a PLL output (CLKOUTP) whose phase can be stepped in 1/16 of
  a period (0.63 ns at 99 MHz).

### Clock-domain crossing (`sdram_cdc.v`)

The controller runs on its own 99 MHz clock. The clients and arbiters stay on the 74.25 MHz pixel
clock. Requests cross through an 8-entry asynchronous FIFO, and read data comes back through a
16-entry one (Gray-coded pointers). A credit counter caps reads in flight at 14, so neither the
read FIFO nor the arbiters' 16-deep owner FIFOs can overflow.

### Read-capture calibration (`sdram_cal.v`)

At 99 MHz and CL 2 the valid read window is only a few nanoseconds. Its position differs from board
to board, so it is measured at power-up:

1. For each of 9 clock phases (−4..+4 sixteenths around the nominal), write 256 pseudo-random words
   to the scratch area and read them back with each of the 8 capture settings (rising or falling
   edge, 2..5 clocks after the READ). A setting passes when every word matches.
2. For each setting, track the longest run of consecutive passing phases. The setting with the
   longest run wins, at the middle phase of that run.
3. Run the test once more at the chosen point. `ok` requires it to pass.

The clients are held off until the first run ends. Writing register 10 with bit 5 set starts
another run. That run waits for a quiet point in the frame: on HDMI just after the frame starts in
vertical blanking, on the LCD at content line 581. Clients only stall during it, so it is not
visible. The phase moves one sixteenth at a time with a pause after each step. The result is in
the status words 0x9C and 0xA2. Register 10 (`R_SDRAM`) controls calibration; its bits are on
[Register-Map](Register-Map.md).

### Clients and priorities

The clients are joined by a chain of two-input, **fixed-priority** arbiters (`sdram_arb.v`). Input
0 wins whenever it is requesting. Each arbiter records who owns each read in flight, so returning
data is routed back in order.

HDMI build, highest priority first:

| # | Client | Traffic per frame (1080p) | Why this rank |
|---|---|---|---|
| 1 | CA (`cyclic_ca.v`) | 270 rows × 60 words read and (when stepping) 60 written | Short bursts. Its rows must be ready before the compositor needs them. |
| 2 | Compositor (`feedback.v`) | 129 600 reads (transformed) + 129 600 writes | One job per grid row with a hard deadline: a late row is skipped. |
| 3 | Geometry engine row fetch (`geng.v`) | up to one read per cell per fetched row or line | Must finish before its line is shown; a short fetch is counted as a cut. |
| 4 | Attractor deposits (`attractor.v`) | up to `density` × 256 single-word writes | Paced over the frame; when starved it just draws fewer points. |

LCD build: the LCD's stored-picture port sits **twice** in the chain. It asks at the very top only
when a deadline is near (`m_urg`), and otherwise between the geometry fetch and the attractor:

`LCD (urgent) > CA > compositor > geometry fetch > LCD (normal) > attractor`

720p build: the geometry fetch goes **first**, because it has one line's time and the CA and compositor have
four:

`geometry fetch > CA > compositor > attractor`

Its stored picture does not go through this chain. The 99 MHz controller (`sdram_fs.v`) takes it as a second
stream (see [720p output](#720p-output)), and the attractor's deposits are gathered into batches
(`dep_batch.v`) so they open fewer SDRAM rows.

Calibration takes the bus over entirely while it runs.

## The feedback frame through memory

Two frame buffers alternate. At each frame event the compositor flips `buf_sel`. During the frame
it **reads** the buffer written last frame and **writes** the other one.

Per grid row the compositor runs one job (`J_SETUP → J_WAITCA → J_READ → J_FILT → J_WRITE`):

1. **Setup**: the row's start point from the frame transform, about 10 multiplier steps on one
   shared sequential multiplier. Mode 7 adds a per-row division.
2. **Wait** until the CA row and the noise-field row for this grid row are ready.
3. **Read** one word per cell (GW reads), in order. When neighbouring cells fall in the same SDRAM
   row (usual with tiling), the controller accepts one a clock. The blend pipeline runs as the
   words return.
4. **Filter and write**: the row *two above* now has both vertical neighbours in the 5-row
   write-back ring. It goes through the write-back filter (3 clocks a cell, one colour channel per
   clock). Once the filter is about two thirds of a row ahead, writes stream at one a clock.
   Trickled writes would let lower-priority clients in between, each costing a turnaround and a row
   change. After the last row the final two rows are written back too. These last writes give way
   to the geometry fetch whenever it is asking, because they have until the next frame event and
   the display is reading the other buffer anyway.

A job still running when the next row's slot arrives makes that row be **skipped** (counted per
frame in status 0x85). A job still running at the frame event is abandoned and counted as an
overrun (status 0x9F).

**Priming frames**: when feedback is switched on, the buffer being read does not yet hold a frame
written with feedback on. For one frame the compositor writes back but shows the CA as if
feedback were off, and the geometry engine's row fetch stays off. Without this, switching feedback
on would show a stale stored frame (or, at power-up, uninitialised SDRAM) for a frame.

Until the SDRAM has been initialised and calibrated at power-up, neither the CA nor the compositor
runs. The CA's rows live in SDRAM too.

## Line fetch (geometry engine)

When the geometry engine's row fetch is on, it fills the display line buffer itself and the
compositor's rows are not shown (the compositor still writes back as usual). For each fetched row,
cell *k* of the line buffer shows stored cell (u0 + k·du, v0 + k·dv) of the **buffer the
compositor is reading this frame**, wrapped round the torus, with its deposited light added. That
buffer is the last complete composite, after the write-back filter.

- **Line mode**: a fetch for every output line, so vertical motion is line-precise. The line
  buffer then holds a line per half instead of a grid row per half.
- **Row mode**: one fetch per grid row, which gives a longer window for slanted walks.

A fetch that does not finish before its line is shown is cut short. The missing cells show
whatever the buffer held, and the cut is counted (status 0x94 `[15:9]`). The position of the last
cut is in status 0xA2 `[7:4]`. Tiling, the fetch's rank above the attractor, and the compositor's
yielding at the end of the frame all exist to keep this count at zero. Programs and the fetch
parameters are on [Geometry-Engine](Geometry-Engine.md).

## HDMI output

`hdmi_tx.v` produces the HDMI signal:

- **Video data periods** with the 8-clock preamble and 2-clock guard band before each active line.
- **One data island per frame**, on line `V_ACTIVE + V_FP + V_SYNC + 2` (line 1091 at 1080p),
  starting at `x = H_ACTIVE + 10` in the horizontal front porch: preamble 8, guard band 2, 32
  TERC4 data clocks, guard band 2. It carries an **AVI InfoFrame** (version 2): RGB, full
  quantisation range, VIC 34, picture aspect 16:9. The packet and its
  checksums are precomputed in `src/avi_infoframe.vh`.
- **TMDS encoding** (`tmds_encoder.v`): the standard DVI 1.0 transition-minimising, DC-balanced
  8b/10b code, one symbol per pixel clock.
- **Serialisation**: four OSER10 primitives (blue, green, red, and the clock lane sending
  `0000011111`), clocked at 5 × the pixel clock in DDR. At 1080p30 that is 742.5 Mbit/s per lane.

The outputs are emulated LVDS (`ELVDS_OBUF`, LVCMOS33D) at 12 mA drive
(`constraints/nanovision_elvds.cst`).

TMDS pairs are on FPGA pins 33–40. Hot-plug detect (pin 26) only lights LED2; the output runs
whether or not a sink is present. The DDC pins (52, 53) are not used.

## 720p output

Many monitors refuse 1080p at 30 Hz. The 720p build (`build.tcl hd720`) composes exactly the HDMI build's picture
(1920 × 1080, 30 frames a second, the same grid and geometry programs) and `hd_out.v` turns it into standard
720p60 (1280 × 720, CEA VIC 4, 1650 × 750 clocks) at the same 74.25 MHz pixel clock:

```mermaid
flowchart LR
    C["composition<br/>1920 x 1080 at 30 Hz"] -->|"3 x 3 px to 2 x 2,<br/>dither, RGB565"| S["store<br/>640-word line RAM"]
    S -->|"chunks of 128 words"| M[("SDRAM<br/>frame A / B")]
    M -->|"chunks of 128 words"| R["replay<br/>ring of 8 chunks"]
    R --> P["720p60 timing<br/>two output frames per content frame"]
```

- **Scaling**: each 3 × 3 pixels become 2 × 2. The first of every three pixels (and lines) is taken as it is and
  the other two are averaged.
- **Store**: two RGB565 pixels a word with a 2 × 2 ordered dither, 640 words a line, into one of two frame buffers.
- **Replay**: the other buffer is shown twice, so both output frames are identical. A ring of 8 chunks is filled
  ahead of the output.
- The buffers swap at each content frame, so the picture is shown 33 ms later than on the HDMI build. The brain's
  720p build leads beat-locked events by an extra 30 ms to compensate.
- **Priority**: the chunks use the clocks the other clients leave free. A chunk becomes urgent, ahead of everything
  else, when the output has fewer than 2 whole chunks left or a chunk to store is about to be overwritten.
- The picture is black until a whole frame has been stored, and whenever the SDRAM is unavailable. The output
  timing keeps running, so the display keeps its lock.
- Status 0x9F `[15:8]` counts output lines that were short and chunks not stored in time, per content frame. Both
  should stay 0.

## LCD output

`lcd_out.v` drives the Sipeed 5" 800 × 480 RGB panel on the 40-pin LCD connector, RGB565 in
parallel (`constraints/nanovision_lcd.cst`). It decouples composition from the panel scan:

```mermaid
flowchart LR
    C["composition<br/>800 x 480 at 30 Hz<br/>(3960-clock lines)"] -->|"dither, RGB565<br/>2 px a word"| S["store<br/>512-word line RAM"]
    S -->|"chunks of up to 64 words"| M[("SDRAM<br/>frame A / B")]
    M -->|"one line ahead"| R["replay<br/>512-word line RAM"]
    R --> P["panel timing<br/>2200 clocks a line<br/>two panel frames per content frame"]
```

- **Store**: each finished line is dithered (2 × 2 ordered dither, so slow gradients do not band),
  packed as two RGB565 pixels a word (400 words, stride 512), and written to one of two SDRAM
  frame buffers in chunks of up to 64 words, chasing the line as it is produced.
- **Replay**: the panel runs on its own timing: 2200 pixel clocks a line (1100 DCLK at 37.125 MHz)
  and 1125 lines per content frame, which is two panel frames of 562 and 563 lines, about 60 Hz.
  It shows the **other** buffer twice, so both refreshes come from SDRAM and are identical. A
  rolling one-line buffer fetches word *w* of the next panel line as soon as the panel has read
  word *w* of the current one, leaving a whole line of slack per word.
- The buffers swap at each content frame. The panel therefore shows the frame finished one frame
  earlier, which adds 33 ms of latency over HDMI. The brain's LCD build leads beat-locked events
  by an extra 30 ms to compensate.
- **Priority**: both streams normally ask at low priority (below the geometry fetch). Near a
  deadline (a stored line with little time left to finish, or 160 clocks before the panel reads a
  word) they switch to the top of the chain.
- Panel signals: DE, plus HS (20 DCLK, active low, 46 DCLK before the first pixel) and VS (3 lines,
  active low, 23 lines before line 0), for panels that count lines in HV mode. Data changes on the
  rising DCLK edge and is stable on the falling edge, where the panel samples it.
- The panel is black until a whole frame has been stored, and whenever the SDRAM is unavailable.
  The backlight enable (pin 49) comes on after reset.
- Status 0x9F `[15:8]` counts, per content frame, panel lines that were short and lines not
  completely stored. Both should stay 0.

| Signal | FPGA pin |
|---|---|
| DCLK | 77 |
| HS, VS, DE | 25, 26, 48 |
| Backlight enable | 49 |
| R[0..4] | 42, 41, 40, 39, 38 |
| G[0..5] | 37, 36, 35, 34, 33, 32 |
| B[0..4] | 31, 30, 29, 28, 27 |

The LCD build shares pins 33–40 and 26 with the HDMI connector. Do not use both at once.

## Status LEDs

The six on-board LEDs (pins 15–20, active low), the same in both builds:

| LED | Meaning |
|---|---|
| 0 | PLL locked |
| 1 | heartbeat: toggles every 30 frames |
| 2 | HDMI hot-plug detect (always lit on the LCD build) |
| 3 | a register write arrived (stretched to ~56 ms) |
| 4 | CA running (register 0 bit 0) |
| 5 | audio beat (top bit of the beat byte the brain writes into mailbox 0x70) |
