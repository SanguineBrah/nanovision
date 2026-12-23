"""src/geng.v (the geometry engine around gp.v) on a small screen against a model: a program loaded through
the brain's register port (63 / 81 / 82), whole frames run against an SDRAM model; every line-buffer write
(the 2-D row fetch: rotation, a negative start that must wrap) and every active pixel's column and light
(second-order steppers, wrap / mirrored fold, shift, bounce, light clamp) compared.

    .venv\\Scripts\\python tools\\test_geng.py [--frames 3] [--p0 900] [--p1 7] [--p2 37] [--p3 0]
"""
import argparse
import shutil
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gp_asm import GP, assemble, assemble_full  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GW, GH, HA, VA, HT, VT = 40, 12, 1200, 48, 1300, 56
XL, XS = max(HA + 16, HT - 264), HT - 3       # (as src/geng.v)
M32 = (1 << 32) - 1

PROG = """
frame:  LD r1, 0                ; m0: the rotation angle, + P0 a frame
        IN r2, P0
        ADD r1, r1, r2
        ST 0, r1
        END
row:    IN r3, ROW
        LD r1, 0
        SIN r4, r1
        ADDI r5, r1, -16384     ; (a quarter turn back: 16384 is out of ADDI's range and always ran as this)
        SIN r5, r5
        ADD r5, r5, r5          ; du per cell ~ cos (x 65536)
        OUT DUC, r5
        SAR r6, r4, 1           ; dv per cell ~ sin / 4
        OUT DVC, r6
        SHL r7, r3, 8
        SAR r8, r1, 4
        ADD r7, r7, r8
        OUT V0, r7              ; v0 = T + angle / 4096 (x 256)
        IN r9, P1
        SHL r9, r9, 8
        LDI r10, 0
        SUB r9, r10, r9
        OUT U0, r9              ; u0 = -P1 (wrapped round)
        LDI r10, 3
        AND r10, r3, r10
        IN r12, P4
        OR r10, r10, r12        ; (P4 = 4: row mode)
        OUT FETCH, r10          ; the repeat: all four (mirrored / plain per axis) by row
        LDI r10, 4
        AND r10, r3, r10
        LDI r11, 0
        BEQ r10, r11, nochmb
        LDI r10, 7
        AND r10, r3, r10
        ADDI r10, r10, 5
        OUT CW, r10             ; a chamber (rows with T & 4): 5 .. 12 x 4 at (9, 2)
        LDI r10, 4
        OUT CH, r10
        LDI r10, 9
        OUT CX, r10
        LDI r10, 2
        OUT CY, r10
        END
nochmb: OUT CW, r11
        OUT CH, r11
        LDI r10, 3              ; the fetch list (rows without a chamber): entries of every kind
        AND r10, r3, r10
        LDI r11, 258053
        ADD r11, r11, r10
        OUT FL, r11             ; at cell 5 + (T & 3): everything (u 5 + T & 15, v 3, du -0.6, dv 0.3, curving)
        LDI r12, 15
        AND r12, r3, r12
        ADDI r12, r12, 5
        SHL r12, r12, 8
        OUT FL, r12
        LDI r12, 768
        OUT FL, r12
        LDI r12, -40000
        OUT FL, r12
        LDI r12, 20000
        OUT FL, r12
        LDI r12, 30000
        OUT FL, r12
        LDI r12, -20000
        ST 7, r12
        FLM 7                   ; (through a memory slot)
        LDI r11, 139271
        ADD r11, r11, r10
        OUT FL, r11             ; 2 cells on: v and its curve (v 8)
        LDI r12, 2048
        OUT FL, r12
        LDI r12, 5000
        OUT FL, r12
        LDI r11, 20
        OUT FL, r11             ; a header alone
        LDI r11, 20510
        OUT FL, r11             ; at 30: u 10, du 1
        LDI r12, 2560
        OUT FL, r12
        LDI r12, 65536
        OUT FL, r12
        END
line:   IN r3, Y
        IN r4, P2
        MUL r5, r3, r4, 0
        LDI r6, -3000
        ADD r5, r5, r6
        OUT START, r5
        LDI r6, 500
        MUL r7, r3, r6, 0
        LDI r8, 1
        SHL r8, r8, 16
        ADD r7, r7, r8
        OUT DU, r7
        SHL r9, r3, 1
        ADD r9, r9, r3          ; (3 y: shifts, not MUL -- the line's clock budget)
        ADDI r9, r9, -70
        OUT DDU, r9
        IN r10, RAND
        LDI r11, 3
        AND r12, r10, r11
        OUT FOLD, r12
        SHR r13, r10, 2
        LDI r11, 63
        AND r13, r13, r11
        ADDI r13, r13, 20
        IN r11, P3
        BEQ r11, r12, nowrap
        OUT PERIOD, r13
        JMP sh
nowrap: LDI r13, 0
        OUT PERIOD, r13
sh:     SHR r14, r10, 8
        LDI r11, 8191
        AND r14, r14, r11
        ADDI r14, r14, -4096
        OUT SHIFT, r14
        SHL r1, r3, 3
        ADDI r1, r1, 64
        OUT S0, r1
        LDI r6, 300
        ADDI r15, r3, -24
        MUL r15, r15, r6, 0
        OUT DS, r15
        SHL r2, r3, 1
        LDI r6, 0
        SUB r2, r6, r2          ; (-2 y)
        OUT DDS, r2
        LDI r11, 8              ; (lines with y & 8: no list -- the last one stays in force)
        AND r11, r3, r11
        LDI r12, 0
        BNE r11, r12, nobp
        LDI r11, 5              ; (even lines with y & 4: an entry at x 0 -- from the first pixel: u 30 px, du 0.5,
        AND r11, r3, r11        ;  light 200; odd ones would overrun this bench's short line)
        LDI r12, 4
        BNE r11, r12, nozero
        LDI r11, 45056
        OUT CL, r11
        LDI r11, 7680
        OUT CL, r11
        LDI r11, 32768
        OUT CL, r11
        LDI r11, 200
        OUT CL, r11
nozero: LDI r12, 15             ; the column list (segment lists): entries of every kind, two at the minimum
        AND r12, r3, r12        ;  spacing (fields + 8 px)
        LDI r11, 16484
        ADD r11, r11, r12
        OUT CL, r11             ; at 100 + (y & 15): a knot (ddu -50; through a memory slot, CLM, and a CALL)
        CALL sub50
        CLM 5
        LDI r11, 258248
        ADD r11, r11, r12
        OUT CL, r11             ; at 200 + (y & 15): everything (u 5 px, du 0.25, ddu 30, light 296, ds 300, dds -2)
        LDI r11, 1280
        OUT CL, r11
        LDI r11, 16384
        OUT CL, r11
        LDI r11, 30
        OUT CL, r11
        LDI r11, 296
        OUT CL, r11
        LDI r11, 300
        OUT CL, r11
        LDI r11, -2
        OUT CL, r11
        LDI r11, 32972
        ADD r11, r11, r12
        OUT CL, r11             ; 4 px on (1 field + 3): the light alone (352)
        LDI r11, 352
        OUT CL, r11
        LDI r11, 240
        OUT CL, r11             ; a header alone
        LDI r11, 262404
        OUT CL, r11             ; the light back to the line's
        LDI r11, 1
        AND r11, r3, r11
        LDI r12, 0
        BEQ r11, r12, nobp      ; (odd lines: more)
        LDI r11, 66150
        OUT CL, r11             ; 14 px on: ds alone (500)
        LDI r11, 500
        OUT CL, r11
        LDI r11, 258671
        OUT CL, r11             ; 9 px on (its minimum: 6 fields + 3): everything again
        LDI r11, 2560
        OUT CL, r11
        LDI r11, 40000
        OUT CL, r11
        LDI r11, -10
        OUT CL, r11
        LDI r11, 200
        OUT CL, r11
        LDI r11, -100
        OUT CL, r11
        LDI r11, 1
        OUT CL, r11
        LDI r11, 29301
        OUT CL, r11             ; 6 px on (3 fields + 3): u du ddu
        LDI r11, 7680
        OUT CL, r11
        LDI r11, 65536
        OUT CL, r11
        LDI r11, 0
        OUT CL, r11
nobp:   END
sub50:  LDI r11, -50
        ST 5, r11
        RET
"""


