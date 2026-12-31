"""The geometry director: drift, the curator, energy and the music camera keep choosing the display's geometry
through the geometry fields (dr_mode / dr_kind / dr_* reader fields, m7_*, the mirror fields); this turns them
into geometry-engine programs (gp/*.gpa: one row program + one column
program, composed) and their parameters, and glides between programs through their amounts (P15 rows, P31
columns: 0 = plain): the old program glides out, the next one is loaded at 0 and glides in. While the other side's
program shows, the engine keeps running through the load (swap_step: a stand-in for the changing side's program).

Each field choice is a FAMILY of programs (the floor, for example, also draws parallax, reels and lifts); one is
drawn when the family comes in. Parameters without fields of their own are WALKED (.walk in the program: a random start, then
random targets, a few steps a frame), so the new effects never settle. P13 carries the music: a beat clock
(phase, low byte) and a pulse on each locked beat (high byte). Not expressible: the mirror's tint.
No rotation (at cell resolution a turning picture steps visibly): spin is out of the families, the floor pans
instead of turning; horizontal motion goes through the column stepper
(pixel-precise, per line: row programs hand it m14 / m15).

firmware/bl616_brain/gp_dir.c is the same step for step; tools/gen_gp_tables.py builds its tables from the lists
here.

    from host_gp import Director; d = Director(board, log); d.frame(registers, safe, beat)   (once a frame)
"""
import os

from regfields import FIELDS
import gp_asm
import gp_load

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GP = os.path.join(ROOT, "gp")
W, H, GW, GH = (gp_asm.SYMS[k] for k in ("W", "H", "GW", "GH"))   # (the video mode: NV_VIDEO=lcd is 800 x 480)
C4 = 4 // gp_asm.SYMS["CELL"]   # cells / rows per 4 px (the LCD's 2 x 2 cells: 2): sizes and speeds in cells kept the same on screen
FLOOR_MAG = 8   # floor, flash-safe mode: the most the near ground may stretch the picture (x, each way): K raised to keep the nearest
                #  line under it -- at 13-25 x the near ground turns fine texture into wide stripes that flip light /
                #  dark (most of the time spent at the flash limit); 3-7 x stays quiet


def tdiv(a, b):
    """a / b truncated toward 0, as C's (gp_dir.c): signed sizes scaled alike in both brains"""
    q = abs(a) // abs(b)
    return q if (a >= 0) == (b >= 0) else -q


MUSIC_ONLY = {"pulse", "equaliser"}        # (nothing to show without music: not drawn in silence, and one showing glides out)
CALM_ONLY = {"drops"}                       # (drawn only in calm chapters, energy < CALM_E: drops
CALM_E, CALM_KEEP = 128, 144                #  belong with low-intensity music; once on, kept until energy reaches CALM_KEEP)
CL_WRITERS = {"ball", "drops", "vlens", "vdrum", "vglass", "shuffle", "tri", "hex"}   # (shuffle, tri, hex: their tile lines)
NO_PAIRS = {(r, c) for r in ("drum", "glass", "lens") for c in ("vdrum", "vglass", "vlens")}   # (pairs that don't work together:
             #  no drum, rod or lens across a drum, rod or lens, not even its own kind)
SOLO_ROWS = {"prism", "drops", "tri", "hex", "shuffle"}     # (row programs that pair with cols_plain alone: drops and shuffle (its tile lines) leave a LINE too little time for any other, tri and hex too little program memory; prism sets the columns' PERIOD / FOLD itself)
# (ball + sway fits a line (ball's column list carries only its light); ball with mirror or wavy is ~6 % over a line:
#  out. ball with vlens, vdrum, vglass: two column-list writers, out by CL_WRITERS)
NO_PAIRS |= {("ball", "mirror"), ("ball", "wavy")}


