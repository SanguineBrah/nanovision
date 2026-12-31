# nanovision

> **Photosensitivity warning:** this project produces rapidly changing, flashing and high-contrast
> patterns that may trigger seizures in people with photosensitive epilepsy. Viewer discretion is advised.
> Read [Photosensitivity](wiki/Photosensitivity.md) before building or showing it.

nanovision turns a Sipeed **Tang Nano 20K** FPGA board into a music visualiser that never settles: connect a
line-level music source and a display, and it follows the music.

| | |
|---|---|
| ![Attractor ferns reflected in perspective water](wiki/images/shots/water2-mirror.jpg) | ![Cyclic-automaton spirals under an attractor, folded by the mirror](wiki/images/shots/ca-mirror.jpg) |
| ![Reels: bands of the picture scrolling like slot-machine reels](wiki/images/shots/reels.jpg) | ![A mandala attractor over the automaton](wiki/images/shots/mandala.jpg) |

*Stills captured from the HDMI output. Each is one moment of a picture that keeps changing.*

## What it does

- **Emergent pictures.** Cellular automata, strange attractors and noise fields are fed back through SDRAM every
  frame, so trails, spirals, smoke and textures grow out of simple rules. Nothing is a canned animation.
- **A programmable geometry engine.** A small processor in the FPGA reshapes each frame on its way to the screen:
  mirrors, kaleidoscopes, lenses, drums, floors, tiles and more. The brain combines a row program with a column
  program; there are 30 programs (28 effects and two plain ones).
- **Audio-reactive.** A PCM1808 ADC feeds the music in. The board's BL616 microcontroller runs the "brain": it
  tracks the beat, bars and phrases, tells calm music from intense music, and changes scenes in time with them.
- **Never settles.** The brain keeps wandering through the parameter space, judges the picture, and moves on
  from dull or flat stretches.
- **Reduced-flash mode**, on by default, with a hardware flash governor based on
  ITU-R BT.1702 / WCAG 2.3.1. It limits flashes, not striped or repeating patterns. It reduces the risk; it does
  not remove it.

Three builds: **HDMI** at 1080p30, HDMI at **720p60** for monitors that refuse 1080p30, and the Sipeed
**5" 800 x 480 LCD**.

## Getting started

1. **Hardware:** a Tang Nano 20K, a PCM1808 ADC module, a display, a USB charger to run it, and a PC to program
   it. On a computer's USB port the brain doesn't start, so run it from the charger. See [Hardware](wiki/Hardware.md).
2. **Images:** download the matching pair for your display from the latest release (`nanovision_hdmi.fs` +
   `brain_hdmi.bin`, `nanovision_720p.fs` + `brain_720p.bin`, or `nanovision_lcd.fs` + `brain_lcd.bin`), or build
   them ([Building](wiki/Building.md)).
3. **Program the board:** [Programming](wiki/Programming.md).

## Documentation

The full documentation is in [`wiki/`](wiki/Home.md):

| | |
|---|---|
| [Architecture](wiki/Architecture.md) | how the pieces fit together |
| [Effects](wiki/Effects.md) | every effect that shapes the picture |
| [Generators](wiki/Generators.md), [Feedback and colour](wiki/Feedback-and-Colour.md) | the picture-making core in detail |
| [Geometry engine](wiki/Geometry-Engine.md) | the display processor and how to write programs for it |
| [Audio analysis](wiki/Audio-Analysis.md), [Brain](wiki/Brain.md) | how it listens and decides |
| [Video pipeline](wiki/Video-Pipeline.md), [Register map](wiki/Register-Map.md) | memory, output and the control link |
| [How it was made](wiki/How-It-Was-Made.md) | the development loop behind it |

## Repository

| Path | Contents |
|---|---|
| `src/` | the FPGA design (Verilog) |
| `constraints/` | pin and timing constraints |
| `build.tcl`, `program.ps1` | Gowin batch build and programming scripts |
| `gp/` | geometry-engine programs (`.gpa` assembly) |
| `firmware/bl616_brain/` | the standalone brain for the on-board BL616 (C) |
| `sim/` | testbenches and simulation runners |
| `tools/` | the geometry assembler, the table and header generators, the program checker and the modules they use |
| `wiki/` | the documentation |

## Licence

nanovision is free software, released under the [GNU General Public License v3.0](LICENSE).
Please pass the [photosensitivity warning](wiki/Photosensitivity.md) on with any unit, video or show you make
from it.

HDMI is a trademark of HDMI Licensing Administrator, Inc. nanovision is not affiliated with, endorsed or certified
by HDMI Licensing Administrator, Inc. Tang Nano is a product of Sipeed.
