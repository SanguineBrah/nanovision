"""Every row program x column program (gp/*.gpa) composed and run on the model (tools/gp_asm.py) over whole
frames on the real screen: the clock budget (ROW + LINE in one line, before the outputs are taken), the
hardware's ranges (row steps, start points within the fetch's pre-wrap), the size, and that amount 0 is the
identity (plain rows, light 1, every column x -> x) -- so glides in and out are seamless.

    python tools/check_gp_progs.py [--frames 3] [--all] [-v]
    (NV_VIDEO=lcd in the environment: the LCD build's 800 x 480)

Pairs that passed are remembered (.cache/gp_check_cache.json, by the hash of both programs, the snippets and the
checker): only changed pairs are checked again, on all cores (a full check ~1.5 min, one changed program a few s).
"""
import argparse
import glob
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gp_asm  # noqa: E402
import gp_load  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HA, VA = gp_asm.SYMS["W"], gp_asm.SYMS["H"]               # (the mode: NV_VIDEO=lcd for 800 x 480)
HT = 3960 if HA == 800 else 2200                           # (the line: the LCD composes over the whole frame)
CELL, CL2 = gp_asm.SYMS["CELL"], gp_asm.SYMS["CL2"]        # (pixels a cell: 4 on HDMI, 2 on the LCD)
GW, GH = gp_asm.SYMS["GW"], gp_asm.SYMS["GH"]
XL, XS = max(HA + 16, HT - 264), HT - 3        # (as src/geng.v: 1936 on HDMI, 3696 on the LCD)
BUDGET = XL - 40                                   # (the line's outputs are taken at XL; a margin)
FRAME_BUDGET = 20 * HT                             # FRAME runs at line V_ACTIVE + 2, ROW 0 is queued behind it a line
                                                   # later and line 0 shows ~40 lines on: half of that slack
M32 = (1 << 32) - 1


MULTI = (15, 16, 18)                               # (MUL, DIV, TBL: their own states, then a fetch; shifts: one clock)


def falls(w, a):
    """the next instruction runs straight from the prefetch (3 clocks): not MUL / DIV / TBL, not a jump, CALL or RET,
    and not a branch to the next word (taken it fetches; the trace cannot tell it from not taken)"""
    op = w >> 27
    return op not in MULTI and op not in (27, 29, 30) and not (op in (23, 24, 25, 26) and (w & 1023) == a + 1)


def clocks(w):
    """src/gp.v: 4 clocks an instruction (EXEC issues the next fetch) -- 3 when the next one follows it (DEC
    prefetches pc + 1), less one in G.run"""
    op, sh = w >> 27, w & 31
    if op == 15:
        return 4 + 24 + 3 + sh + 1
    if op == 16:
        return 4 + sh + 2 + 24 + 1                  # (sh shifts, the hand-over to the check, the check, 24 steps, the result)
    if op == 18:
        return 5                                    # (TBL: the next one kept across it)
    return 4


class G(gp_asm.GP):
    strict = True                                   # (a program cut short by the instruction limit: an error)
    def run(self, ev, ins):
        trace = []
        orig = self.prog

        class P(list):
            def __getitem__(s, i):
                trace.append(i)
                return list.__getitem__(s, i)
        self.prog = P(orig)
        n = super().run(ev, ins)
        self.prog = orig
        if n >= self.MAX_STEPS and self.strict:
            raise RuntimeError(f"{ev}: ran into the 8191-instruction limit (src/gp.v ends it there) -- cut short")
        self.clk = (sum(clocks(orig[i]) for i in trace) + self.mul_steps   # (MUL: |B|'s bits, not 24)
                    - sum(1 for a, b in zip(trace, trace[1:]) if b == a + 1 and falls(orig[a], a)))
        return n


def sx(v, b=24):
    v &= (1 << b) - 1
    return v - (1 << b) if v >> (b - 1) else v


def s32(v):
    v &= M32
    return v - (1 << 32) if v >> 31 else v


SEG_GAP = 3   # (a list entry is parsed after the one before it is applied: its fields + 3 px apart -- geng.v)