def pair_ok(rows, cols):
    """may this row and column program run together (gp_dir.c's pair_ok): not two column-list writers, a solo row
    program only with cols_plain, not a pair judged out (NO_PAIRS), and the two in the program memory (768 words, with the shared END)"""
    return (not (rows in CL_WRITERS and cols in CL_WRITERS) and not (rows in SOLO_ROWS and cols != "cols_plain")
            and (rows, cols) not in NO_PAIRS
            and SIZE[rows] + SIZE[cols] + 1 <= 768)   # (write the column list: never a row and a column one together --
                                                     #  their entries would interleave out of order)
MIRROR_GLIDE = (16, 17, 18, 19, 20, 21, 23, 25, 26, 27)   # (the mirror's parameters that glide; P24, its side, glides out and in)
HC_ON = 64                                  # harmonic change (source 28, 0 .. 127): a chord change above this
GLIDE = 6                                   # a glide's steps a frame (256 / 6: ~1.4 s at 30 fps)


def ease(a):
    """a glide's position (0 .. 256) -> the amount: a soft start and stop (3 t^2 - 2 t^3; at most 1.5 x GLIDE a frame)"""
    return a * a * (768 - 2 * a) >> 16


FULL_AMOUNT = {"floor", "parallax", "kaleido", "radial", "prism", "glass", "vglass"}   # (the energy axis leaves their amount whole: below)
RNG_SEED = 0x9E3779B9                       # (the director's own xorshift32: gp_dir.c draws the same)
ROWS = ["rows_plain", "water2", "floor", "drum", "tiles", "wobble", "parallax", "glass", "kaleido", "pulse", "lens", "concertina", "reels", "lifts", "equaliser", "nod", "ball", "radial", "prism", "drops", "shuffle", "tri", "hex"]   # (the row programs in use)
COLS = ["cols_plain", "mirror", "wavy", "sway", "vlens", "vdrum", "vglass"]   # (the column programs in use)
# the two lenses behave the same, magnifying equally both ways: each pairs with the plain
#  program alone -- vlens magnifies down through the fetch list over rows_plain's rows; lens across through the
#  column scale it hands on, which the mirror drops (one way only), wavy squeezes unevenly and sway shears
NO_PAIRS |= {(r, "vlens") for r in ROWS if r != "rows_plain"} | {("lens", c) for c in COLS if c != "cols_plain"}
# floor and parallax lose their sideways scale under the mirror (it carries only the pan): out
NO_PAIRS |= {("floor", "mirror"), ("parallax", "mirror")}
# floor with its corridor walls under vglass needs up to ~2000 clocks a line on 1080p (the budget 1896): out on both builds
NO_PAIRS |= {("floor", "vglass")}
# a field choice -> the programs drawn from (repeats weight them: the family's namesake stays the likeliest)
FAMILY = {"rows_plain": ["rows_plain"] * 6 + ["pulse", "concertina", "equaliser", "nod", "drops"], "water": ["water2", "water2", "wobble"],
          "floor": ["floor", "floor", "parallax", "reels", "lifts"], "drum": ["drum", "drum", "glass", "lens", "ball"], "tiles": ["tiles", "kaleido", "radial", "prism", "shuffle", "tri", "hex"],
          "cols_plain": ["cols_plain"] * 4 + ["wavy", "sway", "vlens", "vdrum", "vglass"], "mirror": ["mirror"]}
# programs this mode cannot run: never drawn, not checked (none at present)
OUT_OF_MODE = set()
FAMILY = {k: [n for n in v if n not in OUT_OF_MODE] for k, v in FAMILY.items()}
WALKS = {n: gp_load.read_walks(os.path.join(GP, n + ".gpa")) for n in ROWS + COLS}
SIZE = {n: gp_load.words_of(os.path.join(GP, n + ".gpa")) for n in ROWS + COLS}   # (program words: a pair must fit)
MODS = {n: gp_load.module(n) for n in ROWS + COLS + ["swap_rows", "swap_cols"]}
SWAP_LOAD, SWAP_NEW, SWAP_END = 4, 5, 8     # a swap's steps, in brain frames: the old program's lines run until the next frame starts,
                                            #  the new one is written at SWAP_LOAD, runs from SWAP_NEW, SWAP_END ends it
