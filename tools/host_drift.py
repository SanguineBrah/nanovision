"""Drift in Python: the reference model of the brain's drift (firmware/bl616_brain/brain.c), on the table in
tools/drift_table.py (which tools/gen_brain_tables.py also writes into the BL616 brain's brain_tables.h).

Four walkers each pick a setting in an enabled group, choose a random
target in its range and step towards it (one step per walker every 2^(7 - speed) frames); a jump
every jumps x 64 frames changes a discrete setting (rule, blend mode, palette frequency, field
switches, glitch switches, modulation source, picture channel). Music link (drift's music
option): a jump on every section change (status 0x9C [11:8] counts them; when the caller sets
.sections), one speed step faster while the music is loud (energy >= 128; caller sets .loud).

Development only: run on its own, it drives the board over a serial link.

    python tools/host_drift.py [--minutes 0 (= until Ctrl+C)] [--fps 30] [--seed N]
"""
import argparse
import os
import random
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import drift_table  # noqa: E402

R_DRIFT = 61
R_CAF, R_CAG = 86, 87
R_FORM, R_ATTR_M = 89, 85                     # [1:0] attractor family; [4] its bit 2
ATTR_A = 56                                   # drift table: attr_a .. attr_d are 56 .. 59 (tools/drift_table.py)
# Curated "generations" rules (cyclic_ca.v family 1), picked from a scan of 1600 random rules on a
# software model for activity + spatial structure, then by eye: (shape, radius, states, birth lo,
# birth hi, survival lo, survival hi); survival 63..0 = never (Brian's-Brain-like sparks).
GEN_RULES = [(3, 3, 3, 1, 2, 11, 29), (1, 2, 2, 9, 16, 15, 23), (0, 1, 3, 2, 3, 2, 3), (3, 3, 3, 11, 14, 10, 18),
             (3, 3, 2, 2, 4, 63, 0), (0, 3, 3, 11, 17, 7, 17), (3, 3, 3, 13, 20, 11, 21), (1, 2, 2, 10, 18, 9, 19),
             (0, 3, 5, 7, 10, 2, 8), (3, 2, 3, 8, 13, 7, 14), (1, 1, 5, 2, 4, 2, 2), (1, 3, 2, 19, 33, 13, 34),
             (0, 3, 2, 4, 11, 0, 12), (1, 2, 8, 4, 10, 2, 7), (3, 2, 2, 5, 11, 1, 8), (1, 3, 2, 2, 13, 12, 12)]


def parse_drift():
    """The drift table (tools/drift_table.py) as the brains use it: entries as dicts, rules, sources."""
    keys = ("z", "grp", "sgn", "reg", "sh", "wd", "step", "lo", "hi")
    return [dict(zip(keys, e)) for e in drift_table.ENTRIES], list(drift_table.RULES), list(drift_table.MSRC)


def mreg(i):
    return 0x20 + i if i < 5 else 0x23 + i if i < 11 else 55 + i if i < 13 else 62 + i


# the mix blend (fb_mode 0) with a short decay is mostly flat (decay 160..179: flat about a fifth of the
# time): while mix is on, fb_decay (entry 7) is kept at MIX_DECAY or more -- a lower target moves up
# by MIX_LIFT, and a low decay gets a goal. (No random draws: the two brains stay in step.)
DECAY_ENT, MIX_DECAY, MIX_LIFT = 7, 180, 70

BEAT_WAIT = 30                                        # frames a jump may wait for its beat (1 s)
# bars and phrases (the beat tracker's bar model): while the bar model holds (caller's .bar_ok), a jump
# from a section change waits for the next downbeat (at most BAR_WAIT frames), a timer jump for the next
# phrase start (every 4 bars; at most PHRASE_WAIT) -- then the next beat at the latest
BAR_WAIT, PHRASE_WAIT = 150, 450

MOTION_ROUTES = (40, 41, 42, 43, 44, 45)        # routes of fb_zoom, fb_rot, fb_tx, fb_ty, fb_cx, fb_cy
FAST_ENV = (9, 10, 11, 12, 13, 20, 25, 26, 27)   # level, bass, mid, treble, beat level, level / 2, kick / snare / hats onsets


