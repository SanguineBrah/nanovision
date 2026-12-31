"""Model of src/attractor.v's fixed-point maps (argument 2: family 0 de Jong, 1 Clifford, 2 IFS, 3 IFS + sine, 4 and 7 mandala, 5 flame, 6 flame with one swirl): lists the cells of the points that should be
deposited (rows < wb_done or > rd_row + 8, as tb_attr.v sets them) and compares with attr_out.txt."""
import math
import os
import sys

GW, GH = (200, 120) if os.environ.get("NV_VIDEO") == "lcd" else (480, 270)   # (run_attr_test.ps1 -Lcd)
SX, SY = GW // 4, GH // 4
PA, PB, PC, PD = 77, 0xB3 - 256, 51, 0xD6 - 256
RD_ROW, WB_DONE = 100, 60
Q = [round(16383 * math.sin((i + 0.5) * math.pi / 2 / 64)) for i in range(64)]


def s16(v):
    v &= 0xFFFF
    return v - 0x10000 if v & 0x8000 else v


def tsin(ph):
    ph &= 0xFFFF
    i = (~(ph >> 8) & 63) if ph & 0x4000 else ((ph >> 8) & 63)
    m = Q[i]
    return (-m) & 0xFFFF if ph & 0x8000 else m


def phase(p, v):
    return ((p * s16(v)) >> 6) & 0xFFFF          # prod[21:6] of the signed 8 x 16 product


def phase5(p, v):
    return ((p * s16(v)) >> 5) & 0xFFFF          # prod[20:5] (Clifford)


def half(v):
    return (s16(v) >> 1) & 0xFFFF


def p7(p, v):
    return ((p * s16(v)) >> 7) & 0xFFFF          # prod[22:7]


def k75(v):                                       # 0.75 v, as {v[7], v[7:1]} + {v[7], v[7], v[7:2]}
    return (v >> 1) + (v >> 2)


def step(l):
    return ((l << 1) & 0xFFFF) | (((l >> 15) ^ (l >> 13) ^ (l >> 12) ^ (l >> 10)) & 1)


FAM = int(sys.argv[2]) if len(sys.argv) > 2 else 0


def cell(v, s, half):
    a = (-s16(v)) & 0xFFFF if v & 0x8000 else v & 0xFFFF
    d = ((a * s) >> (13 if FAM == 3 else 14)) & 0x1FF   # (family 3: twice the scale)
    return (half - d) if v & 0x8000 else (half + d)


x, y = 0x0CCD, 0x0666
lfsr = 0xACE1
expect = []
NDEP = 1000 if FAM in (4, 7) else 2000
# mandala (families 4, 7): k = 1 + n m, n = 3 + a[4:2], m = a[7:5] / c[7:5] signed; phases after the first tick
MN = 3 + ((PA & 0xFF) >> 2 & 7)
M1 = ((PA & 0xFF) >> 5) - (8 if PA & 0x80 else 0)
M2 = ((PC & 0xFF) >> 5) - (8 if PC & 0x80 else 0)
K1, K2 = 1 + MN * M1, 1 + MN * M2
MPH1, MPH2, mt = 53, (-31) & 0xFFFF, 0
MSUM = 128 + abs(PB) + abs(PD)
MF = {8: 111, 9: 99, 10: 90, 11: 82, 12: 76, 13: 70, 14: 65, 15: 61, 16: 57, 17: 54, 18: 51, 19: 48, 20: 46,
      21: 44, 22: 42, 23: 40}.get(MSUM >> 4, 39)