START = 2                                   # brain frames after a load that stopped the engine: its first FRAME has run, ROW and LINE follow
MARKED = {"drops", "shuffle", "tri", "hex"}  # (row programs keeping state in the table: word 255 their mark)
SWAP_KEEP = {"rows": set(range(8)) | {14}, "cols": set(range(16, 31))}   # (a side's own parameters: the old program's until the load)


def fits_swap(rows, cols, new_rows, new_cols):
    """the programs before and after, and the stand-in between them, all in the program memory"""
    if rows in MARKED and cols != new_cols:
        return False                                                    # (a running shuffle's mark is in the switch's word)
    s = len(MODS["swap_rows" if rows != new_rows or cols == new_cols else "swap_cols"]["words"])
    return max(SIZE[rows], SIZE[new_rows]) + max(SIZE[cols], SIZE[new_cols]) + 1 + s <= 768


def music_words(src):
    """P12: bass (high byte) / treble (low); P11: kick onsets (high) / hats onsets (low) -- the brains' modulation
    sources 10, 12, 25, 27 (0 .. 127 each, doubled)"""
    g = (lambda k: min(255, 2 * max(0, (src or {}).get(k, 0))))
    return (g(10) << 8) | g(12), (g(25) << 8) | g(27)


def prog(name):
    return os.path.join(GP, name + ".gpa")


