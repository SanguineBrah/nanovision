# How it was made

nanovision went from an HDMI test pattern to a release by one person working with Anthropic's Claude Code as a
programming partner. Claude Code was used throughout. The person set the goals, judged every picture on a real
screen and made every keep/drop call. Claude wrote most of the Verilog, C and Python, the test benches and the
measurement tools.

This page describes the method, because it shaped the result as much as any single design decision.

## The loop

Every change, large or small, went round the same loop:

1. **Idea**, from the person ("the lens only magnifies one way") or from measurement ("the picture is flat 27 % of
   the time").
2. **Model first.** Where possible, a subsystem got a Python model before its hardware or firmware: the geometry
   engine's is `tools/gp_asm.py`, the drift's `tools/host_drift.py`. Changes were tried on the model first, over
   many whole frames of simulated input.
3. **Simulate the RTL** in Icarus Verilog against the model, then a full simulation of the whole design when the
   output path changed. The full simulation is slow, so it ran only when needed. The benches are in `sim/`; see
   [Building](Building.md#tests).
4. **Build** with Gowin EDA. The chip was nearly full (95-99 % of its logic), so every feature had to
   earn its LUTs. Cost tables and savings passes recovered room more than once.
5. **Judge by eye.** New effects were shown on a real screen one at a time, with everything else held still, and
   the person said keep or drop. Open questions were settled by long runs with music playing, with the variants
   compared by measured picture statistics.
6. **Commit** only when every check passed.

Decisions, rejected ideas and their reasons were written down as they were made, so an idea that had already
failed was not proposed again.

## Goals that never changed

- **Never settle.** The picture should keep evolving without repeating or getting stuck. When a scene
  felt too predictable, the fix was to widen the system's space of possibilities, not to hand-craft another effect.
- **Follow the music.** Beats, bars, phrases, loudness and tone all steer the picture.
- **Smooth and seamless.** No stepped motion, no visible tiling seams. Mirrored repeats instead of wrapped ones.
- **Surprise over preference.** The brain is deliberately *not* trained on what was liked before.
- **Fit the chip.** Everything runs on one inexpensive board: a GW2AR-18 FPGA and the microcontroller that comes with it.

## Measuring a picture

"Is it good?" had to become numbers the brain could use:

- **Flatness / dull detection.** Measures of block contrast, colour variation and roughness, fitted against frames
  the person labelled. TV static scores as high contrast but looks dull, so quality falls off at very high
  roughness.
- **Flash meter.** Tiles checked against the general-flash rule of ITU-R BT.1702. It became the hardware flash
  governor of the [reduced-flash mode](Photosensitivity.md).

Several "obvious" improvements failed these measurements. A metric for structure in the picture tracked nothing
the eye could see in a long comparison, so it was not adopted.

## Proving the two brains agree

The brain was first prototyped in Python and then ported to C for the BL616. The port was checked against the
prototype register write for register write, frame for frame, over many frames and several random seeds, for both
the HDMI and LCD builds. In this repository the same idea checks the geometry processor and engine
(`tools/test_gp.py`, `tools/test_geng.py`) and the automaton and attractor (`sim/run_ca_test.ps1`,
`sim/run_attr_test.ps1`) against Python models.

## Things that were built and dropped

A partial list, to show how much was tried. Each was built, tried and removed:

- **Feedback folds**: flashing.
- **Polar feedback**: flickery.
- **Reaction-diffusion; a second transform; curl flow**: harsh on the whole picture, giving "noise soup".
- **Caustics, gradient map, dispersion**: looked like other effects, or cost more than they gave.
- **Water beat rings**: cost the water its pairings with other effects.
- **Vertical corridor**: its walls' memory walk starved the line fetch on the LCD build.
- **A hardware dull meter**: worked in the model, but did not fit the LCD build.
- **4 x 4-pixel LCD cells**: too coarse; 2 x 2 kept the detail.

Some ideas stopped at a feasibility study. A full-screen ripple tank needed more memory bandwidth and logic than
the chip had left, and risked smearing the picture.

The lesson repeated many times: harsh operations on the *whole* picture inside the feedback loop turn it to soup
almost at once. Gentle global operations (blur, turbulence) are fine. Harsh ones must stay local or sit outside
the loop, on the display path.

## Hardware lessons

- **Gowin synthesis is not Icarus.** Signed arithmetic in functions synthesised differently from simulation and
  turned the picture to noise. Such constructs were searched for and removed.
- **SDRAM capture.** The read path moved to IDDR input registers, a calibrated capture phase and finally its own
  99 MHz clock, behind asynchronous FIFOs. Each step was driven by measured line-fetch cuts.
- **Black-frame drop-outs** turned out to be output drive strength: 12 mA instead of 8 fixed them.

## Release

The release candidates were run for long stretches on both boards. HDMI and LCD are kept at parity: every effect
exists in both, and a fix on one is built and checked on the other before it is committed.
