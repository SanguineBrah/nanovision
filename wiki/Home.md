# nanovision

> **Photosensitivity warning:** this project produces rapidly changing, flashing and high-contrast
> patterns that may trigger seizures in people with photosensitive epilepsy. Viewer discretion is advised.
> See [Photosensitivity](Photosensitivity) before building or showing it.

nanovision turns a Sipeed **Tang Nano 20K** FPGA board into a music visualiser that never settles. It needs no PC.
A cheap PCM1808 audio ADC listens to a line-level music source. The FPGA grows pictures from cellular automata,
strange attractors and noise fields, feeds them back through SDRAM, and reshapes every frame
with a small programmable geometry engine. The output goes to an HDMI display (1080p30) or a Sipeed 5" 800x480 LCD.
The board's own BL616 microcontroller runs the "brain": it analyses the music, wanders through the
parameter space, judges the picture, and changes scenes on bars and phrases.

The visuals are **audio-reactive**: they follow the music. They are also **emergent**: nothing is a canned
animation. Every effect is a rule interacting with the others, so the same scene never comes back.

| | |
|---|---|
| ![Attractor ferns reflected in perspective water](images/shots/water2-mirror.jpg) | ![Cyclic-automaton spirals under an attractor, folded by the mirror](images/shots/ca-mirror.jpg) |
| ![Reels: bands of the picture scrolling like slot-machine reels](images/shots/reels.jpg) | ![A mandala attractor over the automaton](images/shots/mandala.jpg) |

*Stills captured from the HDMI output. Each is one moment of a picture that keeps changing.*

## Start here

| I want to... | Read |
|---|---|
| build one | [Hardware](Hardware) → [Building](Building) → [Programming](Programming) |
| understand how it works | [Architecture](Architecture), then the pages it links |
| see what every effect does | [Effects](Effects), [Generators](Generators), [Feedback and colour](Feedback-and-Colour) |
| write a geometry program | [Geometry engine](Geometry-Engine) |
| change how it reacts to music | [Audio analysis](Audio-Analysis), [Brain](Brain) |
| poke registers | [Register map](Register-Map) |
| know how it was made | [How it was made](How-It-Was-Made) |

## What's in the repository

| Path | Contents |
|---|---|
| `src/` | the FPGA design (Verilog) |
| `constraints/` | pin and timing constraints for the HDMI and LCD builds |
| `build.tcl` | Gowin batch build script |
| `gp/` | geometry-engine programs (`.gpa` assembly) |
| `firmware/bl616_brain/` | the standalone brain for the on-board BL616 (C) |
| `tools/` | the geometry assembler, the table and header generators, the program checker and the modules they use |

## Licence

nanovision is free software, released under the [GNU General Public License v3.0](https://www.gnu.org/licenses/gpl-3.0.html).
See `LICENSE` in the repository. Please pass the [photosensitivity warning](Photosensitivity) on with any unit,
video or show you make from it.

HDMI is a trademark of HDMI Licensing Administrator, Inc. nanovision is not affiliated with, endorsed
or certified by HDMI Licensing Administrator, Inc.