def labels(text):
    idx, lab = 0, {}
    for ln in text.splitlines():
        t = ln.split(";")[0].strip()
        while ":" in t:
            l, t = t.split(":", 1)
            lab[l.strip()] = idx
            t = t.strip()
        if t:
            idx += 1
    return lab


def s32(v):
    v &= M32
    return v - (1 << 32) if v >> 31 else v


def s16(v):
    v &= 0xFFFF
    return v - 65536 if v >> 15 else v


def sx24(v):
    v &= (1 << 24) - 1
    return v - (1 << 24) if v >> 23 else v


def mem(a):
    h = (a * 2654435761) & M32
    return (((a & 255) ^ 0x5A) << 24) | (h >> 8)


def sat8(a, b):
    return min(255, a + b)


def wrap_step(v, d, r):
    """one add and at most one correction (the RTL's)"""
    a = s32(v + d)
    if r == 0:
        return a
    if a < 0:
        return s32(a + r)
    if s32(a - r) >= 0:
        return s32(a - r)
    return a


def line_pixels(o, cl):
    """expected (col, light) for pixels 0 .. HA - 1 from the outputs latched for the line and its column list"""
    w = s32(sx24(o[0]) << 8)
    dacc = s32(sx24(o[1]) << 8)
    ddu = sx24(o[2])
    fold, per = o[4] & 3, o[3] & 0xFFF
    r = 0 if fold == 0 or per == 0 else (2 * per << 16) if fold == 2 else (per << 16)
    shf = s16(o[6] >> 8)
    sa = s32((o[7] & 0xFFFF) << 16)
    dsa = s32(sx24(o[8]) << 8)
    dds = sx24(o[9])
    oa = doa = ddo = ov = 0                       # (the segments' light, in force while ov)
    ents, i = [], 0                               # (the list: header {flags, x}, then the flagged fields)
    while i < len(cl):
        h = cl[i]
        f, i = {}, i + 1
        for b in range(6):
            if (h >> 12) >> b & 1:
                f[b], i = cl[i], i + 1
        ents.append((h & 0xFFF, f, (h >> 12) & 127))
    k = 0
    for _ in range(XS - 1 - XL):               # the pre-wrap clocks (XL + 1 .. XS - 1)
        w = wrap_step(w, 0, r)
    if ents and ents[0][0] == 0:                  # (x 0: in force from the first pixel)
        f, fl = ents[0][1], ents[0][2]
        k = 1
        w = s32(sx24(f[0]) << 8) if 0 in f else w
        dacc = s32(sx24(f[1]) << 8) if 1 in f else dacc
        ddu = sx24(f[2]) if 2 in f else ddu
        oa = s32((f[3] & 0xFFFF) << 16) if 3 in f else oa
        doa = s32(sx24(f[4]) << 8) if 4 in f else doa
        ddo = sx24(f[5]) if 5 in f else ddo
        ov = 0 if fl & 64 else 1 if fl & 56 else ov
    out = []
    for p in range(HA):
        wi = s16(w >> 16)
        c1 = s16(2 * per - 1 - wi) if (fold == 2 and wi >= 0 and wi >= per) else wi
        c2 = s16(c1 + shf)
        c2b = s16(-1 - c2) if c2 < 0 else s16(2 * HA - 1 - c2) if c2 >= HA else c2
        c = (0 if c2 < 0 else HA - 1) if (c2b < 0 or c2b >= HA) else c2b
        ls = oa if ov else sa
        lt = 0 if ls < 0 else 511 if (ls >> 16) > 511 else (ls >> 16) & 511
        out.append((c, lt))
        f, fl = {}, 0
        if k < len(ents) and p + 1 == ents[k][0]:
            f, fl = ents[k][1], ents[k][2]
            k += 1
        w = s32(sx24(f[0]) << 8) if 0 in f else wrap_step(w, s32(dacc) >> 8, r)
        dacc = s32(sx24(f[1]) << 8) if 1 in f else s32(dacc + ddu)
        if 2 in f:
            ddu = sx24(f[2])
        sa = s32(sa + (s32(dsa) >> 8))
        dsa = s32(dsa + dds)
        oa = s32((f[3] & 0xFFFF) << 16) if 3 in f else s32(oa + (s32(doa) >> 8))
        doa = s32(sx24(f[4]) << 8) if 4 in f else s32(doa + ddo)
        if 5 in f:
            ddo = sx24(f[5])
        if fl & 64:
            ov = 0
        elif fl & 56:
            ov = 1
    return out


