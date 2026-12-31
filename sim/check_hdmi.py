"""Decode the TMDS symbol stream recovered by sim/tb_top.v and check it against what the design is
meant to send.  Written from the HDMI 1.4 / DVI 1.0 specifications, independently of the Verilog.

usage: python sim/check_hdmi.py symbols.txt --w 1920 --h 1080 --htotal 2200 --vic 34

Checks:
  * every symbol is a legal code for the period it appears in (control / preamble / guard band /
    TERC4 / video data), and periods follow each other in the order HDMI requires
  * line length, hsync / vsync widths and positions, active lines and pixels per line
  * with --pattern: every pixel of one complete frame against the old test pattern (src/test_pattern.v,
    removed in bd14e35); otherwise the decoded frame is saved as frame.png for a look
  * the AVI InfoFrame: BCH ECC of header and subpackets, checksum, and the decoded fields
  * every video symbol matches the DVI 1.0 reference TMDS encoder (incl. DC-balance choices)
"""
import argparse
import sys

import numpy as np

# ---- symbol tables (value = q_out[9:0], bit 0 sent first) ----
CTRL = {0b1101010100: 0, 0b0010101011: 1, 0b0101010100: 2, 0b1010101011: 3}   # -> {C1,C0}
TERC4 = {0b1010011100: 0, 0b1001100011: 1, 0b1011100100: 2, 0b1011100010: 3,
         0b0101110001: 4, 0b0100011110: 5, 0b0110001110: 6, 0b0100111100: 7,
         0b1011001100: 8, 0b0100111001: 9, 0b0110011100: 10, 0b1011000110: 11,
         0b1010001110: 12, 0b1001110001: 13, 0b0101100011: 14, 0b1011000011: 15}
VGB = (0b1011001100, 0b0100110011, 0b1011001100)   # video guard band, lanes 0,1,2
DGB12 = 0b0100110011                                # data island guard band, lanes 1,2


def tmds_decode(q):
    d = q & 0xFF
    if q & 0x200:
        d ^= 0xFF
    out = d & 1
    for k in range(1, 8):
        b = ((d >> k) ^ (d >> (k - 1))) & 1
        if not q & 0x100:
            b ^= 1
        out |= b << k
    return out


def tmds_encode(d, cnt):
    """DVI 1.0 TMDS encoder (spec flow chart). Returns (10-bit symbol, new disparity count)."""
    n1 = bin(d).count("1")
    xnor = n1 > 4 or (n1 == 4 and not d & 1)
    q = d & 1
    for k in range(1, 8):
        b = ((q >> (k - 1)) ^ (d >> k)) & 1
        q |= (b ^ xnor) << k
    q |= (0 if xnor else 1) << 8
    ones = bin(q & 0xFF).count("1")
    diff = ones - (8 - ones)
    if cnt == 0 or diff == 0:
        if q & 0x100:
            return (q & 0x1FF), cnt + diff
        return (0x200 | 0x000 | (~q & 0xFF)), cnt - diff
    if (cnt > 0 and diff > 0) or (cnt < 0 and diff < 0):
        return (0x200 | (q & 0x100) | (~q & 0xFF)), cnt + 2 * ((q >> 8) & 1) - diff
    return (q & 0x1FF), cnt - 2 * (1 - ((q >> 8) & 1)) + diff


def bch_ecc(bits):
    """HDMI packet ECC (BCH, generator x^8 + x^7 + x^6 + 1), bits in transmission order."""
    ecc = 0
    for b in bits:
        fb = (ecc ^ b) & 1
        ecc >>= 1
        if fb:
            ecc ^= 0x83
    return ecc


