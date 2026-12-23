# How it was made

nanovision went from an HDMI test pattern to a release by one person working with Anthropic's Claude Code as a
programming partner. Almost every commit is co-authored. The person set the goals, judged every picture on a real
screen and made every keep/drop call. Claude wrote most of the Verilog, C and Python, and the test benches,
measurement tools and the harness that tied them together.

This page describes the process, because the process shaped the result as much as any single design decision.

## The loop

Every change, large or small, went round the same loop:

1. **Idea**, from the person ("the lens only magnifies one way") or from measurement ("the picture is flat 27 % of
   the time").
2. **Model first.** Most subsystems have a Python model: the geometry engine, the drift, the brain, the audio
   analysis. Changes were tried there first, over many whole frames of simulated input.
3. **Simulate the RTL** in Icarus Verilog against the model, then a full HDMI simulation when the output path
   changed. The full simulation is slow, so it ran only when needed.
4. **Build** with Gowin EDA. The chip was nearly full (95-99 % of its logic), so every feature had to
   earn its LUTs. Cost tables and "savings passes" recovered room more than once.
5. **Look at it on a real screen**, through the harness below.
6. **Judge.** New effects were shown in live **A/B tours**: the effect pinned, captions on, everything else held
   still. The person said keep or drop. Longer questions ran as **soaks** with music playing, logged
   continuously and analysed afterwards.
7. **Commit** only when every check passed.

The loop was cheap to go round because each step was automated: Claude could run all of it, from model to board,
and the person only had to look and decide.

## The harness

The development PC was a lab bench wrapped around the board. Most of it is not part of the release, but it is what
made the loop fast:

- **The board on a wire.** A hub on the PC owned the board's USB serial link. Every other tool (the brain, scripts,
  A/B runners) talked to the board through it, so several could share the link at once.
- **The brain on the PC.** Before the brain moved to the BL616 it ran on the PC as Python, driving the board
  through the hub. A behaviour could be changed and tried at once, without reflashing anything. The C port
  came later and is held to the Python brain by the parity harness (below).
- **Eyes on the output.** The HDMI output went into a PCIe capture card and a full-screen live viewer on a second
  monitor. The viewer kept the latest frame on disk, so Claude could look at what the person was seeing. One key
  saved the current frame plus a short recording of what led up to it, so a glitch the person saw could be analysed pixel by pixel.
  Another pair of keys logged a like or a skip together with every setting in force at the time; the ratings
  report turned these into keep/drop evidence per feature.
- **Programming from a script.** Bitstreams were loaded into SRAM (or flash) by script, with the viewer stopped and
  restarted around the reload, so a build could go from synthesis to the screen without anyone touching the board.
- **Music on demand.** Soaks and A/B runs played genre-shuffled music from a home media server through the PC's
  sound output, which the hub heard by loopback. Music, recording and logging all ran without windows, so the PC
  stayed usable.
- **A/B and soak runners.** Scripts alternated variants in blocks, logged picture statistics throughout and
  summarised them per variant and per genre. An independent flash analyser (EA's IRIS) checked recordings for
  photosensitive-flash failures.
- **Memory between sessions.** Decisions, rejected ideas and their reasons were written down as they were made, so
  an idea that had already failed was not proposed again, and a judgement the person had made stayed made.

## Goals that never changed

- **Never settle.** The picture should keep evolving without repeating or getting stuck. When a scene
  felt too predictable, the fix was to widen the system's space of possibilities, not to hand-craft another effect.
- **Follow the music.** Beats, bars, phrases, loudness and tone all steer the picture.
- **Smooth and seamless.** No stepped motion, no visible tiling seams. Mirrored repeats instead of wrapped ones.
- **Surprise over preference.** The brain is deliberately *not* trained on what was liked before.
- **Fit the chip.** Everything runs on one inexpensive board: a GW2AR-18 FPGA and the microcontroller that comes with it.

## Measuring a picture

"Is it good?" had to become numbers that the brain, and the soak analyses, could use:

- **Flatness / dull detection.** Measures of block contrast, colour variation and roughness, fitted against frames
  the person labelled. TV static scores as high contrast but looks dull, so quality now falls off at very high
  roughness.
- **Black watch.** Brief near-black moments are fine; only long stretches are flagged.
- **Flash meter.** Tiles checked against the general-flash rule of ITU-R BT.1702, which led to the reduced-flash
  mode.
- **Diversity.** How much of the possibility space a long run actually visits.

Several "obvious" improvements failed these measurements. A hardware dull-meter worked in the model, but it did not
fit the LCD build, so it was dropped. A metric for structure in the picture tracked nothing the eye could see in a
long A/B, so it was not adopted.

## Proving the two brains agree

The brain was first written in Python, running on the PC and driving the board over USB serial. It was then ported
to C for the BL616. A test harness feeds both the same inputs and requires **every register write to match, frame
for frame**, over tens of thousands of frames and several random seeds. It runs after every brain change, for both
the HDMI and LCD builds. The same approach checks the audio analysis (C against Python) and the geometry
processor (Verilog against its Python model).

Parity covers the logic, not the setting. One measured difference between standalone and PC runs came from a mode
the standalone brain switches on (reduced flash) rather than from the code, so environments are now tested too.

## Things that were built and dropped

A partial list, to show how much was tried. Each was built, tried and removed:

- **Feedback folds**: flashing.
- **Polar feedback**: flickery.
- **Reaction-diffusion; a second transform; curl flow**: harsh on the whole picture, giving "noise soup".
- **Caustics, gradient map, dispersion**: looked like other effects, or cost more than they gave.
- **Water beat rings**: cost the water its pairings with other effects.
- **Vertical corridor**: its walls' memory walk starved the line fetch on the LCD build.
- **A hardware dull meter**: did not fit the LCD build.
- **4 x 4-pixel LCD cells**: too coarse; 2 x 2 kept the detail.

Some ideas stopped at a feasibility study. A full-screen ripple tank needed more memory bandwidth and logic than
the chip had left, and risked smearing the picture.

The lesson repeated many times: harsh operations on the *whole* picture inside the feedback loop turn it to soup
almost at once. Gentle global operations (blur, turbulence) are fine. Harsh ones must stay local or sit outside
the loop, on the display path.

## Hardware lessons

- **Gowin synthesis is not Icarus.** Signed arithmetic in functions synthesised differently from simulation and
  turned the picture to noise. A dedicated check now searches for such constructs.
- **SDRAM capture.** The read path moved to IDDR input registers, a calibrated capture phase and finally its own
  99 MHz clock, behind asynchronous FIFOs. Each step was driven by measured line-fetch cuts.
- **Black-frame drop-outs** turned out to be HDMI drive strength: 12 mA instead of 8 fixed them.
- **Capture cards lie.** One card dropped bottom rows; another delivered the picture upside down, which quietly
  invalidated the orientation judgements made on it until it was caught.

## Release

The release candidates were soaked on both boards. HDMI and LCD are kept at complete parity: every effect exists in
both, checked on both, and a fix on one is built and checked on the other before it is committed.
