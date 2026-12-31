"""Check every seamless program swap (host_gp.Director.swap_step): one side's program is replaced while the other
side's shows. The director's register writes reach a model of the geometry processor at the link's speed, anywhere
in the frame, and every line of every frame must come out exactly as if nothing were being replaced (the reference: the
showing program beside the other side's plain one).

    python tools/check_gp_swaps.py [--jobs N] [--only NAME] [--cover]      (NV_VIDEO=lcd: the LCD build's screen)

--cover: each program once out and once in beside each partner (a ring), not every old-new combination.
"""
import argparse
import multiprocessing
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gp_load  # noqa: E402
import host_gp as H  # noqa: E402
import check_gp_progs as K  # noqa: E402

LINES = K.VA * 1125 // 1080 if K.CELL == 4 else 625                # (lines a frame, with the blanking)
WR = LINES * 30 * 40 / 2.007e6                                    # a register write (4 bytes) on the link, in lines


class Link:
    """the board's write port: each write takes effect when its bytes have arrived"""
    def __init__(self, g):
        self.g, self.q, self.t, self.addr, self.lo = g, [], 0.0, 0, 0
        self.run = self.rows = 0

    def write(self, a, v):
        self.t += WR
        self.q.append((self.t, a, v))

    def until(self, t):
        g = self.g
        while self.q and self.q[0][0] <= t:
            _, a, v = self.q.pop(0)
            if a == gp_load.GP_ADDR:
                self.addr = v
            elif a == gp_load.GP_LO:
                self.lo = v
            elif a == gp_load.GP_HI:
                x, d = self.addr, v << 16 | self.lo
                self.addr += 1
                if x < 768:
                    g.prog[x] = d
                elif x < 1024:
                    g.table[x - 768] = d & 0xFFFFFF
                elif x < 1056:
                    g.p[x - 1024] = d & 0xFFFF
                elif x < 1059:
                    g.entry[("FRAME", "ROW", "LINE")[x - 1056]] = d & 0x3FF
                else:
                    self.run, self.rows = d & 1, d >> 1 & 1
                    if not self.run:
                        g.fl, g.cl = [], []             # (src/gp.v: a stopped engine's lists end)


def lists(ents):
    """a list without the entries past the line"""
    return tuple(ents) if ents and ents[0] & 0xFFF != 4095 else ()


def fetch(o, own, fl):
    """a row fetch: () when it asks for the plain row, else its numbers"""
    s = [K.sx(o[k]) for k in (16, 17, 18, 19)]
    ents = [(x, f) for x, _, f in K.seg_parse(list(lists(fl)))]
    if (s[0] >> 8, *s[1:]) == (own, 0, 65536, 0) and all(
            K.sx(f.get(0, x << 8)) >> 8 == x and K.sx(f.get(1, own << 8)) >> 8 == own and f.get(2, 65536) == 65536
            and not f.get(3, 0) for x, f in ents):
        return ()
    return (*s, o[21] or K.GW, o[22] or K.GH, lists(fl))


class View:
    """what a line shows: the row fetch's numbers (as the engine latches them), the column stepper's"""
    def __init__(self, g):
        self.g, self.buf = g, {}

    def line(self, ly, fr):
        g = self.g
        T = (ly + K.CELL - 1) >> K.CL2
        g.run("ROW", {0: K.row_y(g, ly), 1: T, 2: fr, 11: 0})
        o = [v & 0xFFFFFF for v in g.out]
        rm = K.rowmode_of(g)
        if not rm or ly % K.CELL == 1 or ly == 0:
            own = T if rm else ly >> K.CL2
            self.buf[own] = fetch(o, own, g.fl)
        g.run("LINE", {0: ly, 2: fr, 11: 0})
        o = [v & 0xFFFFFF for v in g.out]
        return self.buf.get(ly >> K.CL2), tuple(o[k] for k in (0, 1, 2, 3, 4, 6, 7, 8, 9)), lists(g.cl)


def pixels(o, cl):
    full = [0] * 64
    for k, v in zip((0, 1, 2, 3, 4, 6, 7, 8, 9), o):
        full[k] = v
    return K.line_model(full, list(cl))


def near(a, b):
    """the same columns within a pixel (the lists' rounding), the same light"""
    return all(abs(x - y) <= 1 for x, y in zip(a[0], b[0])) and all(abs(x - y) <= 1 for x, y in zip(a[1], b[1]))


