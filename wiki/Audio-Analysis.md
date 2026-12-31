# Audio Analysis

A PCM1808 ADC feeds the FPGA, the FPGA streams the samples to the BL616 brain, and the brain turns
them into a few dozen numbers that steer the picture.

This page follows the signal from the ADC pins to the registers it ends up moving. See
[Hardware](Hardware.md) for wiring the ADC module, [Brain](Brain.md) for what the brain does with the
features, and [Register-Map](Register-Map.md) for the registers named here.

```
PCM1808 ──I2S──▶ i2s_rx.v ──▶ audio_tap.v ──FIFO──▶ 'S' command ──UART 2 Mbaud──▶ BL616
 (48.34 kHz,      (clocks,      (mono, /2,            (ctrl_regs.v)                  │
  24 bit)          deserialise)  24.17 kHz, 16 bit)                                   │
                                                                                      ▼
                         audio.c   levels, bands, simple beat byte   (per sample, read out per frame)
                         beat.c    onset envelope + tempo + beat tracker (per 10 ms hop)
                         spectral.c 4096-point FFT: timbre, noisiness, harmony, onsets (per frame)
                         music.c   novelty, section changes, slow energy (per frame)
                         metre.c   bars, downbeats, phrases (per beat)
                         tone.c    calm .. intense score, silence timer (per second)
```

## 1. The ADC and the I2S receiver (`src/i2s_rx.v`)

The PCM1808 runs in **slave mode** (MD1 = MD0 = 0) with **I2S format, 24 bit** (FMT = 0). The FPGA
makes every clock the ADC needs from one counter on the 74.25 MHz pixel clock, so audio and video
share one time base:

| Signal | Division | Frequency | Role |
|---|---|---|---|
| SCKI | clk / 6 | 12.375 MHz (256 fs) | ADC system clock |
| BCK  | clk / 24 | 3.094 MHz (64 fs) | bit clock; data changes on the falling edge, sampled on the rising edge |
| LRCK | clk / 1536 | **48.34 kHz** (fs) | frame clock; low = left |

The 720p and LCD builds run on the same 74.25 MHz clock, so the rates are identical there, and the ADC is
wired to the same pins (see [Hardware](Hardware.md)).

All three clocks are registered outputs (glitch-free) and are re-phased every LR frame so they
can never drift apart. DOUT goes through a 3-flip-flop synchroniser and is sampled three clocks
after the BCK rising edge to allow for the output register and the synchroniser. In I2S the MSB
arrives one BCK after each LRCK edge, so bits 1..24 of each 32-bit half frame are the sample. A
`valid` pulse marks each completed stereo frame with both channels as signed 24-bit values.

## 2. The sample tap (`src/audio_tap.v`)

All musical analysis happens in the brain; the FPGA only forwards samples.

`audio_tap.v` reduces the stereo stream to what the brain needs:

1. **Mono:** the top 16 bits of (L + R) / 2.
2. **Pair average:** two consecutive mono samples are averaged, giving **fs / 2 = 24.17 kHz,
   16-bit signed**. The average is a weak anti-alias filter (a null at 24 kHz). Everything the
   brain measures lives below about 10 kHz, so little is lost; content above 12 kHz is gone.