def row_words(o, base, fl=()):
    """expected line-buffer data for one row fetch: (u0, v0) stepping by (du, dv) a cell, wrapped; at a fetch list
    entry's cell the fields it names reloaded (U V, DU DV, DDU DDV: second order)"""
    mu, mv = o[20] & 1, (o[20] >> 1) & 1
    cw = o[21] if 0 < o[21] <= GW else GW
    ch = o[22] if 0 < o[22] <= GH else GH
    ox = (o[23] & 511) if cw != GW else 0
    oy = (o[24] & 511) if ch != GH else 0
    RU, RV = (2 if mu else 1) * cw << 16, (2 if mv else 1) * ch << 16
    fu, fv = s32(sx24(o[17]) << 8), s32(sx24(o[16]) << 8)
    fdu, fdv = sx24(o[18]) << 8, sx24(o[19]) << 8          # (24 fraction bits)
    fddu = fddv = 0
    ents, i = {}, 0
    while i < len(fl):
        h = fl[i]
        f, i = {}, i + 1
        for b in range(6):
            if (h >> 12) >> b & 1:
                f[b], i = fl[i], i + 1
        ents.setdefault(h & 0xFFF, f)
    order = []
    i = 0
    while i < len(fl):                                          # (in list order: an entry is waited for in turn)
        h = fl[i]
        n = bin((h >> 12) & 63).count("1")
        order.append((h & 0xFFF, {b: v for b, v in zip([b for b in range(6) if (h >> 12) >> b & 1], fl[i + 1:i + 1 + n])}))
        i += 1 + n
    for _ in range(64):
        fu, fv = wrap_step(fu, 0, RU), wrap_step(fv, 0, RV)
    out = []
    k = 0
    for cell in range(GW):
        iu, iv = (fu >> 16) & 1023, (fv >> 16) & 1023
        cu = ((2 * cw - 1 - iu if mu and iu >= cw else iu) + ox) & 511
        cv = ((2 * ch - 1 - iv if mv and iv >= ch else iv) + oy) & 511
        a = base | (cv << 9) | cu
        d = mem(a)
        out.append((d >> 24, sat8((d >> 16) & 255, d >> 24) << 16 | sat8((d >> 8) & 255, d >> 24) << 8 | sat8(d & 255, d >> 24)))
        f = {}
        if k < len(order) and order[k][0] == cell + 1:
            f = order[k][1]
            k += 1
        fu = s32(sx24(f[0]) << 8) if 0 in f else wrap_step(fu, fdu >> 8, RU)
        fv = s32(sx24(f[1]) << 8) if 1 in f else wrap_step(fv, fdv >> 8, RV)
        fdu = sx24(f[2]) << 8 if 2 in f else fdu + fddu
        fdv = sx24(f[3]) << 8 if 3 in f else fdv + fddv
        if 4 in f:
            fddu = sx24(f[4])
        if 5 in f:
            fddv = sx24(f[5])
    return [x[1] for x in out]


