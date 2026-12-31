# nanovision

> **Photosensitivity warning:** this project produces rapidly changing, flashing and high-contrast
> patterns that may trigger seizures in people with photosensitive epilepsy. Viewer discretion is advised.
> See [Photosensitivity](Photosensitivity.md) before building or showing it.

nanovision turns a Sipeed **Tang Nano 20K** FPGA board into an audio-reactive music visualiser that never settles.
The FPGA grows pictures from cellular automata, strange attractors and noise fields and reshapes every frame with a
small geometry engine; the board's BL616 microcontroller runs the "brain" that listens to the music and steers it.
Output goes to an HDMI display (1080p30 or 720p60) or a Sipeed 5" 800x480 LCD.

## Start here

| I want to... | Read |
|---|---|
| build one | [Hardware](Hardware.md) → [Programming](Programming.md) ([Building](Building.md) only to change something) |
| understand how it works | [Architecture](Architecture.md), then the pages it links |
| see what every effect does | [Effects](Effects.md), [Generators](Generators.md), [Feedback and colour](Feedback-and-Colour.md) |
| write a geometry program | [Geometry engine](Geometry-Engine.md) |
| change how it reacts to music | [Audio analysis](Audio-Analysis.md), [Brain](Brain.md) |
| poke registers | [Register map](Register-Map.md) |
| know how it was made | [How it was made](How-It-Was-Made.md) |