3. **FIFO:** 2048 samples deep (about 85 ms). The control link drains it with the `'S'` command
   (see [Register-Map](Register-Map.md#the-link-protocol)). When the FIFO is full, new samples are
   dropped and counted in an 8-bit wrapping counter that every `'S'` reply reports.

The same 24 kHz mono samples also go straight to the attractor generator, where the *music phase
portrait* draws points (s[t], s[t - d]) from them (see [Generators](Generators.md)).

The FPGA computes no audio features itself. Status `0x92 [7:0]` and `0x94 [7:0]` echo what the brain writes
to mailbox `0x70` (see [Feeding the results back](#feeding-the-results-back-to-the-fpga)), and `0x94 [8]` is set
while that level byte is non-zero; the other audio status fields read 0.

## 3. Getting the samples to the brain

Once a frame (30 times a second) the brain sends `'S' 0 hi lo` asking for up to 2048 samples. The
FPGA answers `'s' drops khi klo` followed by k samples, high byte first, where k is the smaller of
the request and what is waiting. At 24.17 kHz that is about 806 samples a frame, 1.6 kB, which
takes about 8 ms at the link's 2 Mbaud. If the brain stalls for more than about 85 ms, the FIFO
overflows and the drop counter shows it.

At start-up the brain probes for the stream (a zero-length `'S'`) up to ten times, 50 ms apart, and
then every 5 s while none is found. While audio is not flowing, it uses the beat LED as a
diagnostic (see [Brain](Brain.md#recovery-and-diagnostics)).

## 4. Levels, bands and the simple beat (`audio.c`)

`audio.c` runs once per stream sample, in single precision. Its coefficients are defined per
48 kHz input sample and compounded over the two input samples that one stream sample stands for.

| Quantity | How | Time constant / corner |
|---|---|---|
| bass | one-pole low-pass of x | ~120 Hz |
| treble | x minus a ~2 kHz low-pass | above ~2 kHz |
| mid | the ~2 kHz low-pass minus the bass low-pass | ~120 Hz .. ~2 kHz |
| level, bass, mid, treble envelopes | of \|x\|, \|bass\|, \|mid\|, \|treble\| | attack 1/16 per 48 kHz sample (~0.3 ms), release 1/8192 (~170 ms) |
| fast bass envelope | of \|bass\| | attack 1/8, release 1/512 (~11 ms) |
| slow bass average | of the fast envelope | 1/32768 (~0.7 s) |
| AGC peak | follows the level up | decays 1/131072 per sample (~2.7 s) |

**Simple beat.** A hit is counted when the fast bass envelope exceeds the slow average × k
(k = 1.5 + 0.25 × sens[0] + 0.5 × sens[1], from `R_AUDIO[9:8]`; default sensitivity 1, so
k = 1.75) **and** is above an absolute floor (65 on the 16-bit scale). After a hit there is a
refractory period of 3750 stream samples (155 ms), so there are at most ~6 hits a second.

**Once per frame** (`audio_frame`), the envelopes become bytes:

* **Noise gate with hysteresis:** the gate level is the larger of `R_AUDIO[15:10] × 64` and a fixed
  floor of 400 (about -38 dBFS; the default gate of 16 gives 1024, about -30 dBFS). The gate opens
  when the level envelope rises above it and closes below 3/4 of it. While closed, the level and
  band bytes read 0, `present` is 0, and no hit sets the beat byte (it decays to 0, below).
* **Gain:** with AGC on (`R_AUDIO[0]`, default) the gain is a power of two that puts the recent
  peak near full scale: shift = 14 - msb(peak), at most 2^10, and none if the peak is under the
  gate. With AGC off it is the fixed shift `R_AUDIO[7:4]`.
* **Normalise:** byte = envelope × 2^shift / 128, saturated at 255.
* **Beat byte:** 255 on a frame with a hit (gate open), otherwise it decays by b/8 + 1 per frame.

The result is packed in the layout of status words `0x92` ({bass, level}), `0x93` ({treble, mid})
and `0x94` ({present, beat}) and replaces what the brain read from them.

## 5. The beat tracker (`beat.c`)

The beat byte above is a simple bass-transient detector. Everything that needs to land **on the
beat** (scene changes, beat-locked motion, the geometry engine's beat clock) uses a proper tracker
instead. It works on 10 ms hops.

### Onset envelope

* The stream (24.17 kHz) is cut into hops of 242 samples (10.0 ms).
* Each hop, a 512-point Hann-windowed FFT (21 ms window) of the latest samples is summed into
  **24 log-spaced bands from 60 Hz to 10 kHz**.
* Each band is compressed as log(1 + E/100); the onset value is the sum of the **positive** changes
  since the previous hop (spectral flux), scaled by 256 and saturated to 16 bits.
* The tracker uses the onset minus its 1-second running mean, clamped at 0.

The FFT and onset envelope are single precision. The tracker below is integer only.

### Tempo

Every 50 hops (0.5 s), starting 3 s after power-up:

* Autocorrelation of the last 1000 hops (10 s) of the onset signal.
* Candidate periods are 24..100 hops, which is **250 down to 60 BPM**. Each lag L scores
  (ac[L] + ac[2L] / 2) × a fixed tempo prior (`beat_tables.h`) that favours common tempos.
* The best lag is refined by parabolic interpolation to a fraction of a hop (the period P is
  kept in hops × 256).
* **Octave guard:** a new period about 2× or 0.5× the current one (ratio 1.8..2.2 or 0.45..0.55)
  is adopted only after **6 consecutive votes** (3 s). Any other change of more than 15 % is
  adopted at once. Smaller changes move P a quarter of the way.
* **Lock** (0..15) is 2 × best score / (the sum of the positive scores / the number of candidates), capped at 15.

### Beat placement

A dynamic-programming tracker keeps a cumulative score per hop:
C[t] = onset[t] + max over τ in [P/2, 2P] of (C[t - τ] - penalty(τ / P)). The penalty table is
smallest at τ = P. The maximum of C over the last period (the earliest, if tied) marks the last beat, and the next
beat is predicted one period after it. A beat fires when time passes the prediction. Later
predictions within P/4 of it are averaged in, so the phase is corrected smoothly.

### Lead (latency compensation)

The visible reaction to a beat arrives late: frames are queued in the pipeline, the display adds
its own delay, and a register write only shows from the next frame. So the tracker reports each
predicted beat **early**:

* `BEAT_LEAD` = **13 hops (130 ms)** on HDMI.
* The LCD and 720p builds add **3 hops** (16 hops, 160 ms) because they show each frame one frame
  later.

The early beat event fires once per predicted beat. The beat phase is shifted by the same lead.

### Per-frame outputs

Once per video frame the tracker exposes:

* `beat`: a beat event this frame (already led).
* `ramp` (0..127): rises through each beat period and drops on the beat, so motion can lead *into*
  the beat.
* `wave` (signed): a triangle over two beats.
* `period`: the beat period in frames × 16.

### Steadiness and trust

The brain only lets a beat move things when it is trustworthy (`beat_ok`):

* tracker lock ≥ 8 (of 15),
* the music is not silent (`tone.quiet == 0`, see below),
* at least **4 evenly spaced beats in a row**: each interval within 1/8 of the running interval
  (or 1.5 frames, whichever is larger). The running interval follows intervals of 7..60 frames.

Doubtful beats still feed the bar model (`metre.c`), which needs every beat event.

## 6. Spectral features (`spectral.c`)

Once a frame, a **4096-point** Hann-windowed FFT of the latest 4096 stream samples (169 ms, 5.9 Hz
per bin) yields eight features. They become modulation sources 21..28. If the mean power from
100 Hz to 8 kHz is under a gate (silence), the features decay by 1/8 per frame (onsets and
harmonic change × 0.8) and harmony holds.

| # | Source | Name | How | Range |
|---|---|---|---|---|
| 0 | 21 | timbre | spectral centroid 100 Hz..8 kHz on a log scale (100 Hz -> 0, 8 kHz -> 127) | 0..127 |
| 1 | 22 | noisiness | spectral flatness in dB: 50 dB (tonal) -> 0, 10 dB (noise) -> 127 | 0..127 |
| 2 | 23 | harmony | angle of the chroma vector on the circle of fifths (smoothed 0.85/0.15) | -128..127 |
| 3 | 24 | tonality | length of that vector × 254 (how clearly one key dominates) | 0..127 |
| 4 | 25 | kick | positive log-magnitude flux 30..200 Hz against its own running mean (0.97), (ratio - 1.5) × 64, decaying × 0.8 | 0..127 |
| 5 | 26 | snare | the same, 200 Hz..2 kHz | 0..127 |
| 6 | 27 | hats | the same, 2..10 kHz | 0..127 |
| 7 | 28 | harmonic change | 1 - cosine between the fast chroma and a slow one (0.98/0.02), × 1016, smoothed 0.7/0.3 | 0..127 |

Chroma uses the bins from 80 Hz to 2 kHz, each assigned to its nearest pitch class.

## 7. Novelty, sections and slow energy (`music.c`)

`music.c` runs once per frame on the level and band bytes. Its own autocorrelation tempo and phase
are **switched off** (`no_tempo`), since the beat tracker above does that job. What remains:

* **Novelty:** the sum over bass, mid and treble of |fast average (1/16 per frame, ~0.5 s) - slow
  average (1/512, ~17 s)|, smoothed by 1/4 per frame. Source 18.
* **Section change:** fires when novelty exceeds twice its own running average (1/256 per frame,
  ~8.5 s) plus 24, after at least 300 frames (10 s) of continuous signal, and at most once every 120
  frames (4 s). It marks drops, breakdowns and new sections. A 4-bit counter of section changes is
  what drift watches.
* **Energy:** loudness averaged over ~2 s (1/64 per frame). Source 19. (This is a modulation
  source, not the brain's calm..intense *energy axis*; see [Brain](Brain.md#energy-chapters).)

## 8. Bars, downbeats and phrases (`metre.c`)

The bar model runs on the beat events. It decides between **3/4 and 4/4**, which beat of the bar
is the downbeat, and where 4-bar **phrases** start.

* After each beat event, it waits 4 frames (about the HDMI build's 130 ms lead, so the window sits on the real
  beat; the 4-frame window also covers the LCD and 720p builds' 160 ms),
  then takes the maximum over 4 frames of three values: **kick** (spectral source 25), **bass
  onset** (the frame-to-frame rise of the bass byte) and **harmonic change** (source 28).
* Each value is normalised by its own running mean (1/16 per beat). The downbeat likeness of this
  beat is kick + bass onset - harmonic change.
* This likeness is averaged per bar position, for both a 3-beat and a 4-beat bar (1/16 each time
  that position comes round).
  Each metre's score is how far its best position stands above the others (4/4 weighted ×1.07
  relative to 3/4).
* **Hysteresis:** the other metre must score 25 % higher to take over, and another downbeat
  position must beat the current one by |current| / 8 + 64.
* `stable` counts beats since the metre or downbeat last changed. The brain trusts the bars
  (`bar_ok`) once `stable ≥ 16` **and** the beat is trusted.
* **Phrases:** downbeats are counted modulo 4. A music **section change re-anchors** the count, so
  the next downbeat starts a new phrase.

## 9. Calm .. intense (`tone.c`)

`tone.c` classifies the music on a calm..intense axis, once per second, from the frames in that
second where `present` was set:

* treble share ts = treble / (bass + mid + treble),
* density dn = (mid + treble) / level,
* noisiness nz (spectral source 22).

A fixed linear model (coefficients in `tone.c`) gives a score of 0..400. A fast average (1/32
per second) and a slow one (1/1024 per second, ~17 min) of the score give the target offset
`(96 × (fast - neutral) + 96 × (fast - slow)) / 64`, clamped to ±80. The output **`tone.off`**
moves toward the target **one step per second**. It is added to the brain's energy axis.

If fewer than half the frames of a second had signal, the target is 0 and **`tone.quiet`** (seconds
without music) counts up. Any second with music resets it.

## 10. Update rates at a glance

| Rate | What |
|---|---|
| 48.34 kHz | I2S frames (FPGA) |
| 24.17 kHz | stream samples; `audio.c` envelopes and beat detector |
| 100 Hz (10 ms hops) | beat tracker onset + DP step |
| 2 Hz | tempo re-estimate |
| 30 Hz (brain frame) | audio bytes, spectral FFT, music.c, metre, beat phase / ramp / wave, all modulation |
| per beat | metre update, beat steadiness |
| 1 Hz | tone.c, energy chapters, the curator and its novelty check |

The brain's 30 Hz frame is timed by the BL616's own timer. It is not locked to the video frame.

## 11. Which visual parameters each feature drives

Every audio feature reaches the picture in one or more of three ways:

* **Modulation sources:** a route register wires a source into one of 19 targets
  (`target = base + source × depth / 128`; see [Brain](Brain.md#modulation)). Of the audio-derived sources, drift's
  jumps pick the spectral sources (21..28), novelty (18), slow loudness (19) and the beat ramp and wave (16, 17). They never
  pick the level, band or beat-byte sources (9..13), which act only through the power-up route defaults: feedback drift x ← treble until a
  jump replaces it, and noise ← bass, whose route jumps never change.
* **Fixed couplings** in the brain's code.
* **Geometry-engine parameters** (P8..P13) that the programs read (see
  [Geometry-Engine](Geometry-Engine.md)).

| Feature | Source # | Fixed couplings |
|---|---|---|
| level | 9 | drop detector (a breakdown then a return -> a fresh look); portrait loudness ratio -> portrait density; geometry tension P10 (short vs long average); tone.c; beat LED / status via mailbox 0x70 |
| bass | 10 | geometry P12 high byte; bar model (bass onset); tone.c |
| mid | 11 | tone.c; novelty / sections |
| treble | 12 | geometry P12 low byte; tone.c |
| simple beat byte | 13 | coupled-oscillator "kick" (`R_OSC[12]`); beat LED |
| roughness, contrast | 14, 15 | (picture metrics, not audio) |
| beat ramp, beat wave | 16, 17 | when a jump would give a **feedback-motion route** (zoom, rotation, drift x/y, centre x/y) a level-like envelope (sources 20, 25..27), drift puts one of these two there instead, so motion follows the beat phase instead of pumping with loudness |
| novelty | 18 | (source only) |
| section change | – | drift jump (with `R_DRIFT[7]`); re-anchors phrases |
| energy (slow loudness) | 19 | (source only) |
| timbre | 21 | geometry P8 low byte |
| noisiness | 22 | tone.c; portrait short window (`R_ATTR_M[3]`, with hysteresis) |
| harmony | 23 | (source only) |
| tonality | 24 | portrait steering level -> portrait low-pass and auto/manual (`R_FORM[7:6]`, `[3]`) |
| kick | 25 | geometry P11 high byte; walk speed of geometry parameters; bar model; portrait onset flash |
| snare | 26 | geometry P8 high byte; portrait onset flash |
| hats | 27 | geometry P11 low byte; walk speed of geometry parameters; portrait onset flash |
| harmonic change | 28 | bar model; above 64 every geometry walk heads for a new target (then 2 s rest) |
| trusted beat event | – | drift jumps wait for it; Truchet line-width pulse (4 frames, `R_TRU[5:4]`); turbulence gusts (`R_TURB2[7:0]`); music camera (mirror axis / camera speed); portrait flash; geometry beat clock P13 |
| downbeat / phrase | – | section-triggered jumps land on a downbeat, timer jumps on a phrase start; geometry bar phase P9; a phrase may redraw a geometry program |
| tone.off | – | energy axis; "loud" flag (tone.off ≥ 24): drift steps twice as fast, gusts and music camera one level stronger; music-camera speed |
| tone.quiet | – | silence behaviour (below) |

### Silence

When the music stops, these happen in order:

* **After about 1 s** (the first second with signal in fewer than half its frames): beats are no
  longer trusted (`tone.quiet > 0`), so nothing waits for them and no beat-driven motion fires.
* **After 10 s:** the geometry director stops choosing music-only programs (pulse, equaliser).
* **After 60 s:** the energy axis no longer enters calm chapters, and the music phase portrait is
  switched off (`R_FORM[2]` cleared on the board), since it would draw only noise.

Spectral features decay toward 0. While the noise gate is closed, the level and band bytes read 0
and the beat byte decays to 0.

## Feeding the results back to the FPGA

The FPGA never sees most of these numbers. What it does get:

* **Mailbox `0x70`:** each frame the brain writes {beat, level}. The FPGA shows the beat byte's top
  bit on **LED5** and reports the pair in status `0x92` (low byte) and `0x94` (low byte), so a
  status reader sees the brain's audio.
* **Modulated registers:** every audio-driven change ends up as an ordinary register write (see
  [Register-Map](Register-Map.md)).