def seg_parse(cl):
    """the column list -> [(x, flags, {field: value})], or raises ValueError (a truncated entry)"""
    out, i = [], 0
    while i < len(cl):
        h = cl[i]
        x, fl = h & 0xFFF, (h >> 12) & 127
        f = {}
        i += 1
        for b in range(6):
            if fl >> b & 1:
                if i >= len(cl):
                    raise ValueError("a truncated entry")
                f[b] = cl[i]
                i += 1
        out.append((x, fl, f))
    return out


def seg_problems(cl):
    """what the hardware can't do with this list (x order, spacing): [] if none"""
    try:
        ents = seg_parse(cl)
    except ValueError as e:
        return [str(e)]
    bad, last = [], None
    for x, fl, f in ents:
        if x < 2 and (x != 0 or last is not None):
            bad.append(f"x {x} < 2 (0 only first)")
        if last is not None and x - last < len(f) + SEG_GAP:
            bad.append(f"x {x} too close to {last} ({len(f)} fields: >= {len(f) + SEG_GAP} px)")
        last = x
    return bad


def fl_problems(fl, o):
    """what the row fetch can't do with this fetch list (x order; a reloaded (u, v) outside the wrap range)"""
    try:
        ents = seg_parse(fl)
    except ValueError as e:
        return [str(e)]
    mu, mv = o[20] & 1, (o[20] >> 1) & 1
    cw = o[21] if 0 < o[21] <= GW else GW
    ch = o[22] if 0 < o[22] <= GH else GH
    bad, last = [], 0
    for x, fl_, f in ents:
        if x <= last:
            bad.append(f"fetch x {x} not after {last}")
        last = x
        if 0 in f and not 0 <= sx(f[0]) < (2 if mu else 1) * cw * 256:
            bad.append(f"fetch u {sx(f[0]) / 256:.1f} outside the wrap range")
        if 1 in f and not 0 <= sx(f[1]) < (2 if mv else 1) * ch * 256:
            bad.append(f"fetch v {sx(f[1]) / 256:.1f} outside the wrap range")
    return bad


def line_model(o, cl):
    """(column, light) for every pixel of a line from the latched outputs and its column list (geng.v's stepper)"""
    w, dacc, ddu = s32(sx(o[0]) << 8), s32(sx(o[1]) << 8), sx(o[2])
    fold, per = o[4] & 3, o[3] & 0xFFF
    r = 0 if fold == 0 or per == 0 else (2 * per << 16) if fold == 2 else (per << 16)
    sa, dsa, dds = s32((o[7] & 0xFFFF) << 16), s32(sx(o[8]) << 8), sx(o[9])
    oa = doa = ddo = ov = 0                          # (the segments' light, in force while ov)

    def wrap(v, d):
        a = s32(v + d)
        if r == 0:
            return a
        if a < 0:
            return s32(a + r)
        return s32(a - r) if s32(a - r) >= 0 else a
    for _ in range(XS - 1 - XL):
        w = wrap(w, 0)
    shf = sx(o[6] >> 8, 16)
    ents = seg_parse(cl)
    k = 0
    out, lights = [], []
    if ents and ents[0][0] == 0:                      # (x 0: in force from the first pixel)
        fl, f = ents[0][1], ents[0][2]
        k = 1
        w = s32(sx(f[0]) << 8) if 0 in f else w
        dacc = s32(sx(f[1]) << 8) if 1 in f else dacc
        ddu = sx(f[2]) if 2 in f else ddu
        oa = s32((f[3] & 0xFFFF) << 16) if 3 in f else oa
        doa = s32(sx(f[4]) << 8) if 4 in f else doa
        ddo = sx(f[5]) if 5 in f else ddo
        ov = 0 if fl & 64 else 1 if fl & 56 else ov
    for p in range(HA):
        wi = sx(w >> 16, 16)
        c1 = sx(2 * per - 1 - wi, 16) if (fold == 2 and wi >= per) else wi
        c2 = sx(c1 + shf, 16)
        c2b = -1 - c2 if c2 < 0 else 2 * HA - 1 - c2 if c2 >= HA else c2
        out.append((0 if c2 < 0 else HA - 1) if (c2b < 0 or c2b >= HA) else c2b)
        ls = oa if ov else sa
        lights.append(0 if ls < 0 else 511 if (ls >> 16) > 511 else (ls >> 16) & 511)
        f, fl = {}, 0
        if k < len(ents) and p + 1 == ents[k][0]:
            fl, f = ents[k][1], ents[k][2]
            k += 1
        w = s32(sx(f[0]) << 8) if 0 in f else wrap(w, s32(dacc) >> 8)
        dacc = s32(sx(f[1]) << 8) if 1 in f else s32(dacc + ddu)
        if 2 in f:
            ddu = sx(f[2])
        sa = s32(sa + (s32(dsa) >> 8))
        dsa = s32(dsa + dds)
        oa = s32((f[3] & 0xFFFF) << 16) if 3 in f else s32(oa + (s32(doa) >> 8))
        doa = s32(sx(f[4]) << 8) if 4 in f else s32(doa + ddo)
        if 5 in f:
            ddo = sx(f[5])
        if fl & 64:
            ov = 0
        elif fl & 56:
            ov = 1
    return out, lights