MFX = (MF >> 1) + (MF >> 4) + (0 if GW * 9 == GH * 16 else MF >> 5)   # (attractor.v: 3/5 on the LCD's 5:3)
while len(expect) < NDEP:
    j = lfsr & 0x1FF
    j = j - 512 if j & 0x100 else j                # sign-extended lfsr[8:0]
    if FAM == 0:
        s1 = tsin(phase(PA, y))
        c1 = tsin(phase(PB, x) + 0x4000)
        s2 = tsin(phase(PC, x))
        c2 = tsin(phase(PD, y) + 0x4000)
        x, y = (s1 - c1 + j) & 0xFFFF, (s2 - c2 - j) & 0xFFFF
        lfsr = step(lfsr)
    elif FAM == 1:
        s1 = tsin(phase5(PA, y))
        c1 = tsin(phase5(PA, x) + 0x4000)
        s2 = tsin(phase5(PB, x))
        c2 = tsin(phase5(PB, y) + 0x4000)
        x, y = (half(s1) + p7(PC, c1) + j) & 0xFFFF, (half(s2) + p7(PD, c2) - j) & 0xFFFF
        lfsr = step(lfsr)
    elif FAM in (4, 7):
        th1 = (((K1 * s16(mt)) & 0xFFFF) + MPH1) & 0xFFFF
        th2 = (((K2 * s16(mt)) & 0xFFFF) + MPH2) & 0xFFFF
        s1, c1 = tsin(mt), tsin(mt + 0x4000)
        q3, q4 = p7(PB, tsin(th1)), p7(PB, tsin(th1 + 0x4000))
        q1, q2 = p7(PD, tsin(th2)), p7(PD, tsin(th2 + 0x4000))
        sx_, sy_ = s16(c1) + s16(q4) + s16(q2), s16(s1) + s16(q3) + s16(q1)
        # each term turned on by its phase's remainder from the table step's centre (2026-12-19)
        def dsc(ph):
            d = (ph & 0xFF) ^ 0x80
            d = d - 256 if d & 0x80 else d
            return (d >> 1) + (d >> 2) + (d >> 5)          # d pi / 4
        for ph, X, Y in ((mt, c1, s1), (th1, q4, q3), (th2, q2, q1)):
            sx_ -= (dsc(ph) * s16(Y)) >> 13
            sy_ += (dsc(ph) * s16(X)) >> 13
        x = (p7(MFX, (sx_ >> 1) & 0xFFFF) << 2) & 0xFFFF     # (the gain, x 9/16 for square proportions)
        y = (p7(MF, (sy_ >> 1) & 0xFFFF) << 2) & 0xFFFF
        mt = (mt + 40503) & 0xFFFF
    else:
        k = lfsr & 1
        kr, ki = k75(PC if k else PA), k75(PD if k else PB)
        nx = (p7(kr, x) - p7(ki, y) + (0xD000 if k else 0x3000)) & 0xFFFF
        ny = (p7(ki, x) + p7(kr, y)) & 0xFFFF
        if FAM in (5, 6):
            nx = (nx + (0xF000 if k else 0x1000)) & 0xFFFF   # (-/+ 1)
        lfsr = step(lfsr)
        x, y = (tsin(nx), tsin(ny)) if FAM == 3 else (nx, ny)
        if FAM == 5 or (FAM == 6 and not k):                 # the swirl
            ph = (2 * (p7(s16(x) >> 8, x) - p7(~(s16(y) >> 8), y))) & 0xFFFF
            s, c = s16(tsin(ph)) >> 7, s16(tsin(ph + 0x4000)) >> 7
            lfsr = step(lfsr); lfsr = step(lfsr)
            x, y = (p7(s, x) - p7(c, y)) & 0xFFFF, (p7(c, x) + p7(s, y)) & 0xFFFF
    col, row = cell(x, SX, GW // 2) & 0x3FF, cell(y, SY, GH // 2) & 0x3FF
    if col >= GW:
        row = 511                                       # (off screen: skipped)
    if (row & 0x1FF) < WB_DONE or ((row & 0x1FF) > RD_ROW + 8 and row < GH):
        expect.append((row & 0x1FF, col & 0x1FF))
got = [tuple(map(int, line.split())) for line in open(sys.argv[1] if len(sys.argv) > 1 else "attr_out.txt")]
bad = sum(1 for a, b in zip(expect, got) if a != b)
first = next((i for i, (a, b) in enumerate(zip(expect, got)) if a != b), None)
print(f"{len(got)} deposits compared, {bad} differ" + (f" (first at {first}: got {got[first]}, model {expect[first]})" if first is not None else ""))
print("PASS" if bad == 0 and len(got) >= NDEP else "FAIL")
