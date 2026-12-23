"""Coupled oscillators (Kuramoto) as modulation sources 29..31, brain side.

Eight phase oscillators, each at its own natural speed (spread around a base speed), each pulled
toward the group's mean phase with the coupling strength K. Below a critical coupling (set by the
spread) they run incoherently and their sum is near zero; above it they fall into step and the sum
swells into a large collective wave -- drift walks K and the spread, so the modulation it gives
grows, fades and re-forms by itself. Optionally the beat kicks every phase toward zero (a pulse of
synchrony on the music).

  29 osc_wave   the group's summed wave (cos part of the mean field): large when in step, ~0 when not
  30 osc_sync   the order parameter R (how in step they are), 0 .. 127
  31 osc_voice  one oscillator alone: it wanders into and out of the collective

Settings (register 77, brain side; the FPGA only stores it): [3:0] base speed (period ~60 s .. ~4 s),
[7:4] spread of the natural speeds (+-55 % at 10), [11:8] coupling K, [12] beat kick. Spread 3:
they lock above K ~6; spread 8: near K 15; above ~10 they rarely lock (drift keeps the spread to 0..10).

Integer only, the same as firmware/bl616_brain/osc.c step for step; the sine
table is generated once (tools/gen_brain_tables.py writes the same values for C).
"""
import math

N = 8
SIN = [round(16384 * math.sin(2 * math.pi * i / 256)) for i in range(256)]   # Q14


def sat8(v):
    return 127 if v > 127 else -128 if v < -128 else v


class Oscillators:
    def __init__(self):
        self.th = [i * (65536 // N) for i in range(N)]      # evenly spread: incoherent at the start
        self.prev_beat = 0
        self.out = (0, 0, 0)

    def step(self, cfg, beat):
        """One frame. cfg: register 77; beat: the beat byte (status 0x94 low byte)."""
        b, s, k, kick = cfg & 15, (cfg >> 4) & 15, (cfg >> 8) & 15, (cfg >> 12) & 1
        w0 = 36 * (1 + b)
        C = sum(SIN[((t >> 8) + 64) & 255] for t in self.th)
        S = sum(SIN[(t >> 8) & 255] for t in self.th)
        onset = kick and beat >= 128 and self.prev_beat < 128
        self.prev_beat = beat
        for i, t in enumerate(self.th):
            si, ci = SIN[(t >> 8) & 255], SIN[((t >> 8) + 64) & 255]
            c = (S * ci - C * si) >> 17                     # K R sin(psi - theta) / K, +-16384
            d = w0 + ((w0 * s * (2 * i - 7)) >> 7) + ((c * k) >> 11)
            if onset:
                d -= si >> 4                                # toward phase 0 (a nudge: ~6 degrees at most)
            self.th[i] = (t + d) & 0xFFFF
        ac, as_ = abs(C), abs(S)
        r = (max(ac, as_) + (min(ac, as_) >> 1)) >> 10      # |mean field| (alpha max + beta min)
        self.out = (sat8(C >> 10), min(127, r), sat8(SIN[(self.th[0] >> 8) & 255] >> 7))
        return self.out
