"""Checks sim/tb_portrait.v against attractor.v's portrait maths:
  - the ring's samples w: the raw samples through the two one-pole low-passes (pfilt), exactly;
  - auto delay zd and auto gain agm after every sample, from the crossing / peak model, exactly;
  - each deposit (row, col) must be the plot of a pair (w[j], w[j - d]) with j among the 512 samples
    before it, at the delay and gain the testbench saw when that point started (manual: 2|a| + 1, |b| / 2).

    python check_portrait.py <pa> <pb> <pfilt> <pauto> [<pwin>]
"""
import sys

pa, pb, pf, pauto = (int(v, 0) for v in sys.argv[1:5])
pwin = int(sys.argv[5]) if len(sys.argv) > 5 else 0
WINK = 200 if pwin else 600                     # samples a deposit may reach back (window + latency)
sg = lambda v: v - 256 if v >= 128 else v
rows = [list(map(int, l.split())) for l in open("portrait_samples.txt") if l.strip()]
raw = [r[0] for r in rows]
W = [r[1] for r in rows]
ZD = [r[2] for r in rows]
AG = [r[3] for r in rows]

# the filter (Q16.4 state, arithmetic shifts as Verilog's >>>)
sh = {1: 3, 2: 4, 3: 5}.get(pf, 0)
lp1 = lp2 = 0
wm, zdm, agm_after = [], [], []
sgn, gap, zh, apk = 0, 0, 640, 0
bad_w = bad_z = bad_g = 0
apk_at = {}                                          # peak after samples 0 .. i - 1
for i, s in enumerate(raw):
    apk_at[i] = apk
    w = s if pf == 0 else (lambda v: v - 65536 if v >= 32768 else v)((lp2 >> 4) & 0xFFFF)
    wm.append(w)
    # (the registers update after the sample is written; the testbench logs w_q / zd at the strobe,
    # i.e. before this sample's update)
    if w != W[i]:
        bad_w += 1
        if bad_w < 4: print("ring sample", i, "is", W[i], "model", w)
    zd = (zh >> 6) or 1
    if zd != ZD[i]:
        bad_z += 1
        if bad_z < 4: print("delay at sample", i, "is", ZD[i], "model", zd)
    if sh:
        x = s << 4
        e1, e2 = x - lp1, lp1 - lp2
        lp1, lp2 = lp1 + (e1 >> sh), lp2 + (e2 >> sh)
    neg = 1 if w < 0 else 0
    if neg != sgn:
        d = (gap << 5) - zh
        zh = (zh + (d >> 5)) & 0x3FFF
        gap = 1
    elif gap != 511:
        gap += 1
    sgn = neg
    a = (-w) & 0x7FFF if w < 0 else w & 0x7FFF
    apk = (a << 8) if a > (apk >> 8) else apk - (apk >> 13)

# the gain is set at each frame tick (every 800 samples) from the peak so far
for i in range(800, len(raw)):
    p = apk_at[800 * (i // 800)]
    want = 8 if p >> 22 & 1 else 16 if p >> 21 & 1 else 32 if p >> 20 & 1 else 64
    if AG[i] != want:
        bad_g += 1
        if bad_g < 4: print("gain at sample", i, "is", AG[i], "model", want)

bad = n = 0
for l in open("portrait_out.txt"):
    r, c, k, d, g = map(int, l.split())
    n += 1
    if not pauto:
        assert d == 2 * abs(sg(pa)) + 1 and g == abs(sg(pb)) >> 1, (d, g)
    GW, GH, SX, SY = 480, 270, 120, 67

    def cell(j):
        x, y = (W[j] * g) >> 3, (W[j - d] * g) >> 3
        if not (-32768 <= x < 32768 and -32768 <= y < 32768):
            return None
        if abs(W[j] * g) < 2048 and abs(W[j - d] * g) < 2048:
            return None
        px, py = abs(x) * SX >> 14, abs(y) * SY >> 14
        return (GH // 2 - py if y < 0 else GH // 2 + py, GW // 2 - px if x < 0 else GW // 2 + px)
    if not any(cell(j) == (r, c) for j in range(max(d, k - WINK), min(k, len(W)))):
        bad += 1
        if bad < 5: print("unexplained deposit", r, c, "at sample", k, "d", d, "g", g)
gs = sorted(set(int(l.split()[4]) for l in open("portrait_out.txt")))
ds = sorted(set(int(l.split()[3]) for l in open("portrait_out.txt")))
print(f"{len(raw)} samples: ring {bad_w} wrong, auto delay {bad_z} wrong, auto gain {bad_g} wrong; {n} deposits, delays {ds[:3]}..{ds[-3:]}, "
      f"gains {gs}: {bad} unexplained")
print("PASS" if n and not (bad or bad_w or bad_z or bad_g) else "FAIL")