def cols(o, cl=()):
    """the column for every pixel of a line (geng.v's stepper)"""
    return line_model(o, list(cl))[0]


def row_y(g, ly):
    """IN Y in the ROW event for line ly: 2 x 2 cells, a line-mode program fetches once a grid row too (geng.v)
    and sees Y + 1 (line 0 as 0): a fetch line (2T - 1) the row's first line, the other its second"""
    return ly + 1 if CELL == 2 and not (g.out[20] >> 2) & 1 and ly else ly


def rowmode_of(g):
    """the fetch once a grid row: FETCH bit 2, or any program with 2 x 2 cells (geng.v)"""
    return CELL == 2 or (g.out[20] >> 2) & 1


def check(paths, amount, frames, safe=0, pset=None, mem_seed=None):
    words, ent, params, table, rows = gp_load.build(paths)
    g = G()
    if mem_seed is not None:                         # (the memory slots as a program before may have left them)
        import random
        rr = random.Random(mem_seed)
        for k in range(len(g.m)):
            g.m[k] = rr.choice([rr.randrange(-(1 << 23), 1 << 23), rr.randrange(-4096, 4096), 0x7FFFFF, -0x800000])
        for k in range(255):                         # (and the table as another row program left it; the director clears
            g.table[k] = rr.randrange(1 << 16)       #  255, the mark, whenever the row program changes)
        g.table[255] = 0
    g.prog[:len(words)] = words
    for i, v in table.items():
        g.table[i] = v
    for n, v in params.items():
        g.p[n] = v
    for n, v in (pset or {}).items():
        g.p[n] = v
    g.p[15] = g.p[31] = amount
    g.entry = {"FRAME": ent["frame"], "ROW": ent["row"], "LINE": ent["line"]}
    worst, bad, ident, worst_f = 0, [], True, 0
    for fr in range(1, frames + 1):
        g.run("FRAME", {2: fr, 11: safe})
        worst_f = max(worst_f, g.clk)
        for y in range(VA):
            # ROW and LINE for line y + 1 (prepared during line y): IN Y = the line, IN ROW = (line + 3) / 4
            ly = y + 1 if y + 1 < VA else 0
            T = (ly + CELL - 1) >> CL2
            g.run("ROW", {0: row_y(g, ly), 1: T, 2: fr, 11: safe})
            c = g.clk
            o = [v & 0xFFFFFF for v in g.out]
            rowmode = rowmode_of(g)
            if not rowmode or ly % CELL == 1 or ly == 0:    # (a fetch: line mode every line, row mode once a row)
                v0, u0, du, dv = sx(o[16]) / 256, sx(o[17]) / 256, sx(o[18]) / 65536, sx(o[19]) / 65536
                if abs(du) >= GW or abs(dv) >= GH or abs(u0) > 60 * GW or abs(v0) > 60 * GH:
                    bad.append(("row", ly, round(v0, 1), round(u0, 1), round(du, 3), round(dv, 3)))
                if g.fl:
                    for e in fl_problems(g.fl, o)[:1]:
                        bad.append(("fetch list", ly, e))
                own = T if rowmode else ly >> CL2
                if amount == 0 and rows and own < GH and ((sx(o[16]) >> 8) != own or sx(o[17]) != 0 or sx(o[18]) != 65536 or sx(o[19]) != 0
                                             or o[21] not in (0, GW) or o[22] not in (0, GH)):   # (its own row -- one on screen: 2 x 2's last
                                                                                                  #  fetch line asks for row GH; no chamber)
                    ident = False
            g.run("LINE", {0: ly, 2: fr, 11: safe})
            worst = max(worst, g.clk + c)
            if g.cl:
                for e in seg_problems(g.cl)[:1]:
                    bad.append(("list", ly, e))
            if amount == 0 and fr == frames and y % 97 == 0:
                o = [v & 0xFFFFFF for v in g.out]
                cs, ls = line_model(o, g.cl)
                if cs != list(range(HA)) or any(v != 256 for v in ls):
                    ident = False
    return len(words), worst, bad, ident, worst_f