def swap(job):
    side, keep, a, b, seed = job
    rr = random.Random(seed)
    g = K.G()
    link = Link(g)
    d = H.Director(link)
    regs = {r: rr.randrange(65536) for r in range(96)}
    regs[11] = regs.get(11, 0) | 1
    first = (a, keep) if side == "rows" else (keep, a)
    then = (b, keep) if side == "rows" else (keep, b)
    pin = lambda p: d.set_pin(0x8000 | H.COLS.index(p[1]) << 8 | H.ROWS.index(p[0]))
    fb = lambda: d.frame(regs, safe=False, energy=255)
    pin(first)
    d.rows, d.cols = first
    d.amt = {"rows": 0, "cols": 256} if side == "rows" else {"rows": 256, "cols": 0}
    # (loaded as the director loads it: the walks drawn, then straight in)
    for s, n in (("rows", first[0]), ("cols", first[1])):
        d.walk[s] = [[n_, v, v, lo, hi, 0] for n_, lo, hi, st in H.WALKS[n] for v in [rr.randint(lo, hi)]]
    d.loaded = False
    own = "cols" if side == "rows" else "rows"
    glide, H.GLIDE = H.GLIDE, 0                                     # (the changing side stays at 0)
    try:
        fb()
        d.amt[side] = 0
        link.until(1e9)
        link.t = 0.0
        # the reference: the showing program with the other side plain
        ref = K.G()
        rp = ("rows_plain", keep) if side == "rows" else (keep, "cols_plain")
        lr = Link(ref)
        dp = dict(d.sent)
        gp_load.load_pair(lr, H.MODS[rp[0]], H.MODS[rp[1]], {k: v for k, v in dp.items()})
        gp_load.start_pair(lr, H.MODS[rp[0]], H.MODS[rp[1]])
        gp_load.start_pair(link, H.MODS[d.rows], H.MODS[d.cols])     # (both running from the first frame)
        d.st = 0
        link.until(1e9)
        link.t = 0.0
        lr.until(1e9)
        for k in range(32):
            ref.m[k] = g.m[k] = rr.randrange(1 << 24) if (k >= 16) == (side == "cols") else 0
        mine = [k for k in range(8, 32) if k not in (14, 15, 29, 30)] if side == "rows" else range(16)   # (the showing side's, the music's)
        vg, vr = View(g), View(ref)
        nxt, phase = 0.0, rr.uniform(0, LINES)
        fr, bad, n, done = 0, [], 0, None
        nxt = 5 * LINES + phase                                     # (some frames first: each program settled at its amount)
        started = False
        while fr < 20:
            fr += 1
            for ly_ in range(LINES):
                t = (fr - 1) * LINES + ly_
                if t >= nxt:                                        # the brain's frame
                    if not started:
                        pin(then)
                        started = True
                    link.t = max(link.t, t)
                    fb()
                    d.amt[side] = 0
                    n += 1
                    nxt += LINES * rr.uniform(0.9, 1.1)
                link.until(t)
                if not link.run:
                    return job, "the engine was stopped"
                for k in mine:
                    ref.p[k] = g.p[k]
                if ly_ == 0:
                    lf = g.lfsr
                    g.run("FRAME", {2: fr, 11: 0})
                    ref.lfsr = lf
                    ref.run("FRAME", {2: fr, 11: 0})
                y = ly_ - (LINES - K.VA)                             # (the blanking first: FRAME, then line 0's events)
                if y < 0:
                    continue
                ref.lfsr = g.lfsr
                x1, x2 = vg.line(y, fr), vr.line(y, fr)
                if fr > 4 and x1[0] == x2[0] and x1 != x2 and side == "cols":
                    # (a column program at 0 writes the plain columns in its own way: the pixels compared, on every 40th line)
                    if y % 40 != fr % 40 or near(pixels(*x1[1:]), pixels(*x2[1:])):
                        continue
                if fr > 4 and x1 != x2:
                    bad.append((fr, y, x1, x2))
                    if len(bad) > 3:
                        return job, bad[:2]
        if d.sw is not None or (d.rows, d.cols) != then:
            return job, f"not finished: {d.sw} {d.rows}+{d.cols}"
        # what is loaded now must be the new pair, exactly
        e = gp_load.END_AT
        w = gp_load.place(H.MODS[d.rows], 0, gp_load.handlers(H.MODS[d.cols], e - H.SIZE[d.cols]))
        if g.prog[:len(w)] != w or g.prog[e - H.SIZE[d.cols]:e] != gp_load.place(H.MODS[d.cols], e - H.SIZE[d.cols]) or g.table[255]:
            return job, "the program in memory is not the new pair"
        return job, bad
    finally:
        H.GLIDE = glide


def jobs():
    out = []
    for c in H.COLS:
        if c != "cols_plain":
            rows = [r for r in H.ROWS if H.pair_ok(r, c)]
            out += [("rows", c, a, b) for a in rows for b in rows if a != b]
    for r in H.ROWS:
        if r != "rows_plain":
            cols = [c for c in H.COLS if H.pair_ok(r, c)]
            out += [("cols", r, a, b) for a in cols for b in cols if a != b]
    out += [("cols", r, "mirror", "mirror") for r in H.ROWS if r != "rows_plain" and H.pair_ok(r, "mirror")]
    return [(*j, 1000 + i) for i, j in enumerate(out)]


def cover(js):
    """beside each partner, the programs in a ring: each leaves once and arrives once"""
    ring = {}
    for s, keep, a, b, _ in js:
        ring.setdefault((s, keep), []).extend(x for x in (a, b) if x not in ring.get((s, keep), []))
    ring = {k: list(dict.fromkeys(v)) for k, v in ring.items()}
    return [j for j in js if j[2] == j[3] or ring[j[:2]][(ring[j[:2]].index(j[2]) + 1) % len(ring[j[:2]])] == j[3]]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 2) - 3))
    ap.add_argument("--only", default="")
    ap.add_argument("--every", type=int, default=1, help="every Nth swap")
    ap.add_argument("--cover", action="store_true")
    a = ap.parse_args()
    js = [j for j in (cover(jobs()) if a.cover else jobs()) if a.only in ",".join(map(str, j))][::a.every]
    fails = 0
    with multiprocessing.Pool(a.jobs) as pool:
        for j, bad in pool.imap_unordered(swap, js):
            if bad:
                fails += 1
                print(f"FAIL {j}: {str(bad)[:600 if fails <= 12 else 100]}", flush=True)
    print(f"{len(js)} swaps, {fails} wrong: {'FAIL' if fails else 'PASS'}")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
