# Architecture

This page gives the whole system at a glance: what runs where, at what rate and resolution,
and, most importantly, the order of the stages. That order decides which effects build up over
time and which ones only change what you see.

The detail is on these pages:
[Video-Pipeline](Video-Pipeline.md) (timing, SDRAM, HDMI and LCD output),
[Generators](Generators.md) (everything that puts light into the picture),
[Feedback-and-Colour](Feedback-and-Colour.md) (the feedback loop, colour and the output effects),
[Geometry-Engine](Geometry-Engine.md), [Audio-Analysis](Audio-Analysis.md), [Brain](Brain.md) and
[Register-Map](Register-Map.md).

## The idea in one paragraph

A cellular automaton (CA) runs on a coarse grid of cells. Every frame, each cell's state is
coloured through a palette and **blended with the previous output frame**. The previous frame is
read back from SDRAM through a zoom, rotation, shift and turbulence, then decayed and colour-shifted.
The blend is written back to SDRAM and becomes the next frame's feedback source. Points from a
strange attractor are added to that stored frame as light. A multi-scale noise field, and a
downsampled copy of the picture itself, steer the automaton and the blend locally. A small
microcontroller (the BL616 next to the FPGA) listens to the audio, decides once per frame how every
setting should move, and writes the FPGA's control registers. On the way out, a programmable
**geometry engine** can remap the stored picture (kaleidoscopes, mirrors, lenses, drums,
floors). Then the picture is smoothed, an output glitch may tear it, and it goes to HDMI or to the
LCD.

## Block diagram

```mermaid
flowchart LR
    subgraph IN["Audio in"]
        ADC["PCM1808 ADC<br/>I2S slave, 48.34 kHz"]
    end

    subgraph FPGA["GW2AR-18 FPGA (74.25 MHz pixel clock)"]
        I2S["i2s_rx<br/>clocks + 24-bit samples"]
        TAP["audio_tap<br/>24.2 kHz mono FIFO"]
        REGS["ctrl_regs<br/>96 control registers<br/>35 status words"]
        NF["noise_field<br/>4 octaves + white<br/>+ picture layer"]
        CA["cyclic_ca<br/>CA grid, 1 generation / frame"]
        PAL["palette<br/>16 entries / frame"]
        COMP["compositor (feedback.v)<br/>transform read, decay,<br/>blend, Truchet, filter"]
        ATT["attractor<br/>deposits light"]
        GOV["flash governor +<br/>structure governor<br/>(feedback.v)"]
        GENG["geometry engine<br/>(geng.v + gp.v)<br/>rows, columns, light"]
        SM["smooth<br/>cell interpolation"]
        OG["oglitch<br/>output glitch"]
        OUT["hdmi_tx + TMDS<br/>or lcd_out"]
    end

    subgraph MEM["SDRAM (64 Mbit, 99 MHz)"]
        FBUF[("2 feedback frames")]
        CAG[("CA grid")]
        LCDB[("LCD: 2 output frames")]
    end

    BL["BL616 brain<br/>audio analysis, drift,<br/>modulation, governors,<br/>geometry director"]

    ADC --> I2S --> TAP -- "'S' sample stream" --> BL
    BL -- "'W' register writes, 'R' status reads<br/>UART, 2 Mbaud" --> REGS
    REGS --> NF & CA & PAL & COMP & ATT & GENG & SM & OG
    TAP -- "samples (phase portrait)" --> ATT
    NF --> CA
    NF --> COMP
    CA <--> CAG
    CA --> PAL --> COMP
    FBUF -- "previous frame" --> COMP
    COMP -- "write-back (next frame's source)" --> FBUF
    COMP -- "picture layer" --> NF
    ATT -- "light into stored frame" --> FBUF
    COMP --> GOV --> COMP
    COMP -- "composite row" --> GENG
    FBUF -- "stored frame (row fetch)" --> GENG
    GENG --> SM --> OG --> OUT
    OUT <--> LCDB
    GOV -- "statistics (status)" --> REGS
```

## What runs where

