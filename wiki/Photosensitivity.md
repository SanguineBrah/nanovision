# Photosensitivity

> **Photosensitivity warning:** this project produces rapidly changing, flashing and high-contrast
> patterns that may trigger seizures in people with photosensitive epilepsy. Viewer discretion is advised.

If you build, show, film or redistribute a nanovision unit, please pass this warning on: in the documentation,
on the unit or its packaging, and at the start of any video or live show.

## Reduced-flash mode

The board has a **reduced-flash mode**. It is on by default whenever the unit runs standalone. It:

- limits the brightness difference between palette entries;
- rate-limits palette changes;
- keeps the feedback loop on, so the picture changes gradually from frame to frame;
- restricts the blend modes and caps the glitches, turbulence, colour shift and attractor brightness;
- runs a hardware **flash governor**. The picture is split into tiles (16 x 9 on HDMI, 10 x 12 on the LCD), and each tile is checked against the
  general-flash rule of ITU-R BT.1702 / WCAG 2.3.1. When tiles start to flash, the governor slows and smooths
  the image.

In a test of 20 random scenes, measured by the project's own flash meter, the time spent over the flash limits
fell from 54 of 200 seconds to 0 of 200.

Reduced-flash mode limits **flashes only. It does not limit striped or repeating patterns.** Bands, spirals and
stripes can still fill the screen in reduced-flash mode. In an overnight test with an independent analyser
(EA's IRIS), 2 of 16 five-minute recordings failed its harmful-pattern check: concentric spiral bands over most
of the screen for about a second, and low-contrast horizontal stripes on and off for most of a minute. None
failed its flash checks.

**Reduced-flash mode reduces the risk. It does not make the output safe** for people with photosensitive
epilepsy, and it is not a substitute for the warning. Do not describe a nanovision unit as "epilepsy-safe".

## Turning it off

A standalone unit starts in reduced-flash mode unless the **full-flash jumper** is fitted before power-up. The
jumper is a wire from J6 pin 4 to GND (see [Hardware](Hardware.md#full-flash-jumper)). The brain reads it once, at start-up.
An open, floating or doubtful jumper means reduced-flash mode stays on.

Register details: `safe_mode` in [Register map](Register-Map.md). How the limits work: [Feedback and colour](Feedback-and-Colour.md).