class Director:
    def __init__(self, board, log=None):
        self.b = board
        self.log = log or (lambda m: None)
        self.rs = RNG_SEED
        self.rows, self.cols = "rows_plain", "cols_plain"   # loaded
        self.amt = {"rows": 0, "cols": 0}
        self.walk = {"rows": [], "cols": []}                # [n, value, target, lo, hi, step]
        self.sent = {}                                      # parameters as on the board
        self.loaded = False
        self.lrows = None                                   # the row program last loaded
        self.bn, self.bint, self.bph, self.benv = 0, 15 << 8, 0, 0   # the beat clock
        self.tS = self.tL = 0                               # tension: the level's short / long averages
        self.bk, self.blen = 0, 4                           # the bar clock: beats since the downbeat, beats a bar
        self.esc = 256 << 8                                 # the energy's scale on the amounts (x 65536, smoothed)
        self.od = self.wacc = 0                             # onset density (kick / hats, smoothed); the walks' extra steps
        self.hc_hi, self.hc_rest = False, 0                 # harmonic change: above the threshold; frames of rest
        self.redraw = self.redraw_c = False                 # a phrase asked for another draw from the family (rows, columns)
        self.pin = None                                     # (rows, cols) held, or None (development only)
        self.mg = {}                                        # the mirror's gliding parameters (as on the board)
        self.mside = 0                                      # the mirror's side as loaded (a change glides it out and in)
        self.sw = None                                      # a swap under way: [side, step, the old program]
        self.st = 0                                         # frames until a loaded pair's ROW and LINE start

    def set_pin(self, v):
        """0x8000 | cols << 8 | rows (indices into ROWS / COLS): hold those programs (still gliding); 0: free. The same
        pin again reloads them (gliding out and in)."""
        new = (ROWS[v & 0xFF], COLS[(v >> 8) & 0x7F]) if v & 0x8000 and (v & 0xFF) < len(ROWS) and ((v >> 8) & 0x7F) < len(COLS) else None
        if new is not None and new == self.pin:                    # (the same pin again: glide out and load them afresh --
            self.redraw = self.redraw_c = True                      #  an edited .gpa, new walks; a pin elsewhere and straight
        self.pin = new                                              #  back within a frame would load nothing)

    def pick(self, n):
        """0 .. n - 1 from an xorshift32 (as gp_dir.c)"""
        x = self.rs
        x ^= (x << 13) & 0xFFFFFFFF
        x ^= x >> 17
        x ^= (x << 5) & 0xFFFFFFFF
        self.rs = x
        return x % n

    # ---- the geometry fields ----
    def f(self, r, name):
        reg, sh, wd, lo, hi, _ = FIELDS[name]
        v = (r.get(reg, 0) >> sh) & ((1 << wd) - 1)
        return v - (1 << wd) if lo < 0 and v >> (wd - 1) else v

    def targets(self, r):
        f = lambda n: self.f(r, n)
        mode, kind = f("dr_mode"), f("dr_kind")
        rows = ("rows_plain", "water", "floor", "tiles" if kind else "drum")[mode]
        if f("mirror"):
            cols = "mirror"
        else:
            cols = "cols_plain"
        return rows, cols

    def params(self, name, r, safe):
        f = lambda n: self.f(r, n)
        p = {}
        cam = f("dr_speed") * 32
        if safe:
            cam = max(-64, min(64, cam))
        cam *= C4                                                               # (rows / cells x 256 a frame: on screen as at 4 px)
        axis = f("dr_axis") * GH // 256
        if name == "vlens":                                                     # (the row program hands its line's light in m13;
            p[20] = 0 if self.rows == "radial" else 1                            #  radial keeps its own state there)
        if name == "water2":                                                    # (perspective water: its ripple and wiggle capped
            rp = f("dr_ripple")                                                   #  by the program; even 0 ripples, discernibly)
            ln = f("dr_ripple_len")
            p.update({0: axis, 2: (768, 1536, 2048, 3072)[rp] * C4 * H // 1080, 3: (20000, 14000, 10000, 7000)[ln],
                      5: 150 if f("dr_dark") else 200, 7: (24, 32, 40, 56)[rp] * W // 1920,
                      1: (80, 96, 110, 120)[rp], 4: (13333, 9333, 6667, 4667)[ln], 6: (50, 64, 80, 96)[ln] * GW // 480,
                      14: 900 if f("dr_side") else -900})              # (1, 4, 6, 14: the cross ripple, the fetch list)
        elif name == "floor":
            hz = f("dr_axis") * H // 256     # (its own: m7_horizon is feedback Mode 7's, top / bottom only)
            k = min(65535, (min(65535, 7500 << f("dr_depth")) * H // 1080 * H // 1080) * C4)   # (K: cells x lines, both the mode's)
            dm = max(H - hz, hz if f("dr_corridor") else 0)                   # (the nearest line's d)
            if safe:                                                          # (flash-safe mode only: unconstrained keeps
                k = min(65535, max(k, (GH * 8 // 9) * dm // FLOOR_MAG, dm * dm // (4 // C4 * FLOOR_MAG)))   #  the full depth range)
            p.update({0: hz, 1: k, 2: cam, 4: 150 * H // 1080, 5: 24 * H // 1080, 6: f("dr_corridor")})
        elif name in ("drum", "glass"):
            t = f("dr_travel")
            p.update({0: axis, 1: (135, 115, 95, 74)[f("dr_depth")] * GH // 270, 2: cam,
                      3: 0 if abs(t) <= 2 else (1 if t > 0 else -1) * ((abs(t) - 2) * 96 * GH // 270)})   # (3 (|t| - 2) / 8 rows a frame)
        elif name in ("vdrum", "vglass"):                                         # (drum's, in px: the same on-screen size)
            t = f("dr_travel")
            p.update({16: f("dr_axis") * W // 256, 17: (540, 460, 380, 296)[f("dr_depth")] * H // 1080, 18: cam * 4 // C4,
                      19: 0 if abs(t) <= 2 else (1 if t > 0 else -1) * ((abs(t) - 2) * 384 * W // 1920)})
            p[20 if name == "vdrum" else 21] = 0 if self.rows == "radial" else 1   # (the row program's light in m13, as
        elif name == "tiles":                                                     #  vlens's)
            p.update({0: (2, 3, 4, 4)[f("dr_depth")], 1: f("dr_side"), 2: cam})   # (1: plain / mirrored copies, latched by the program)
        elif name == "mirror":
            strip = 0 if safe else f("mirror_strip")
            S = (2048 if strip == 0 else strip * 16) * W // 1920              # (px sizes: the mode's)
            tilt = f("mirror_tilt") * 4 * (-1 if f("mirror_tilt_dir") else 1)
            p.update({16: f("mirror_axis") * 8 * W // 1920, 17: S, 18: f("mirror_phase") * S // 4, 19: tdiv(f("mirror_shift") * 16 * W, 1920),
                      20: tilt, 21: f("mirror_wave") * 16 * W // 1920, 22: 300, 23: (f("mirror_wave_freq") + 1) * 65536 // 4 // H,
                      24: f("mirror"), 25: min(f("mirror_phase_amp") * S // 8, 40 * (32 << f("mirror_phase_period")) // 63),
                      26: 65536 >> (f("mirror_phase_period") + 5),   # (25 capped: neighbouring lines part by at most ~4 px,
                      #  2 pi A / L <= 4 -- a short wave at full amplitude shreds the picture into rows)
                      27: f("mirror_phase_shape") * 16, 28: f("mirror_phase_scroll") * 64})   # (27 in 16ths: it glides)
        return p

    def beat_clock(self, beat, down=False, period=0):
        """P13: the beat's phase (low byte, 0 .. 255 a beat) and a pulse on each confident beat (high byte: full on
        a bar's downbeat, 3/4 on the others; the brain passes only steady, locked beats)"""
        self.bn += 1
        if beat:
            if not period and 7 <= self.bn <= 60:
                self.bint += ((self.bn << 8) - self.bint) >> 2
            self.bn = 0
            d = (((0 - self.bph) + 32768) & 0xFFFF) - 32768
            self.bph = (self.bph + (d >> 1)) & 0xFFFF
            self.benv = 255 if down else 192
        else:
            self.benv -= (self.benv >> 3) + (1 if self.benv else 0)
        if period:                                      # the tempo: the brain's interval from every beat (confident
            self.bint = period                          # beats alone leave gaps, which read as a slower tempo)
        self.bph = (self.bph + (65536 << 8) // self.bint) & 0xFFFF
        return (self.benv << 8) | (self.bph >> 8)

    def bar_clock(self, beat, down):
        """P9: the phase through the bar (0 .. 255 a bar, smooth: the beat's phase between beats), from the
        downbeats (bars held); without them it counts bars of the last length seen (4 at first)"""
        if down:
            if 2 <= self.bk + 1 <= 8:
                self.blen = self.bk + 1
            self.bk = 0
        elif beat:
            self.bk = self.bk + 1 if self.bk + 1 < self.blen else 0
        return ((self.bk << 16) + self.bph) // self.blen >> 8

    def tension(self, src):
        """P10: the level's short average against its long one (128 = steady; up in build-ups, down in breaks)"""
        lv = (src or {}).get(9, 0) << 8
        self.tS += (lv - self.tS) >> 4
        self.tL += (lv - self.tL) >> 9
        d = self.tS - self.tL
        t = (abs(d) << 7) // max(self.tL, 256)
        return max(0, min(255, 128 + t if d >= 0 else 128 - t))

    # ---- once a frame ----
    def frame(self, r, safe=False, beat=False, src=None, down=False, phrase=False, energy=255, quiet=False, period=0):
        t_rows, t_cols = self.pin or self.targets(r)
        want = {"rows": t_rows, "cols": t_cols}
        reload = not self.loaded
        was = {"rows": self.rows, "cols": self.cols}
        fresh = {"rows": reload, "cols": reload}                      # (a side whose program changed this frame)
        # the engine fetches rows only while the stored frames are written (feedback on, or reduced flash):
        # otherwise a row program's vertical motion cannot show (nod would sway sideways only)
        rows_ok = bool(self.f(r, "fb_enable")) or bool(safe)
        if self.loaded and self.cols == "mirror" and want["cols"] == "mirror" and self.f(r, "mirror") != self.mside:
            self.redraw_c = True                                        # (the mirror's side changed: glide it out and in)
        if (phrase and not self.pin and self.amt["rows"] == 256 and len(set(FAMILY[t_rows])) > 1
                and self.rows in FAMILY[t_rows] and self.pick(4) == 0):
            self.redraw = True                                          # (a phrase: now and then another of the family)
        if (phrase and not self.pin and self.amt["cols"] == 256 and len(set(FAMILY[t_cols])) > 1
                and self.cols in FAMILY[t_cols] and self.pick(4) == 0):
            self.redraw_c = True                                        # (the columns too, on their own draw)
        for side in ("rows", "cols"):
            cur = self.rows if side == "rows" else self.cols
            fam = [want[side]] if self.pin else FAMILY[want[side]]     # (a pin is that program exactly)
            other = self.cols if side == "rows" else self.rows
            if not self.pin:                                             # (silence: no music-only programs; only pairs
                ok = (lambda n: pair_ok(n, other)) if side == "rows" else (lambda n: pair_ok(other, n))   #  that can run)
                calm = (lambda n: n not in CALM_ONLY or energy < (CALM_KEEP if n == cur else CALM_E))
                fam = ([n for n in fam if not (quiet and n in MUSIC_ONLY) and calm(n) and ok(n)] or [n for n in fam if ok(n)]
                       or ["rows_plain" if side == "rows" else "cols_plain"])
            if side == "rows" and not rows_ok and not self.pin:
                fam = ["rows_plain"]                                   # (feedback off: the engine has no rows to fetch)
            if self.sw and self.sw[0] == side:
                continue                                                # (being swapped: at 0 until it is in)
            if cur not in fam or (self.redraw if side == "rows" else self.redraw_c):
                if self.amt[side] > 0:
                    self.amt[side] = max(0, self.amt[side] - GLIDE)     # glide out first
                elif self.sw or self.st:
                    pass                                                # (one swap, one load at a time)
                else:
                    name = fam[self.pick(len(fam))]
                    self.walk[side] = []
                    for n, lo, hi, step in WALKS[name]:                 # walked parameters: a random start
                        v = lo + self.pick(hi - lo + 1)
                        self.walk[side].append([n, v, v, lo, hi, step])
                    if side == "rows":
                        self.rows = name
                        self.redraw = False
                    else:
                        self.cols = name
                        self.redraw_c = False
                    fresh[side] = True
                    self.log(f"geometry: {self.rows} + {self.cols}")
            elif self.amt[side] < 256:
                self.amt[side] = min(256, self.amt[side] + GLIDE)       # glide in
        # the walks: random targets, step by step; busy music (kick / hats onsets) walks them faster, up to twice
        # the pace (an extra step whenever the onset density's accumulator overflows)
        kick, hats = (lambda w: (w >> 8, w & 255))(music_words(src)[1])
        # a chord change (harmonic change rising past HC_ON, at most one in 2 s): every walk heads somewhere new
        hc = (src or {}).get(28, 0)
        if self.hc_rest:
            self.hc_rest -= 1
        if hc > HC_ON and not self.hc_hi and not self.hc_rest:
            self.hc_rest = 60
            for side in ("rows", "cols"):
                for w in self.walk[side]:
                    if w[5]:
                        w[2] = w[3] + self.pick(w[4] - w[3] + 1)
        self.hc_hi = hc > HC_ON
        self.od += (max(kick, hats) - self.od) >> 4
        self.wacc += self.od
        reps = 1 + (self.wacc >> 8)
        self.wacc &= 255
        for _ in range(reps):
            for side in ("rows", "cols"):
                for w in self.walk[side]:
                    if w[5] == 0:
                        continue
                    if w[1] == w[2]:
                        w[2] = w[3] + self.pick(w[4] - w[3] + 1)
                    else:
                        w[1] += max(-w[5], min(w[5], w[2] - w[1]))
        p = {}
        for side in ("rows", "cols"):
            p.update({w[0]: w[1] for w in self.walk[side]})
        p.update(self.params(self.rows, r, safe))
        p.update(self.params(self.cols, r, safe))
        if self.cols == "mirror":                                       # the mirror's settings glide: 1/16 of the way a frame,
            if fresh["cols"]:                                           #  at least 1, so a drift step never jumps
                self.mside = p[24]
            else:
                p[24] = self.mside                                      # (the side held until it glides out)
            for k in MIRROR_GLIDE:
                d = p[k] - self.mg.get(k, 0)
                st = (abs(d) + 15) >> 4
                self.mg[k] = p[k] if fresh["cols"] else self.mg.get(k, 0) + (-st if d < 0 else st)
                p[k] = self.mg[k]
        p[13] = self.beat_clock(beat, down, period)
        p[10] = self.tension(src)
        p[9] = self.bar_clock(beat, down)
        p[12], p[11] = music_words(src)
        g8 = (lambda k: min(255, 2 * max(0, (src or {}).get(k, 0))))
        p[8] = (g8(26) << 8) | g8(21)                                  # P8: snare onsets (high) / timbre (low)
        # the energy axis (calm .. intense chapters) sets how far the effects go: 62 % calm,
        # 100 % intense, smoothed (~1 s) so a chapter change never steps the picture
        # (not the mirrored / projected programs: their amount blends each line with the plain one, which folds
        #  and stretches the picture -- at 62 % the floor's rows stand still and fold back, kaleido grows 5x tall.
        #  Their amount stays the glide's only.)
        self.esc += ((160 << 8) + energy * 96 - self.esc) >> 5
        er = 256 if self.rows in FULL_AMOUNT else self.esc >> 8
        ec = 256 if self.cols in FULL_AMOUNT else self.esc >> 8
        p[15], p[31] = ease(self.amt["rows"]) * er >> 8, ease(self.amt["cols"]) * ec >> 8
        if self.cols in ("vdrum", "vglass"):                            # (kaleido's vignette, carried through the rod)
            p[22] = p[5] * p[15] if self.rows == "kaleido" else 0
        p = {k: v & 0xFFFF for k, v in p.items()}
        if self.loaded and fresh["rows"] != fresh["cols"]:
            side = "rows" if fresh["rows"] else "cols"
            if self.amt["cols" if side == "rows" else "rows"] > 0 and fits_swap(was["rows"], was["cols"], self.rows, self.cols):
                self.sw = [side, 0, was[side]]                          # (the other side shows: swap, the engine running)
        if self.sw:
            p = self.swap_step(p)
        elif fresh["rows"] or fresh["cols"]:
            if SIZE[self.rows] + SIZE[self.cols] + 1 > 768:
                self.loaded = False                                     # (a pin switches its two sides one at a time: hex
                return                                                  #  with the old vglass would overflow the program
                                                                        #  memory; load once both are in)
            gp_load.load_pair(self.b, MODS[self.rows], MODS[self.cols], p)
            if self.rows != self.lrows:                                 # a new row program: table 255 is no program's
                gp_load.put(self.b, gp_load.A_TABLE + 255, 0)           #  mark (shuffle, tri, hex and drops keep state
            self.lrows = self.rows                                      #  there; the others' tables would pass for it)
            gp_load.put(self.b, gp_load.A_CTL, 1)
            self.st = START
            self.loaded = True
            self.sent = dict(p)
            return
        if self.st:
            self.st -= 1
            if not self.st:
                gp_load.start_pair(self.b, MODS[self.rows], MODS[self.cols])
        ch = {k: v for k, v in p.items() if self.sent.get(k) != v}
        if ch:
            gp_load.put_params(self.b, ch)
            self.sent.update(ch)

    def chain(self, side, h, first=None):
        """(first: called once FRAME is set) what each event runs on one side: h, its handlers (-1 none). A row program's are the entries; a column
        program's follow the row program's ENDs, or are the entries where that has no handler"""
        R, cb = MODS[self.rows], gp_load.END_AT - SIZE[self.cols]
        nxt = gp_load.handlers(MODS[self.cols], cb)
        for e in range(3):
            if e == 1 and first:
                first()
            if side == "rows":
                t = h[e] if h[e] >= 0 else nxt[e]
            elif R["entry"][e] >= 0:
                for i, (w, reg) in enumerate(zip(R["words"], R["region"])):
                    if w == gp_load.END and reg == e:
                        gp_load.put(self.b, i, gp_load.jump(h[e]))
                continue
            else:
                t = h[e]
            gp_load.put(self.b, gp_load.A_ENTRY + e, t if t >= 0 else gp_load.END_AT)

    def swap_step(self, p):
        """One step a frame of replacing one side's program while the other side's shows, the engine running: the
        stand-in (swap_rows / swap_cols) takes the changing side's place: the frame under way goes on with the old
        program's lines (the table word 0), the next is plain (P29 1) and the new one is written, then it runs (2); each
        switch at a frame's start. At last the events go to the new program directly. The amount stays 0 throughout.
        The old program's FRAME never runs under the stand-in, and the word is cleared only once FRAME is the stand-in's:
        the shuffles keep their mark in the same word (their FRAME would write it over the switch).
        -> the parameters that may be sent now"""
        side, k, old = self.sw
        rows = side == "rows"
        new = self.rows if rows else self.cols
        O, N, S = MODS[old], MODS[new], MODS["swap_rows" if rows else "swap_cols"]
        E = gp_load.END_AT
        obase, nbase = (0, 0) if rows else (E - len(O["words"]), E - len(N["words"]))
        cb = E - SIZE[self.cols]
        at = cb - len(S["words"]) if rows else SIZE[self.rows]            # (the stand-in's place: free before and after)
        lt = 254 if "vglass" in (self.cols, old) else 255                 # (the switch's table word: no program's there)
        nxt = gp_load.handlers(MODS[self.cols], cb) if rows else [-1] * 3
        if k == 0:
            gp_load.put_params(self.b, {29: 1, 30: lt | (256 if old in CL_WRITERS else 0) | (0 if rows and self.cols == "vlens" else 512)})
            gp_load.put_words(self.b, at, gp_load.place(S, at, nxt, *[[h if h >= 0 else n for h, n in zip(gp_load.handlers(M, m), nxt)]
                                                                    for M, m in ((O, obase), (N, nbase))]))   # (no handler: on to the next)
            self.chain(side, gp_load.handlers(S, at), lambda: gp_load.put(self.b, gp_load.A_TABLE + lt, 0))
        elif k == SWAP_LOAD:
            gp_load.put_words(self.b, nbase, gp_load.place(N, nbase, nxt if rows else None))
            gp_load.put_table(self.b, N["table"], lt)
            q = {**N["params"], **{n: v for n, v in p.items() if n in SWAP_KEEP[side]}}
            gp_load.put_params(self.b, q)
            self.sent.update(q)
            gp_load.put(self.b, gp_load.A_CTL, 1 | (2 if MODS[self.rows]["rows"] or MODS[self.cols]["rows"] else 0))
        elif k == SWAP_NEW:
            gp_load.put_params(self.b, {29: 2})
        elif k == SWAP_END:
            self.chain(side, gp_load.handlers(N, nbase))
            gp_load.put(self.b, gp_load.A_TABLE + 255, 0)                 # (no program's mark: as after a load)
            self.lrows = self.rows
        self.sw = [side, k + 1, old] if k < SWAP_END else None
        return {n: v for n, v in p.items() if n not in SWAP_KEEP[side]} if k < SWAP_LOAD else p

    def off(self):
        gp_load.put(self.b, gp_load.A_CTL, 0)
        self.loaded = False
        self.sw, self.st = None, 0