def main():
    global HA, HT, XL, XS
    ap = argparse.ArgumentParser()
    ap.add_argument("--frames", type=int, default=3)
    ap.add_argument("--p0", type=int, default=900)
    ap.add_argument("--p1", type=int, default=7)
    ap.add_argument("--p2", type=int, default=37)
    ap.add_argument("--p3", type=int, default=0)
    ap.add_argument("--rowmode", action="store_true", help="the fetch once a grid row (FETCH bit 2)")
    ap.add_argument("--lcd", action="store_true", help="the LCD build's line: 800 active pixels in 3960 clocks, the\n"
                    "outputs taken at H_TOTAL - 264 (3696), past the active pixels")
    a = ap.parse_args()
    if a.lcd:
        HA, HT = 800, 3960
    XL, XS = max(HA + 16, HT - 264), HT - 3
    words, lab = assemble_full(PROG)               # (the assembler's labels: a long LDI is two words)
    gp = GP()
    stim = []

    def wr(addr, data):                        # through the port: addr once, then lo / hi
        stim.append(f"R 63 {addr}")
        stim.append(f"R 81 {data & 0xFFFF}")
        stim.append(f"R 82 {(data >> 16) & 0xFFFF}")
    stim.append("R 63 0")
    for i, w in enumerate(words):               # (the auto-increment: two writes a word)
        stim.append(f"R 81 {w & 0xFFFF}")
        stim.append(f"R 82 {w >> 16}")
        gp.prog[i] = w
    for i, v in enumerate([a.p0, a.p1, a.p2, a.p3, 4 if a.rowmode else 0]):
        wr(1024 + i, v); gp.p[i] = v
    wr(1056, lab["frame"]); wr(1057, lab["row"]); wr(1058, lab["line"])
    gp.entry = {"FRAME": lab["frame"], "ROW": lab["row"], "LINE": lab["line"]}
    wr(1059, 3)
    stim.append(f"F {a.frames}")
    open(os.path.join(ROOT, "sim", "geng_stim.txt"), "w").write("\n".join(stim) + "\n")

    # the model: events in the RTL's order (per line: FRAME, ROW, LINE), from line VA + 1 on
    exp_w, exp_p = [], {}
    fcnt, base, rows_on, t_row, t_y = 0, 0x40000, False, 0, 0
    latched = None
    y = VA + 1
    nframes = 0
    while nframes < a.frames:
        evs = []
        if y == VA + 2:
            fcnt = (fcnt + 1) & 0xFFFF
            evs.append("FRAME")
        if y == VA + 3:
            evs.append("ROW"); t_row = 0; t_y = 0                # (line 0, right after FRAME)
        elif y + 1 < VA:
            evs.append("ROW"); t_row = (y + 4) // 4; t_y = y + 1   # (every line; IN ROW = (line + 3) / 4)
        if y + 1 < VA:
            evs.append("LINE"); t_y = y + 1
        elif y == VT - 1:
            evs.append("LINE"); t_y = 0
        for e in evs:
            ins = {0: t_y, 1: t_row, 2: fcnt, 8: HA, 9: GH, 10: GW, 11: 0}
            if e == "ROW":
                rows_on = True
            gp.run(e, ins)
            rowmode = (gp.out[20] >> 2) & 1
            if e == "ROW" and rows_on and (not rowmode or t_y % 4 == 1 or t_y == 0):   # line mode: every line
                half = (t_row if rowmode else t_y) & 1
                for k, d in enumerate(row_words([v & 0xFFFFFF for v in gp.out], base, list(gp.fl))):
                    exp_w.append((half << 9 | k, d))
        # the line's outputs are taken at XL of this line, for the next one
        if y < VA and latched is not None:
            for x, cl in enumerate(line_pixels(latched, latched_cl)):
                exp_p[(nframes, y, x)] = cl
        latched = [v & 0xFFFFFF for v in gp.out]
        latched_cl = list(gp.cl)
        if y == VA + 2:
            base ^= 0x40000                   # (the bench flips the stored frame at the frame pulse)
        y = 0 if y == VT - 1 else y + 1
        if y == VA + 1:
            nframes += 1

    IV = os.path.join(ROOT, ".tools", "iv", "mingw64", "bin")             # the bundled Icarus, else the PATH
    if not os.path.isdir(IV):
        IV = os.path.dirname(shutil.which("iverilog") or "iverilog")
    env = dict(os.environ, PATH=IV + os.pathsep + os.environ["PATH"])
    fb = open(os.path.join(ROOT, "src", "feedback.v")).read()
    i0 = fb.index("module turb_sin"); i1 = fb.index("endmodule", i0) + len("endmodule")
    open(os.path.join(ROOT, "sim", "_turb_sin.v"), "w").write(fb[i0:i1] + chr(10))
    r = subprocess.run([os.path.join(IV, "iverilog"), "-g2012", "-o", "sim/tb_geng.vvp", f"-DTB_HA={HA}", f"-DTB_HT={HT}", "sim/tb_geng.v", "src/geng.v",
                        "src/gp.v", "sim/_turb_sin.v"], cwd=ROOT, capture_output=True, text=True, env=env)
    if r.returncode:
        sys.exit(r.stdout + r.stderr)
    subprocess.run([os.path.join(IV, "vvp"), "-n", "sim/tb_geng.vvp"], cwd=ROOT, capture_output=True, text=True, env=env)
    got_w, got_p, misses = [], {}, []
    fr, last_y = 0, None
    for ln in open(os.path.join(ROOT, "sim", "geng_out.txt")):
        t = ln.split()
        if t[0] == "W":
            got_w.append((int(t[1]), int(t[2])))
        elif t[0] == "P":
            yy = int(t[1])
            if last_y is not None and yy < last_y:
                fr += 1
            last_y = yy
            got_p[(fr, yy, int(t[2]))] = (int(t[3]), int(t[4]))
        elif t[0] == "M":
            misses.append(int(t[1]))
    bad_w = sum(1 for e, g in zip(exp_w, got_w) if e != g) + abs(len(exp_w) - len(got_w))
    for k, (e, g) in enumerate(zip(exp_w, got_w)):
        if e != g:
            print(f"lb write {k}: model {e} RTL {g}")
            break
    keys = sorted(exp_p)
    bad_p = 0
    for k in keys:
        if got_p.get(k) != exp_p[k]:
            bad_p += 1
            if bad_p <= 3:
                print(f"pixel {k}: model {exp_p[k]} RTL {got_p.get(k)}")
    if bad_p:                                   # (where: lines, columns vs light)
        import collections
        bl = collections.Counter(k[1] for k in keys if got_p.get(k) != exp_p[k])
        nc = sum(1 for k in keys if got_p.get(k) and got_p[k][0] != exp_p[k][0])
        print(f"  mismatching lines {sorted(bl)[:12]} ...; column mismatches {nc}, light-only {bad_p - nc}")
    cols = {v[0] for v in exp_p.values()}
    lights = {v[1] for v in exp_p.values()}
    print(f"line-buffer writes: model {len(exp_w)}, RTL {len(got_w)}, differ {bad_w}; pixels {len(keys)} "
          f"(RTL {len(got_p)}), differ {bad_p}; distinct columns {len(cols)}, lights {len(lights)} "
          f"(0 {0 in lights}, 511 {511 in lights}); rows cut short per frame {misses}")
    ok = bad_w == 0 and bad_p == 0 and len(got_p) == len(keys) and len(exp_w) > 0
    print("PASS" if ok else "FAIL")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