SWEEP = {n: tuple(r * VA // 1080 for r in (296, 380, 460, 540)) for n in ("vdrum", "vglass")}   # column programs placed by hand at every
#  position where one of their list entries comes near a screen edge (m16 the centre x 256, m31 the radius: the
#  drum family's slots) -- a list too crowded to read stalls and the light is never handed back (a flash)


STRESS = {"ball": 600, "drops": 900,     # row programs whose busy state takes many frames to reach (the ball's bounces,
          "shuffle": 150, "tri": 150, "hex": 150}   #  the window filling with drops, the shuffles' every slide kind): that many
#  frames of music (120 BPM: a beat every 5 frames' input, a confident downbeat each bar, a kick each beat), every
#  line of every 7th frame checked (the budget, both lists) -- every 3rd for the shuffles, their pause and slide at
#  the low ends of their walks (hex's diagonal chains can reach ~2500 clocks a line there, a state the defaults
#  and every 7th frame miss)
STRESS_STEP = {"shuffle": 3, "tri": 3, "hex": 3}
STRESS_P = {"shuffle": {1: 20, 2: 8}, "tri": {1: 20, 2: 10}, "hex": {1: 20, 2: 10}}


def stress(name):
    """-> (worst line clocks, worst frame clocks, problems)"""
    w, ent, params, table, rows = gp_load.build([os.path.join(gp_load.GP_DIR, name + ".gpa"),
                                                os.path.join(gp_load.GP_DIR, "cols_plain.gpa")])
    g = G()
    g.prog[:len(w)] = w
    for i, v in table.items():
        g.table[i] = v
    for n, v in params.items():
        g.p[n] = v
    g.p[15] = g.p[31] = 256
    for n, v in STRESS_P.get(name, {}).items():
        g.p[n] = v
    g.entry = {"FRAME": ent["frame"], "ROW": ent["row"], "LINE": ent["line"]}
    worst, wf, probs, benv = 0, 0, [], 0
    for fr in range(1, STRESS[name] + 1):
        benv = (255 if fr % 60 == 0 else 192) if fr % 15 == 0 else benv - ((benv >> 3) + (1 if benv else 0))
        g.p[13] = ((fr * 256 // 15) & 255) | (benv << 8)      # (a beat every 15 frames, decaying, as host_gp.beat_clock)
        g.p[11] = (200 if fr % 15 == 0 else 20) << 8
        g.run("FRAME", {2: fr, 11: 0})                        # (inputs 4 .. 7 read 0, as on the hardware)
        wf = max(wf, g.clk)
        if fr % STRESS_STEP.get(name, 7):
            continue
        for y in range(VA):
            g.run("ROW", {0: row_y(g, y), 1: (y + CELL - 1) >> CL2, 2: fr, 11: 0})
            c = g.clk
            o = [v & 0xFFFFFF for v in g.out]
            if not rowmode_of(g) or y % CELL == 1 or y == 0:
                probs += [(fr, y, e) for e in fl_problems(g.fl, o)[:1]]
            g.run("LINE", {0: y, 2: fr, 11: 0})
            worst = max(worst, c + g.clk)
            probs += [(fr, y, e) for e in seg_problems(g.cl)[:1]]
    return worst, wf, probs


def sweep(name):
    w, ent, params, table, rows = gp_load.build([os.path.join(gp_load.GP_DIR, "rows_plain.gpa"),
                                                os.path.join(gp_load.GP_DIR, name + ".gpa")])
    probs = []
    for R in SWEEP[name]:
        k = 206 * R >> 8
        cs = set()
        for off in (0, R, k, -R, -k):
            for x in range(-12, 24):
                cs |= {x - off, HA - 1 + x - off}
        cs |= set(range(-R, HA + R, 37))
        for c in sorted(cs):
            g = G()
            g.prog[:len(w)] = w
            for n, v in params.items():
                g.p[n] = v
            g.p[15] = g.p[31] = 256
            g.p[16], g.p[17], g.p[19] = max(0, min(HA - 1, c)), R, 0
            g.entry = {"FRAME": ent["frame"], "ROW": ent["row"], "LINE": ent["line"]}
            g.m[31], g.m[16] = R, (c * 256) & 0xFFFFFF
            g.run("FRAME", {2: 1, 11: 0})
            g.run("ROW", {0: 500, 1: 125, 2: 1, 11: 0})
            g.run("LINE", {0: 500, 2: 1, 11: 0})
            for e in seg_problems(g.cl)[:1]:
                probs.append((R, sx(g.m[16]) >> 8, e))
    return probs


CACHE = os.path.join(ROOT, ".cache", "gp_check_cache.json" if HA == 1920 and CELL == 4 else f"gp_check_cache_{HA}x{VA}" + ("" if CELL == 4 else f"_c{CELL}") + ".json")   # pairs that passed, by the hash of everything they depend on


# every display output a line latches (START DU DDU PERIOD FOLD S SHIFT S0 DS DDS) set to garbage before a pair runs:
# the outputs keep their values across a program load, so whatever a pair leaves unset it inherits from the programs
# before it (a program that never sets SHIFT keeps the mirror's -- up to 1300 px on the LCD: the left half of every
# line clamped to the edge pixel, horizontal streaks)
POISON = {0: 0x7F0000, 1: 0x000000, 2: 0x003039, 3: 37, 4: 1, 5: 0x5A5A5A, 6: 0xFAEC00, 7: 0x000000, 8: 0x0003E7, 9: 7}


def outputs_owned(paths, frames, pset=None):
    """-> lines (of the last frame) whose columns or light depend on the outputs before the pair ran"""
    words, ent, params, table, rows = gp_load.build(paths)
    res = []
    for poison in (False, True):
        g = G()
        g.prog[:len(words)] = words
        for i, v in table.items():
            g.table[i] = v
        for n, v in {**params, **(pset or {})}.items():
            g.p[n] = v
        g.p[15] = g.p[31] = 256
        g.entry = {"FRAME": ent["frame"], "ROW": ent["row"], "LINE": ent["line"]}
        if poison:
            for k, v in POISON.items():
                g.out[k] = v
        got = {}
        for fr in range(1, frames + 1):
            g.run("FRAME", {2: fr, 11: 0})
            for y in range(VA):
                ly = y + 1 if y + 1 < VA else 0
                g.run("ROW", {0: row_y(g, ly), 1: (ly + CELL - 1) >> CL2, 2: fr, 11: 0})
                g.run("LINE", {0: ly, 2: fr, 11: 0})
                if fr == frames and y % 7 == 0:
                    got[ly] = line_model([v & 0xFFFFFF for v in g.out], g.cl)
        res.append(got)
    return sorted(y for y in res[0] if res[0][y] != res[1][y])


DIRECTOR_FIELDS = ("dr_", "mirror")     # (the fields host_gp.Director.params reads)


def director_sets(r, c):
    """the parameters the director sets for the pair (host_gp.Director.params, unconstrained), its fields at their low
    ends, their high ends and at random"""
    import random
    import host_gp
    from regfields import FIELDS
    rn, cn = os.path.basename(r)[:-4], os.path.basename(c)[:-4]
    d = host_gp.Director.__new__(host_gp.Director)
    d.rows, d.cols = rn, cn
    rr, out = random.Random(rn + cn), []
    for k in range(4):
        regs = {}
        for n, (reg, sh, wd, lo, hi, _) in FIELDS.items():
            if n.startswith(DIRECTOR_FIELDS):
                v = lo if k == 0 else hi if k == 1 else rr.randint(lo, hi)
                regs[reg] = regs.get(reg, 0) | ((v & ((1 << wd) - 1)) << sh)
        out.append({n: v & 0xFFFF for n, v in {**d.params(rn, regs, 0), **d.params(cn, regs, 0)}.items()})
    return out


def check_pair(job):
    """one row x column pair, every amount and walk variant: (fine, lines to print)"""
    r, c, frames, verbose = job
    name = f"{os.path.basename(r)[:-4]} + {os.path.basename(c)[:-4]}"
    walks = gp_load.read_walks(r) + gp_load.read_walks(c)
    # the defaults; every walked parameter at its low / its high end, with the beat's pulse at full
    variants = [("", {})] + [(f" walks {e}", {**{w[0]: (w[1] if e == "lo" else w[2]) & 0xFFFF for w in walks}, 13: 0xFF80, 9: 64, 10: 255, 11: 0xFFFF, 12: 0xFFFF, 8: 0xFFFF})
                             for e in ("lo", "hi") if walks]
    hi = variants[-1][1] if walks else {}             # (and the director's own parameters: alone and with the walks high)
    for k, ds in enumerate(director_sets(r, c)):
        if ds:
            variants += [(f" director {k}", ds), (f" director {k} walks hi", {**hi, **ds})]
    ok, out = True, []
    # a fetch list acts only on the engine's own row fetch: a pair writing one needs .rows (without it the board
    # shows the compositor's rows and ignores the list, while this model would apply it)
    _, _, _, _, rows_on = gp_load.build([r, c])
    if not rows_on and any(re.search(r"^\s*(?:\w+:\s*)?(OUT\s+FL\b|FLM\b)", open(p).read(), re.M) for p in (r, c)):
        ok = False
        out.append(f"{name:24s} writes the fetch list with the row fetch off (no .rows): the board ignores it")
    # table entry 255 is the table-keeping programs' mark: both brains clear it to 0 whenever the row program changes,
    # so a value a program's .table puts there is gone on the board (glass's rim light read 0 there: a black line)
    for p in (r, c):
        if gp_load.read_prog(p)[2].get(255):
            ok = False
            out.append(f"{name:24s} {os.path.basename(p)} sets table entry 255 (the director's mark, cleared on a row program change)")
    for amt in (0, 128, 256):
        for vname, pset in variants:
            try:
                n, worst, bad, ident, wf = check([r, c], amt, frames, pset=pset)
            except ValueError as e:                    # (too long to compose)
                return False, [f"{name:24s} {e}"]
            except RuntimeError as e:                  # (ran into the instruction limit: a pair's failure, not the run's)
                return False, [f"{name:24s} amount {amt:3d}{vname}: {e}"]
            fine = worst <= BUDGET and wf <= FRAME_BUDGET and not bad and (ident or amt != 0)   # (whatever the settings: a program
            #  not plain at 0 jumps when it is loaded or replaced)
            ok &= fine
            if not fine or (verbose and amt == 256 and not vname):
                out.append(f"{name:24s} amount {amt:3d}{vname}: {n:3d} words, worst line {worst:4d} clocks (budget {BUDGET}), frame {wf} (budget {FRAME_BUDGET})"
                           f"{'' if not bad else f', out of range {bad[:2]}'}{'' if ident or amt else ', NOT the identity at 0'}")
    # the memory slots are not cleared on a load either: from whatever was left there, the pair must stay in range
    # and in budget (e.g. a scroll wrapped from above only keeps a negative start value for good)
    for s in (1, 2, 3):
        try:
            _, worst, bad, _, wf = check([r, c], 256, frames, mem_seed=s)
        except (ValueError, RuntimeError) as e:
            bad, worst, wf = [str(e)], 0, 0
        if bad or worst > BUDGET or wf > FRAME_BUDGET:
            ok = False
            out.append(f"{name:24s} from inherited memory (seed {s}): worst line {worst}, frame {wf}"
                       f"{'' if not bad else f', out of range {bad[:2]}'}")
            break
    try:
        dep = outputs_owned([r, c], frames)
    except (ValueError, RuntimeError):
        dep = []                                   # (reported above)
    if dep:
        ok = False
        out.append(f"{name:24s} lines {dep[:6]}{' ...' if len(dep) > 6 else ''} depend on outputs left by the programs before it"
                   f" (an output the pair never sets)")
    return ok, out


def pair_key(r, c, frames):
    """the hash of what a pair's result depends on: both programs, the snippets, the checker and its model"""
    import hashlib
    h = hashlib.sha1(str(frames).encode())
    deps = [r, c] + sorted(glob.glob(os.path.join(ROOT, "gp", "_*.inc"))) +         [os.path.join(ROOT, "tools", f) for f in ("check_gp_progs.py", "gp_asm.py", "gp_load.py", "host_gp.py", "regfields.py")]
    for f in deps:
        h.update(open(f, "rb").read())
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--frames", type=int, default=3)
    ap.add_argument("--all", action="store_true", help="check every pair again (ignore the cache)")
    ap.add_argument("-v", "--verbose", action="store_true", help="a line for every pair (words, worst line)")
    a = ap.parse_args()
    import json
    from multiprocessing import Pool
    gd = os.path.join(ROOT, "gp")
    import host_gp                                       # (the director's programs: rows and columns)
    rows = [os.path.join(gd, n + ".gpa") for n in host_gp.ROWS if n not in host_gp.OUT_OF_MODE]   # (not this mode's: never drawn)
    colp = [os.path.join(gd, n + ".gpa") for n in host_gp.COLS]
    try:
        cache = {} if a.all else json.load(open(CACHE))
    except (OSError, ValueError):
        cache = {}
    pairs = [(r, c) for r in rows for c in colp          # (the pairs the director may run: host_gp.pair_ok)
             if host_gp.pair_ok(os.path.basename(r)[:-4], os.path.basename(c)[:-4])]
    keys = {p: pair_key(*p, a.frames) for p in pairs}
    todo = [p for p in pairs if a.verbose or cache.get(f"{p[0]}|{p[1]}") != keys[p]]
    with Pool(max(1, (os.cpu_count() or 2) - 1)) as pool:
        res = pool.map(check_pair, [(r, c, a.frames, a.verbose) for r, c in todo])
    ok = True
    for p, (fine, out) in zip(todo, res):
        for line in out:
            print(line)
        ok &= fine
        if fine:
            cache[f"{p[0]}|{p[1]}"] = keys[p]
        else:
            cache.pop(f"{p[0]}|{p[1]}", None)
    cache = {k: v for k, v in cache.items() if tuple(k.split("|")) in keys}
    os.makedirs(os.path.dirname(CACHE), exist_ok=True)
    os.makedirs(os.path.dirname(CACHE), exist_ok=True)
    json.dump(cache, open(CACHE, "w"), indent=0)
    print(f"{len(pairs)} pairs: {len(todo)} checked, {len(pairs) - len(todo)} unchanged since they passed")
    for name in STRESS:
        worst, wf, probs = stress(name)
        ok &= worst <= BUDGET and wf <= FRAME_BUDGET and not probs
        print(f"{name}: busy ({STRESS[name]} frames, beats): worst line {worst} clocks (budget {BUDGET}), frame {wf}"
              f" (budget {FRAME_BUDGET})"
              f"{'' if not probs else ', ' + str(probs[:3])}")
    for name in SWEEP:
        probs = sweep(name)
        ok &= not probs
        print(f"{name}: every position near the edges {'fine' if not probs else 'FAILS: ' + str(probs[:4])}")
    print("PASS" if ok else "FAIL")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