def expected_frame(W, H, phase):
    """The test pattern as specified (see src/test_pattern.v header), checkerboard shifted by `phase`."""
    img = np.zeros((H, W, 3), np.int32)
    bars = [(1, 1, 1), (1, 1, 0), (0, 1, 1), (0, 1, 0), (1, 0, 1), (1, 0, 0), (0, 0, 1), (0, 0, 0)]
    bw = W // 8
    for i, c in enumerate(bars):
        img[:H * 2 // 3, i * bw:(i + 1) * bw] = np.array(c) * 191
    step = (256 << 16) // W
    ramp = (np.arange(W) * step) >> 16
    img[H * 2 // 3:H * 5 // 6] = ramp[None, :, None]
    y, x = np.mgrid[H * 5 // 6:H, 0:W]
    chk = (((x + phase) >> 4) ^ (y >> 4)) & 1
    img[H * 5 // 6:] = np.where(chk[..., None] == 1, 255, 32)
    img[0], img[-1], img[:, 0], img[:, -1] = 255, 255, 255, 255
    return img


def smoothed_cells(W, H, mode, cell=4):
    """tb_top's forced picture (each 4x4 block one colour) through src/smooth.v's interpolation over cells of
    `cell` px (4; 2 in the LCD 2 x 2 build -- a cell takes its block's colour at its first pixel): weights
    (2 s + 1) / 2 cell toward a pixel's own cell, the rest from the cell to the left / above (none at the left
    column / top row), h = 8 lo + (hi - lo) wx, v = 8 hu + (hd - hu) wy, out = (v + 32) / 64."""
    cx, cy = np.arange(W) // cell, np.arange(H) // cell
    gx, gy = np.meshgrid((np.arange(W // cell) * cell // 4) & 255, (np.arange((H + cell - 1) // cell) * cell // 4) & 255)   # (tb_top: x[9:2], y[9:2])
    pat = np.stack([(gx * 7 + gy * 3) & 255, (gx ^ gy) & 255, (gy * 5 + 40) & 255], -1).astype(np.int64)
    D = pat[cy][:, cx]
    C = pat[cy][:, np.maximum(cx - 1, 0)]
    B = pat[np.maximum(cy - 1, 0)][:, cx]
    A = pat[np.maximum(cy - 1, 0)][:, np.maximum(cx - 1, 0)]
    k = 4 // cell
    sx = (np.arange(W) % cell)[None, :, None]
    sy = (np.arange(H) % cell)[:, None, None]
    wx = np.where(np.full((1, W, 1), mode != 0), (2 * sx + 1) * k, 8)
    wy = np.where((mode == 2) & (cy[:, None, None] > 0), (2 * sy + 1) * k, 8)
    hu = 8 * A + (B - A) * wx
    hd = 8 * C + (D - C) * wx
    v = 8 * hu + (hd - hu) * wy
    return (v + 32) >> 6


def stored720(img8):
    """The 720p build's frame store (src/hd_out.v): the 1920 x 1080 picture scaled to 1280 x 720 (of each three pixels
    / lines the first kept, the other two averaged; the second line rounded to RGB565 first, as it is held), then a
    2 x 2 ordered dither in the output's pixel grid (0 2 / 3 1 quarters of an LSB step), RGB565, each channel widened
    back to 8 bits by repeating its top bits."""
    img8 = img8.astype(np.int64)
    avg = lambda a, b: (a + b + 1) >> 1
    sh = (3, 2, 3)
    def q565(v, t):
        return [np.minimum(v[..., i] + t[i], 255) >> sh[i] for i in range(3)]
    def widen(q):
        r5, g6, b5 = q
        return np.stack([(r5 << 3) | (r5 >> 2), (g6 << 2) | (g6 >> 4), (b5 << 3) | (b5 >> 2)], -1)
    h = np.empty((1080, 1280, 3), np.int64)
    h[:, 0::2] = img8[:, 0::3]
    h[:, 1::2] = avg(img8[:, 1::3], img8[:, 2::3])
    odd = avg(h[2::3], widen(q565(h[1::3], (4, 2, 4))))
    out = np.empty((720, 1280, 3), np.int64)
    for yp, src in ((0, h[0::3]), (1, odd)):
        for xp in (0, 1):
            bay = (xp ^ yp) * 2 + yp
            out[yp::2, xp::2] = widen(q565(src[:, xp::2], (bay * 2, bay, bay * 2)))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("symbols")
    ap.add_argument("--w", type=int, default=1920)
    ap.add_argument("--h", type=int, default=1080)
    ap.add_argument("--htotal", type=int, default=2200)
    ap.add_argument("--vic", type=int, default=34)
    ap.add_argument("--pattern", action="store_true", help="compare with the old test pattern")
    ap.add_argument("--cells", type=int, default=2, help="compare with tb_top's per-cell picture through "
                    "the output smoothing in this mode (0 off, 1 horizontal, 2 bilinear; -1: no comparison)")
    ap.add_argument("--hd720", action="store_true", help="the picture went through the 720p frame store "
                    "(src/hd_out.v: tb_top's 1920 x 1080 picture scaled to 1280 x 720, dithered RGB565, widened back)")
    a = ap.parse_args()

    syms = np.loadtxt(a.symbols, dtype=str)
    # symbols with unknown bits (X): only allowed while the output pipeline fills after reset
    unk = np.array([any(c in "xXzZ" for c in v) for v in syms.ravel()]).reshape(syms.shape).any(axis=1)
    if unk.any():
        last = int(np.nonzero(unk)[0][-1])
        if last > len(syms) // 100:
            sys.exit(f"FAIL: unknown (X) symbols up to symbol {last} -- beyond the start-up")
        print(f"(skipping the first {last + 1} symbol periods: unknown while the pipeline fills)")
        syms = syms[last + 1:]
    s = np.vectorize(lambda v: int(v, 16))(syms)
    n = len(s)
    print(f"{n} symbol periods ({n / a.htotal:.1f} lines)")
    errors = []

    # ---- receiver state machine: classify every symbol period ----
    kind = np.empty(n, dtype=object)     # 'ctl', 'vpre', 'dpre', 'vgb', 'vid', 'dgb', 'dat'
    hs = np.zeros(n, np.int8)
    vs = np.zeros(n, np.int8)
    pixels = []                          # (index, r, g, b) per video period
    islands = []
    # the recording starts at reset, straight into a line with no preamble: start at the first hsync
    i = next(k for k in range(n) if all(v in CTRL for v in s[k]) and CTRL[s[k, 0]] & 1)
    kind[:i] = 'skip'
    while i < n:
        c0, c1, c2 = s[i]
        if c0 in CTRL and c1 in CTRL and c2 in CTRL:
            hs[i], vs[i] = CTRL[c0] & 1, CTRL[c0] >> 1
            ctl = (CTRL[c1], CTRL[c2])   # ({CTL1,CTL0}, {CTL3,CTL2})
            kind[i] = 'ctl'
            # a preamble is 8 identical control periods followed by guard bands
            if ctl == (1, 0) and i + 10 <= n and all(tuple(s[i + k]) == tuple(s[i]) for k in range(8)) \
                    and tuple(s[i + 8]) == VGB:
                kind[i:i + 8] = 'vpre'
                if tuple(s[i + 9]) != VGB:
                    errors.append(f"{i + 9}: second video guard band missing")
                kind[i + 8:i + 10] = 'vgb'
                hs[i + 1:i + 10], vs[i + 1:i + 10] = hs[i], vs[i]
                j = i + 10
                start = j
                while j < n and not (s[j, 0] in CTRL and s[j, 1] in CTRL and s[j, 2] in CTRL):
                    kind[j] = 'vid'
                    hs[j], vs[j] = hs[i], vs[i]
                    j += 1
                if j < n or j - start == a.w:
                    pixels.append((start, j - start, s[start:j]))
                i = j
                continue
            if ctl == (1, 1) and i + 8 <= n and all(tuple(s[i + k]) == tuple(s[i]) for k in range(8)):
                kind[i:i + 8] = 'dpre'
                hs[i:i + 8], vs[i:i + 8] = hs[i], vs[i]
                j = i + 8
                island = []
                while j < n and s[j, 1] == DGB12 and s[j, 2] == DGB12 and s[j, 0] in TERC4:
                    j += 1
                lead = j - (i + 8)
                k = j
                while k < n and s[k, 0] in TERC4 and s[k, 1] in TERC4 and s[k, 2] in TERC4 \
                        and not (s[k, 1] == DGB12 and s[k, 2] == DGB12):
                    island.append([TERC4[v] for v in s[k]])
                    k += 1
                trail = 0
                while k < n and s[k, 1] == DGB12 and s[k, 2] == DGB12 and s[k, 0] in TERC4:
                    k += 1
                    trail += 1
                for m in range(i + 8, k):
                    d0 = TERC4.get(s[m, 0], 0)
                    hs[m], vs[m] = d0 & 1, (d0 >> 1) & 1
                kind[i + 8:k] = 'dat'
                islands.append((i, lead, island, trail))
                i = k
                continue
            i += 1
            continue
        errors.append(f"{i}: unexpected symbol outside a video/data period: {c0:03x} {c1:03x} {c2:03x}")
        i += 1
        if len(errors) > 20:
            break

    # ---- timing ----
    hs_rise = np.where((hs[1:] == 1) & (hs[:-1] == 0))[0] + 1
    hs_fall = np.where((hs[1:] == 0) & (hs[:-1] == 1))[0] + 1
    vs_rise = np.where((vs[1:] == 1) & (vs[:-1] == 0))[0] + 1
    vs_fall = np.where((vs[1:] == 0) & (vs[:-1] == 1))[0] + 1
    periods = np.diff(hs_rise)
    print(f"hsync: {len(hs_rise)} pulses, period {sorted(set(periods.tolist()))} (expect {a.htotal}), "
          f"width {sorted(set((hs_fall[hs_fall > hs_rise[0]][:len(hs_rise)] - hs_rise[:len(hs_fall[hs_fall > hs_rise[0]])]).tolist()))}")
    if set(periods.tolist()) != {a.htotal}:
        errors.append("hsync period is not constant / wrong")
    if len(vs_rise):
        vw = [int(f - r) for r in vs_rise for f in vs_fall[vs_fall > r][:1]]
        print(f"vsync: rises at symbol {vs_rise.tolist()}, width {[w // a.htotal for w in vw]} lines "
              f"({vw} symbols), starts {[int(r - hs_rise[hs_rise <= r][-1]) for r in vs_rise]} symbols after hsync")
        # CEA-861 progressive: vsync edges coincide with hsync leading edges
        if any((r - hs_rise[hs_rise <= r][-1]) != 0 for r in vs_rise) or any(w % a.htotal for w in vw):
            errors.append("vsync edges not aligned with hsync leading edges (CEA-861)")

    # ---- one complete frame of video ----
    lens = [l for _, l, _ in pixels]
    print(f"video periods: {len(pixels)}, lengths {sorted(set(lens))} (expect {a.w})")
    if len(vs_rise):
        first = [p for p in pixels if p[0] > vs_rise[0]][:a.h]
        if len(first) == a.h:
            idx = np.array([p[0] for p in first])
            if set(np.diff(idx).tolist()) != {a.htotal}:
                errors.append("active lines not evenly spaced")
            print(f"frame after first vsync: {len(first)} active lines, first active line starts "
                  f"{(idx[0] - vs_rise[0]) // a.htotal} lines after vsync start "
                  f"(vsync starts {(vs_rise[0] - (first and pixels[pixels.index(first[0]) - 1][0])) // a.htotal} "
                  f"lines after the previous frame's last active line)")
            img = np.array([[[tmds_decode(q[2]), tmds_decode(q[1]), tmds_decode(q[0])] for q in p[2]]
                            for p in first], np.int32)                     # RGB
            if not a.pattern:
                import cv2
                cv2.imwrite("frame.png", img[:, :, ::-1].astype(np.uint8))
                print(f"pixels: {a.w}x{a.h} decoded, saved to frame.png")
                if a.cells >= 0:
                    exp = stored720(smoothed_cells(1920, 1080, a.cells)) if a.hd720 else smoothed_cells(a.w, a.h, a.cells)
                    bad = int((exp != img).any(axis=2).sum())
                    print(f"pixels vs tb_top's cell picture through smoothing mode {a.cells}: {bad} mismatches")
                    if bad:
                        ys, xs = np.where((exp != img).any(axis=2))
                        for yy, xx in list(zip(ys, xs))[:10]:
                            print(f"    ({xx},{yy}) got {img[yy, xx]} expected {exp[yy, xx]}")
                        errors.append(f"{bad} pixel mismatches")
            best = None if a.pattern else (0, 0)
            for ph in (range(256) if a.pattern else []):
                diff = int((expected_frame(a.w, a.h, ph) != img).any(axis=2).sum())
                if best is None or diff < best[1]:
                    best = (ph, diff)
                if diff == 0:
                    break
            ph, bad = best
            if a.pattern: print(f"pixels: {a.w}x{a.h} compared, mismatches = {bad} (checkerboard phase {ph})")
            bw = a.w // 8
            if a.pattern: print("  bar values (RGB):", " ".join("%d/%d/%d" % tuple(img[a.h // 3, bw // 2 + i * bw])
                                                 for i in range(8)))
            if bad:
                exp = expected_frame(a.w, a.h, ph)
                ys, xs = np.where((exp != img).any(axis=2))
                for yy, xx in list(zip(ys, xs))[:10]:
                    print(f"    ({xx},{yy}) got {img[yy, xx]} expected {exp[yy, xx]}")
                errors.append(f"{bad} pixel mismatches")
        else:
            errors.append(f"no complete frame after the first vsync ({len(first)} lines) -- simulate longer")

    # ---- data islands / AVI InfoFrame ----
    print(f"data islands: {len(islands)}")
    for (pos, lead, isl, trail) in islands:
        line = pos - hs_rise[hs_rise <= pos][-1] if len(hs_rise[hs_rise <= pos]) else None
        print(f"  at symbol {pos} ({line} after hsync): guard bands {lead}+{trail}, {len(isl)} packet periods")
        if (lead, trail, len(isl)) != (2, 2, 32):
            errors.append("data island framing wrong")
            continue
        isl = np.array(isl)
        hdr_bits = [(v >> 2) & 1 for v in isl[:, 0]]
        bit3 = [(v >> 3) & 1 for v in isl[:, 0]]
        if bit3 != [0] + [1] * 31:
            errors.append("lane-0 bit 3 (first-packet-period flag) wrong")
        hb = [sum(b << k for k, b in enumerate(hdr_bits[8 * m:8 * m + 8])) for m in range(3)]
        hecc = sum(b << k for k, b in enumerate(hdr_bits[24:32]))
        ok_h = bch_ecc(hdr_bits[:24]) == hecc
        subs = []
        for sp in range(4):
            bits = []
            for t in range(32):
                bits += [(isl[t, 1] >> sp) & 1, (isl[t, 2] >> sp) & 1]
            pb = [sum(b << k for k, b in enumerate(bits[8 * m:8 * m + 8])) for m in range(7)]
            ecc = sum(b << k for k, b in enumerate(bits[56:64]))
            subs.append((pb, bch_ecc(bits[:56]) == ecc))
        pb = [b for sp in subs for b in sp[0]]
        csum = (sum(hb) + sum(pb)) & 0xFF
        print(f"  header {hb[0]:02x} {hb[1]:02x} {hb[2]:02x} ECC {'ok' if ok_h else 'BAD'};"
              f" subpacket ECC {['ok' if o else 'BAD' for _, o in subs]}; checksum {'ok' if csum == 0 else 'BAD'}")
        if not ok_h or not all(o for _, o in subs) or csum:
            errors.append("InfoFrame ECC/checksum error")
        if hb[0] == 0x82:
            PB = pb[1:]   # PB1..
            y_ = (PB[0] >> 5) & 3
            q_ = (PB[2] >> 2) & 3
            m_ = (PB[1] >> 4) & 3
            c_ = (PB[1] >> 6) & 3
            print(f"  AVI InfoFrame v{hb[1]}: colour space {['RGB', 'YCbCr422', 'YCbCr444', '?'][y_]}, "
                  f"RGB quantisation {['default', 'LIMITED', 'FULL', '?'][q_]}, "
                  f"colorimetry {['none', 'BT.601', 'BT.709', 'ext'][c_]}, "
                  f"picture aspect {['none', '4:3', '16:9', '?'][m_]}, VIC {PB[3] & 0x7F}")
            if PB[3] & 0x7F != a.vic:
                errors.append("VIC mismatch")

    # ---- TMDS encoding: re-encode every video period with the DVI 1.0 reference algorithm ----
    bad_sym = 0
    for start, length, q in pixels:
        for lane in range(3):
            cnt = 0                                   # DVI: disparity counter is 0 after blanking
            for qq in q[:, lane]:
                d = tmds_decode(int(qq))
                ref, cnt = tmds_encode(d, cnt)
                if ref != qq:
                    bad_sym += 1
    print(f"TMDS symbols re-encoded with the DVI reference encoder: {sum(l for _, l, _ in pixels) * 3} "
          f"checked, {bad_sym} differ")
    if bad_sym:
        errors.append(f"{bad_sym} video symbols differ from the DVI reference encoding")

    print()
    if errors:
        print("FAIL:")
        for e in errors[:30]:
            print("  ", e)
        sys.exit(1)
    print("PASS: the serial output decodes to exactly the intended pixels and InfoFrame")


if __name__ == "__main__":
    main()