class HostDrift:
    def __init__(self, board, cfg, rng):
        self.b, self.cfg, self.rng = board, cfg, rng
        self.table, self.rules, self.msrc = parse_drift()
        self.walkers = [None] * 4          # (index, target)
        self.goals = {}                    # index -> target: the curator's return (walked before random targets)
        self.attr = None                   # attractor library: parameter sets that draw well (set by the caller)
        self.attr_picks = 0                # walks that took a library set (diagnostics)
        self.ext_src = False               # the brain has the spectral sources 21..28
        self.osc_src = True                # drift may route to the coupled oscillators 29..31
        self.ca = None                     # discovered CA rules: a library (set by the caller)
        self.ca_picks = 0
        self.ca_mode = 0                   # experiment: 1 table rules only, 2 library only
        self.gen_ok = False                # the bitstream has the generations family (set by the caller)
        self.nov = None                    # novelty: picks among candidate jumps (set by the caller)
        self.energy = None                 # energy: biases walker targets (set by the caller)
        self.jscale, self.spd_slow, self.jskip = 1, 0, 0   # (energy: only every jscale-th timer jump; walkers 2^spd_slow slower)
        self.fcnt = self.jcnt = 0
        self.sections, self.loud = None, False             # music link (set by the caller each frame)
        # beat sync: drift's own jumps (timer, section change) wait for the next beat while
        # the caller says a beat is locked (beat_ok), at most BEAT_WAIT frames; the curator's rescue jumps
        # stay immediate
        self.beat_ok = self.beat_now = False
        self.bar_ok = self.down_now = self.phrase_now = False   # bars and phrases (set by the caller each frame)
        self.jsec = self.jtim = self.jwait = 0               # pending jumps: from section changes, from the timer
        self.jstats = [0, 0, 0, 0]                           # jumps: on a downbeat, on a phrase start, on a beat, other
        self.last_sections = None

    @property
    def groups(self):
        c = self.cfg
        return [(c >> 1) & 1, (c >> 2) & 1, (c >> 3) & 1, (c >> 4) & 1, (c >> 5) & 1, (c >> 11) & 1]

    def field(self, cur, e):
        raw = (cur >> e["sh"]) & ((1 << e["wd"]) - 1)
        return raw - (1 << e["wd"]) if e["sgn"] and (raw >> (e["wd"] - 1)) & 1 else raw   # (signed: any width)

    def tick(self):
        """One frame."""
        c = self.cfg
        speed, jumps = (c >> 8) & 7, (c >> 12) & 15
        music = bool(c & 0x80)
        if music and self.loud and speed != 7:
            speed += 1                                      # twice the speed when loud
        period = 1 << (7 - speed + self.spd_slow)
        if music and self.sections is not None and self.last_sections is not None and self.sections != self.last_sections:
            if self.jsec + self.jtim < 2:
                self.jsec += 1                              # a jump on every section change
        self.last_sections = self.sections
        self.jcnt = (self.jcnt + 1) & 1023                   # (10 bits, counting while jumps are off too)
        if jumps and self.jcnt >= jumps * 64:
            self.jcnt = 0
            self.jskip += 1
            if self.jskip >= self.jscale:
                self.jskip = 0
                if self.jsec + self.jtim < 2:
                    self.jtim += 1
        if self.jsec or self.jtim:
            if self.bar_ok:                                 # a section's jump on a downbeat, a timer's on a phrase start
                lim = BAR_WAIT if self.jsec else PHRASE_WAIT
                ok = self.down_now if self.jsec else self.phrase_now
                fire = ok or (self.jwait >= lim and self.beat_now) or self.jwait >= lim + BEAT_WAIT
            else:                                           # on the beat (or at once without one)
                fire = self.beat_now or not self.beat_ok or self.jwait >= BEAT_WAIT
            if fire:
                k = 1 if self.phrase_now else 0 if self.down_now else 2 if self.beat_now else 3
                self.jstats[k] += 1
                if self.jsec:
                    self.jsec -= 1
                else:
                    self.jtim -= 1
                self.jwait = 0
                self.jump()
            else:
                self.jwait += 1
        self.fcnt += 1
        if self.fcnt >= period:
            self.fcnt = 0
            for w in range(4):
                self.walk(w)

    def walk(self, w):
        g = self.groups
        held = getattr(self.b, "held", {})                 # registers set by hand (the panel): not walked
        mix = not (self.b.read(0x0B) >> 1) & 7
        if self.walkers[w] is None:
            dv = self.b.read(13) & 0xFF
            if mix and dv < MIX_DECAY and DECAY_ENT not in self.goals and not any(x and x[0] == DECAY_ENT for x in self.walkers):
                self.goals[DECAY_ENT] = dv + MIX_LIFT
            for cand in sorted(self.goals):                 # the curator's goals first, in index order
                if g[self.table[cand]["grp"]] and not any(x and x[0] == cand for x in self.walkers)                         and self.table[cand]["reg"] not in held:
                    self.walkers[w] = (cand, self.goals.pop(cand))
                    return
            cand = self.rng.randrange(len(self.table))
            e = self.table[cand]
            if not g[e["grp"]] or any(x and x[0] == cand for x in self.walkers) or e["reg"] in held:
                return
            lib = self.attr.pick(self.b.read(R_FORM), self.b.read(R_ATTR_M) & 0x10) if self.attr and ATTR_A <= cand <= ATTR_A + 3 else None
            if lib and self.rng.randrange(4):
                # an attractor parameter: mostly a whole set that draws well (the search's library,
                # for the current family); the other three parameters become goals, walked next
                p = lib[self.rng.randrange(len(lib))]
                self.attr_picks += 1
                for j in range(4):
                    if ATTR_A + j != cand:
                        self.goals[ATTR_A + j] = p[1 + j]
                self.walkers[w] = (cand, p[1 + cand - ATTR_A])
                return
            tgt = self.rng.randint(e["lo"], e["hi"])
            if self.energy:
                tgt = self.energy.bias(cand, e, tgt)
            self.walkers[w] = (cand, tgt)
            return
        cand, tgt = self.walkers[w]
        if mix and cand == DECAY_ENT and tgt < MIX_DECAY:
            tgt += MIX_LIFT
            self.walkers[w] = (cand, tgt)
        e = self.table[cand]
        cur = self.b.read(e["reg"])
        val = self.field(cur, e)
        if val == tgt or not g[e["grp"]] or (e["z"] and val == 0 and tgt < 0) or e["reg"] in held:
            self.walkers[w] = None
            return
        st = e["step"]
        nv = val + st if tgt - val > st else val - st if tgt - val < -st else tgt
        if e["z"] and nv < 0:
            nv = 0
        mask = (1 << e["wd"]) - 1
        self.b.write(e["reg"], (cur & ~(mask << e["sh"]) & 0xFFFF) | ((nv & mask) << e["sh"]))

    def jump(self, jk=None):
        if jk is None and self.nov:
            self.nov.jump(self._jump)
        else:
            self._jump(jk)

    def _jump(self, jk=None):
        g = self.groups
        if jk is None:
            jk = self.rng.randrange(8)
        jv = self.rng.getrandbits(16)
        bit = lambda lo, n=1: (jv >> lo) & ((1 << n) - 1)
        grp = {0: 4, 1: 5, 6: 5, 4: 2, 7: 2, 2: 1, 3: 0}.get(jk, 3)
        if not g[grp]:
            return
        if jk == 0:                                        # a rule: cyclic or generations
            lib = self.ca.lib if self.ca and self.ca_mode != 1 else []
            if lib and (self.ca_mode == 2 or self.rng.randrange(4) == 0):    # a quarter of the time a discovered rule (they run flat about twice as often as the table's)
                fam, shape, radius, states, thr, bhi, slo, shi = lib[self.rng.randrange(len(lib))][1:]
                self.ca_picks += 1
                if fam == 0:
                    self.b.write(R_CAF, self.b.read(R_CAF) & ~0x40 & 0xFFFF)
                else:
                    self.b.write(R_CAF, 0x40 | bhi)
                    self.b.write(R_CAG, (shi << 8) | slo)
                cur = self.b.read(58)
                self.b.write(58, (cur & 0xFFF0) | (shape << 2) | radius)
                self.b.write(0x02, states)
                self.b.write(0x03, thr)
                return
            k = self.rng.randrange(len(self.rules) + (len(GEN_RULES) if self.gen_ok else 0))
            if k < len(self.rules):
                shape, radius, states, thr = self.rules[k]
                self.b.write(R_CAF, self.b.read(R_CAF) & ~0x40 & 0xFFFF)
            else:
                shape, radius, states, thr, bhi, slo, shi = GEN_RULES[k - len(self.rules)]
                self.b.write(R_CAF, 0x40 | bhi)
                self.b.write(R_CAG, (shi << 8) | slo)
            cur = self.b.read(58)
            self.b.write(58, (cur & 0xFFF0) | (shape << 2) | radius)
            self.b.write(0x02, states)
            self.b.write(0x03, thr)
            return
        reg = {1: 83 if bit(15) else 69, 2: 0x0B, 3: 0x13, 4: 52, 6: 84 if bit(15) else 71, 7: 64}.get(jk)
        if reg is None:                                    # modulation source
            i = bit(0, 4)
            reg = mreg(i - 8 if i > 14 else i)
        cur = self.b.read(reg)
        if jk == 1:
            if bit(15):
                new = (cur & 0x3CFF) | (bit(8, 2) << 14) | (bit(6, 2) << 8) if bit(12) else cur ^ (1 << (10 + bit(2, 2)))
            else:
                new = (cur & 0xFCFF) | (bit(4, 2) << 8) if bit(12) else cur ^ (1 << (15 if bit(2, 2) == 2 else 12 + bit(2, 2)))   # (no timing glitch)
        elif jk == 2:
            m = bit(0, 2)                                    # modes 0 1 4 5 (no add-wrap / xor)
            new = (cur & 0xFFF0) | ((m + 2 if m >= 2 else m) << 1) | (1 if bit(5, 3) else 0)
        elif jk == 6:
            if bit(15):
                x = ((bit(8, 6) << 2) | bit(0, 2)) if bit(14) else 0
                c3, px = bit(0, 3), bit(3, 3)
                if px > 4:
                    px -= 4                                  # (pixel blocks 32 px at most: wider ones look like broken lines)
                new = (x << 8) | (bit(6, 2) << 6) | (px << 3) | (0 if c3 > 5 else c3)
            else:
                d, a = bit(3, 3), bit(0, 3)
                new = (cur & 0xFF00) | (bit(6, 2) << 6) | ((0 if d > 5 else d) << 3) | (0 if a > 4 else a)
        elif jk == 7:
            new = cur ^ 0x0004 if bit(8) else (cur & 0xFFFC) | bit(9, 2)
        elif jk == 3:
            f = bit(0, 2) or 1
            sh = {0: 0, 1: 4}.get(bit(4, 2), 8)
            new = (cur & ~(0xF << sh) & 0xFFFF) | (f << sh)
        elif jk == 4:
            if bit(11):
                s = bit(12, 2)
                new = (cur & 0xFCFF) | ((0 if s == 3 else s) << 8)
            else:
                k = bit(8, 3)
                new = cur ^ (1 << (0 if k == 3 else k))
        else:
            i = bit(8, 4)
            if self.ext_src and bit(12):                  # half the time one of the spectral sources
                new = (cur & 0xFFE0) | (21 + bit(4, 3))
            elif self.osc_src and bit(13) and bit(14):    # a quarter of the rest: a coupled oscillator
                new = (cur & 0xFFE0) | (29 + bit(4, 2) % 3)
            else:
                new = (cur & 0xFFE0) | self.msrc[min(i - 8 if i > 14 else i, len(self.msrc) - 1)]
            # motion (zoom, rotation, shift, centre) follows the beat phase, not a level envelope: an envelope
            # lags the sound and drifts off the beat (a mirror panning with the treble misses beats); the phase
            # comes early by the beat lead
            if reg in MOTION_ROUTES and (new & 0x1F) in FAST_ENV:
                new = (new & 0xFFE0) | (16 + bit(15))
        self.b.write(reg, new & 0xFFFF)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--minutes", type=float, default=0)
    ap.add_argument("--fps", type=float, default=30)
    ap.add_argument("--seed", type=int)
    a = ap.parse_args()
    import ctl  # (the board: development only)
    b = ctl.Board()
    cfg = b.read(R_DRIFT)
    run_cfg = cfg | 0x003E | 0x0800                         # all groups incl. glitch
    b.write(R_DRIFT, run_cfg & ~0x0041 & 0xFFFF)            # FPGA drift off (and not when standalone)
    d = HostDrift(b, run_cfg, random.Random(a.seed))
    print(f"host drift: speed {(run_cfg >> 8) & 7}, jump every {((run_cfg >> 12) & 15) * 64} frames, "
          f"{len(d.table)} settings, {len(d.rules)} rules", flush=True)
    t0 = nxt = time.time()
    frames = 0
    try:
        while not a.minutes or time.time() - t0 < a.minutes * 60:
            d.tick()
            frames += 1
            nxt += 1 / a.fps
            if time.time() - nxt > 0.5:                     # fell behind (serial latency): don't catch up
                nxt = time.time()
            time.sleep(max(0.0, nxt - time.time()))
            if frames % (int(a.fps) * 60) == 0:
                lag = time.time() - nxt
                print(time.strftime("%H:%M:%S"), f"{frames} frames, lag {lag * 1000:.0f} ms", flush=True)
    except KeyboardInterrupt:
        pass
    finally:
        b.write(R_DRIFT, cfg)                               # FPGA drift as it was
        print("FPGA drift restored", flush=True)


if __name__ == "__main__":
    main()