| Part | Where | Rate | Source |
|---|---|---|---|
| Video timing, CA, noise field, palette, compositor, attractor, governors, geometry engine, smoothing, output glitch, HDMI / LCD output | FPGA fabric | per pixel / per cell / per frame | `src/*.v` |
| Feedback frames, CA grid, LCD output frames | in-package SDRAM | per frame | `src/sdram*.v` |
| Audio features (levels, bands, beat tracking, tempo, metre, tone), drift, modulation routes, activity governor, attractor motion, glitch seasons, geometry programs and their parameters | BL616 microcontroller | ~30 times a second | `firmware/bl616_brain` |
| Geometry programs (the "software" of the display geometry) | assembled from `gp/*.gpa`, loaded by the brain into the engine at run time | per event (frame, row, line) | `gp/`, `src/gp.v` |

The FPGA does everything that touches pixels or cells. The brain does everything that is decided
once per frame and needs floating-point maths, history or a lot of state.

Drift, modulation, the activity governor and the audio/music analysis exist only in the brain.
The FPGA has no copy of them: it forwards audio samples and applies the register values the brain
writes.

The BL616 is Sipeed's USB debugger chip on the Tang Nano 20K. Sipeed's firmware starts the brain
image only when the board powers up without a USB host, so a released unit is powered from a
charger (see [Hardware](Hardware.md) and [Programming](Programming.md)). If the brain does not start,
the FPGA shows a caption saying so (see [Generators](Generators.md#overlay-the-no-brain-caption)).

## Clocks

| Clock | Frequency | Made by | Drives |
|---|---|---|---|
| `clk27` | 27 MHz | on-board oscillator | PLL inputs only |
| `clk_ser` | 371.25 MHz | rPLL: 27 × 55 / 4 | HDMI serialisers (OSER10, 10 bits per pixel clock, DDR) |
| `clk_pix` | 74.25 MHz | `clk_ser` / 5 (CLKDIV) | **everything else**: video, CA, compositor, engine, UART, I2S, LCD |
| `clk_sd` | 99 MHz | second rPLL: 27 × 11 / 3 | the SDRAM controller, behind asynchronous FIFOs (`sdram_cdc.v`) |
| SDRAM clock pin | 99 MHz | the same PLL's CLKOUTP, phase adjustable in 1/16 steps | the SDRAM chip; phase chosen by calibration at power-up |

The audio clocks come from `clk_pix` by division: SCKI = /6 (12.375 MHz), BCK = /24, LRCK = /1536
(fs = 48.34 kHz). The audio sample rate is therefore locked to the video. The LCD's pixel clock
(DCLK) is a register toggling at `clk_pix` / 2 = 37.125 MHz.

## Rates and resolutions

| | HDMI build (default) | 720p build (`hd720`) | LCD build (`lcd`) |
|---|---|---|---|
| Output | 1920 × 1080, 30 Hz (CEA VIC 34) | 1280 × 720, 60 Hz (CEA VIC 4) | 800 × 480 panel, ~60 Hz refresh |
| Composition frame | 2200 × 1125 clocks = 30.0 Hz | as HDMI | 3960 × 625 clocks = 30.0 Hz |
| Cell size | 4 × 4 pixels | as HDMI (before scaling) | 2 × 2 pixels |
| Simulation grid (CA, feedback, noise field) | **480 × 270 cells** | as HDMI | **400 × 240 cells** |
| Grid row on screen for | 4 lines (8 800 clocks) | as HDMI | 2 lines (7 920 clocks) |
| Picture layer (noise field input) | 240 × 135 blocks of 8 × 8 px | as HDMI | 200 × 120 blocks of 4 × 4 px |

Everything that evolves (the CA generation, the feedback pass, the noise field, the attractor's
points, the governors and the brain) steps **once per composition frame: 30 times a second**. The
CA can be slowed to one generation every *n* frames (register 4).

The simulation runs at cell resolution. The cells become pixels only at the very end: the line
buffer holds one value per cell, the geometry engine picks a cell column per output pixel, and the
smoothing stage interpolates between cells. On the LCD the content frame is composed at 30 Hz and
stored in SDRAM. The panel then shows each stored frame twice from its own timing (see
[Video-Pipeline](Video-Pipeline.md#lcd-output)). The 720p build composes the HDMI build's full
1920 × 1080 picture, scales it to 1280 × 720 and shows it in the same way (see
[720p output](Video-Pipeline.md#720p-output)). Wherever these pages describe the HDMI build's grid,
timing or programs, they apply to the 720p build too.

## The register link

The brain and the FPGA talk over a UART (FPGA pins 69 TX / 70 RX, wired to the BL616) with
4-byte commands (`ctrl_regs.v`):

| Command | Bytes | Effect |
|---|---|---|
| Write | `'W' addr hi lo` | write 16-bit control register `addr` (0..95) |
| Read | `'R' addr x x` | reply `'r' addr hi lo`; addresses 0x80..0xA2 are read-only **status** words |
| Baud | `'B' x hi lo` | reply, then use a bit time of `{hi,lo}` pixel clocks |
| Samples | `'S' x hi lo` | reply with the drop count and up to `{hi,lo}` audio samples, 2 bytes each |

The link starts at 115 200 baud. The brain switches it to a bit time of 37 clocks (2.007 Mbaud).
After about 2 s without a complete command the FPGA falls back to 115 200 by itself, so a restarted
brain can always find it. A gap of more than 2 ms inside a command discards it.

Each frame, the brain reads a block of status words (statistics of the picture, CA activity, flash
governor level, SDRAM health), pulls the audio samples, computes, and writes the registers that
changed. Status word 0x80 always reads `0x4E56` ("NV"), which identifies the bitstream.
Registers 63, 81 and 82 are the geometry engine's program port (address, low half, high half +
write). Writes to 0x70 set the audio mailbox: the brain's audio level and beat (the beat lights
LED5).
The full map is on [Register-Map](Register-Map.md).

Register writes take effect within a few clocks. Some values are latched once a frame in vertical
blanking: the feedback transform, the palette, the attractor's budget and whether the CA steps.
Others, such as the blend mode and mix, apply from the next cell. The brain runs on its own 33.3 ms
timer. It is not locked to the FPGA's frame, so a write lands in whichever frame is current.

## Order of stages

### Per frame

The frame starts at the end of the active picture. Positions are in lines of the composition
frame; `V_ACTIVE` is 1080 (HDMI) or 480 (LCD).

| When | What happens |
|---|---|
| line `V_ACTIVE`, x = 0 | CA: the generation just computed becomes current; activity counted; decide whether this frame computes a new generation (frame divider, reseed). Noise field: octave offsets advance. Palette step cap computed. |
| line `V_ACTIVE`, x = 24 | Attractor: new frame budget (points, parameters latched). |
| line `V_ACTIVE` + 1, x < 16 | Palette: the 16 entries are rebuilt from the palette registers. |
| line `V_ACTIVE` + 2, x = 0 | Compositor **frame event**: the two SDRAM feedback buffers swap roles; feedback on/off, glitch, governor limits latched; frame transform (zoom, rotation, centre, shift, dither, turbulence phases, Mode 7 glide) computed; row 0 prepared. Geometry engine FRAME program runs. Flash and structure governors evaluate the frame just finished. |
| blanking, after that | CA preloads rows GH−3..GH−1 and 0..2; noise field generates rows 0 and 1. |
| active lines | Row by row, below. |
| the frame's last rows | The compositor writes back the last two rows (they waited for their lower neighbours). |

### Per grid row

While grid row *s* is on screen (4 lines on HDMI, 2 on the LCD):

1. **Noise field** generates row *s* + 2 into a ring of 3 row buffers.
2. **CA** loads row *s* + 3 and, if this frame steps, computes and writes back new row *s* (see
   [Generators](Generators.md#grid-and-storage)).
3. **Compositor** prepares row *s* + 1. For every cell it reads the feedback source pixel from the
   previous frame, then blends, writes the result into the display line buffer and a write-back ring,
   and writes row *s* − 1 (now with both vertical neighbours) through the write-back filter to SDRAM.
4. **Geometry engine** ROW program prepares row *s* + 1. If its row fetch is on, it fills the
   display line buffer from the stored frame instead of the compositor's row.
5. Per line: the engine's LINE program sets up the next line's column mapping and light.

### Per cell (the compositor, `feedback.v`)

This is the order inside the feedback loop. Everything in this list ends up in the frame that is
written back. It therefore **compounds**: next frame, it is part of the source.

1. **Source point**: (u, v) = centre + scale·rotation·(cell − centre) + shift + sub-cell dither,
   then the Mode 7 perspective per row, then the turbulence shears (with meander and storms),
   wrapped around the torus.
2. **Memory glitch, address**: crush, XOR and slip bend the source address (in glitch bands).
3. **SDRAM read** of the previous frame's word: RGB plus a byte of deposited light.
4. **Memory glitch, data**: crush, XOR, channel rotation on the returned pixel.
5. **+ deposited light** (attractor), added to each channel with saturation.
6. Look-ups for this cell: CA state, noise field value, picture brightness; **local mix and decay**
   from them; **local blend mask**.
7. **Palette colour** of the CA state (or the field in grey, for diagnosis).
8. **Decay**: feedback pixel × decay / 256 (decay after the structure governor and the floors).
9. Reduced-flash mode only: palette colour pulled towards the mean brightness, red softened,
   optional chroma boost.
10. **Colour shift** of the feedback pixel: +s, +2s, +3s on R, G, B.
11. **Blend** of palette colour and feedback pixel (mix, max, add, xor, difference, key), using
    the local alternative mode where the mask is set.
12. **Truchet tiles**: off the tile lines, the cell shows the faded feedback instead.
13. Stored to the display line buffer and the write-back ring. Statistics (brightness, contrast,
    roughness, flash tiles) and the picture layer are taken here.
14. **Write-back filter** (blur, sharpen, thermal erosion, depth of field), one row late, into
    SDRAM: this is the next frame's source.

### Per pixel (display only)

Nothing after the line buffer is fed back. These stages change what you see, never what the
system remembers:

1. **Line buffer** row: the compositor's composite (unfiltered), or the geometry engine's row fetch
   from the stored frame (filtered, with deposits).
2. **Geometry engine** column mapping (which cell this pixel shows) and light (brightness × s/256).
3. **Smoothing**: bilinear interpolation between cells.
4. **Output glitch**: slips, holds, colour bends and pixel blocks in bands.
5. The no-brain caption, if shown.
6. **HDMI** TMDS encoding, or **LCD**: dither to RGB565, store, replay twice.

## Feedback loops and couplings

| Loop | Path | Delay |
|---|---|---|
| Video feedback | composite → filter → SDRAM → transform read → decay → blend | 1 frame |
| Deposits | attractor → light byte in the stored frame → added on read → decayed, transformed | 0 to 1 frame |
| Picture → automaton | composite → picture layer (per 2 × 2 cells) → noise field → CA threshold, injection, neighbourhood, rule-B regions → palette → composite | 1 frame |
| Picture → local feedback | feedback pixel brightness → local mix/decay, storms, depth of field, Truchet pattern, blend mask | same cell |
| Structure governor | composite contrast/roughness vs the CA's alone → decay reduced | 1 frame |
| Flash governor | 16 × 9 (HDMI) or 10 × 12 (LCD) tile brightness transitions → `calm` → limits everywhere | 1 frame, reduced-flash mode only |
| Brain | status words + audio → registers | ~1–2 frames |

The flash governor and the statistics measure the **composite**, before the geometry engine,
smoothing and output glitch. Display-only stages are therefore limited by their own rules in
reduced-flash mode, not by the governor. See [Feedback-and-Colour](Feedback-and-Colour.md#reduced-flash-mode)
and [Photosensitivity](Photosensitivity.md).

## Resource notes

The design fills most of the GW2AR-18: block RAM holds the display line buffers (two rows × 512
cells), the write-back ring (5 rows), the noise field ring, the CA row buffers (packed four to a
block RAM, `lane_ram.v`), the flash tiles, the picture layer, the attractor's audio ring and the
geometry engine's program/table memory. Arithmetic avoids `signed` expressions: Gowin synthesis
evaluated some signed functions differently from simulation, so the code does two's complement by
hand.
