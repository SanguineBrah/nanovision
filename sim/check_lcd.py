"""Check the LCD build's panel signals recorded by sim/tb_top_lcd.v (one line per DCLK falling edge -- where
the panel takes the data), from the panel's side, independently of src/lcd_out.v:

  * line: HS period, HS low width, HS fall -> first DE pixel (HV-mode back porch), DE run length, front porch
  * frame: VS period (lines), VS low width, VS fall -> first DE line, DE lines a frame
  * against the usual timing table of these 800 x 480 TTL panels (AT070TN9x-class: the Sipeed 5" panel's
    controller family; typical figures, not this panel's own datasheet)
  * every pixel of one complete frame: tb_top's cell picture through the output smoothing (check_hdmi.py's
    model), then a 2 x 2 ordered dither (thresholds 0 2 / 3 1 quarters of an LSB step) and RGB565 truncation

usage: python sim/check_lcd.py lcd.txt
"""
import argparse
import os
import sys

import numpy as np

from check_hdmi import smoothed_cells

W, H = 800, 480
PANEL = {                       # (min, max), DCLK or lines
    "HS period": (862, 1200), "HS width": (1, 40), "HS back porch": (46, 46), "H front porch": (16, 354),
    "VS period": (510, 650), "VS width": (1, 20), "VS back porch": (23, 23), "V front porch": (7, 147),
}


def expected565(img8):
    y, x = np.mgrid[0:H, 0:W]
    bay = ((x ^ y) & 1) * 2 + (y & 1)               # 0 2 / 3 1
    t = np.stack([bay * 2, bay, bay * 2], -1)       # (r, b: quarters of 8; g: of 4)
    v = np.minimum(img8 + t, 255)
    return np.stack([v[..., 0] >> 3, v[..., 1] >> 2, v[..., 2] >> 3], -1)


def runs(a):
    """(start, length) of each run of True"""
    d = np.diff(np.concatenate([[0], a.astype(np.int8), [0]]))
    s, e = np.where(d == 1)[0], np.where(d == -1)[0]
    return list(zip(s.tolist(), (e - s).tolist()))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("file")
    ap.add_argument("--cells", type=int, default=2, help="smoothing mode of the picture (check_hdmi.py)")
    ap.add_argument("--cell", type=int, default=2, help="cell size, px (2: the LCD build's 2 x 2 cells)")
    a = ap.parse_args()
    rows = [ln.split() for ln in open(a.file)]
    de = np.array([r[0][0] == "1" for r in rows])   # (x / z: not 1)
    hs = np.array([r[0][1] == "1" for r in rows])
    vs = np.array([r[0][2] == "1" for r in rows])
    rgb = np.array([[int(v, 16) if not set(v.lower()) & set("xz") else -1 for v in r[1:4]] for r in rows])   # (X / Z: -1)
    dex = sum(1 for r in rows if "x" in r[0].lower())
    if dex:
        print(f"({dex} DCLKs with an unknown DE / HS / VS: counted as low)")
    err = []
    got = {}

    hl = runs(~hs)                                   # HS low runs
    hf = np.array([s for s, _ in hl])
    per = set(np.diff(hf).tolist())
    got["HS period"] = per
    got["HS width"] = {n for s, n in hl if s > 0 and s + n < len(hs)}
    dr = runs(de)
    lens = {n for _, n in dr[1:-1]}
    if lens != {W}:
        err.append(f"DE runs of {sorted(lens)} pixels, not {W}")
    bp = set()
    for s, _ in dr[1:-1]:
        prev = hf[hf < s]
        if len(prev):
            bp.add(s - prev[-1])
    got["HS back porch"] = bp
    got["H front porch"] = {min(per) - W - b for b in bp} if per else set()

    vl = runs(~vs)
    vf = [s for s, _ in vl]
    lines = lambda n: n / min(per) if per else n
    got["VS period"] = {lines(d) for d in np.diff(vf).tolist()}
    got["VS width"] = {lines(n) for s, n in vl if s > 0 and s + n < len(vs)}   # (runs cut by the recording's ends left out)
    if not vf:
        err.append("no VS")
    else:
        after = [s for s, _ in dr if s > vf[0]]
        frame = after[:H]
        got["VS back porch"] = {(frame[0] - vf[0] - min(bp)) / min(per)} if frame and bp else set()
        nxt = [s for s in vf if s > vf[0]]
        n_in = len([s for s in after if not nxt or s < nxt[0]]) if nxt else len(after)
        if nxt:
            got["DE lines a frame"] = {n_in}
            if n_in != H:
                err.append(f"{n_in} DE lines between two VS, not {H}")
        vp = list(got["VS period"])
        if vp and got["VS back porch"]:
            got["V front porch"] = {vp[0] - H - list(got["VS back porch"])[0]}
        # every complete frame (VS to VS): the panel shows each content frame twice, both from the SDRAM, a
        # content frame after it was made (lcd_out.v, 2026-12-17); black only until a whole frame is stored
        exp = expected565(smoothed_cells(W, H, a.cells, a.cell))
        starts = [s for s in vf]
        n_good = n_black = 0
        first_img = None
        for i, v0 in enumerate(starts):
            fr = [s for s, _ in dr if s > v0 and (i + 1 >= len(starts) or s < starts[i + 1])]
            if len(fr) != H or (i + 1 >= len(starts) and fr[-1] + W > len(rgb)):
                continue
            img = np.array([rgb[s:s + W] for s in fr])
            bad = (img != exp).any(-1)
            black = not img.any()
            print(f"frame {i}: " + ("black (before a whole frame is stored)" if black else
                                    f"{int(bad.sum())} mismatches vs the cell picture -> smoothing {a.cells} -> dither -> 565"))
            if black:
                n_black += 1
                if n_good:
                    err.append(f"frame {i} black after a good one")
                continue
            for yy, xx in list(zip(*np.where(bad)))[:10]:
                print(f"    ({xx},{yy}) got {img[yy, xx]} expected {exp[yy, xx]}")
            if bad.any():                                   # (which lines, and where along them)
                print("    lines: " + ", ".join(f"{yy} (x {int(np.where(bad[yy])[0][0])}..{int(np.where(bad[yy])[0][-1])})"
                                                 for yy in np.where(bad.any(-1))[0][:12]))
            if bad.any():
                err.append(f"frame {i}: {int(bad.sum())} pixel mismatches")
            else:
                n_good += 1
            if first_img is None:
                first_img = img
        if n_good < 2:
            err.append(f"{n_good} good frames (need 2: a stored frame's two refreshes -- record longer)")
        if first_img is not None:
            try:
                import cv2
                up = np.stack([first_img[..., 2] << 3, first_img[..., 1] << 2, first_img[..., 0] << 3], -1).astype(np.uint8)
                cv2.imwrite("lcd_frame.png", up)
                print("saved lcd_frame.png")
            except ImportError:
                pass

    for k, v in got.items():
        lo, hi = PANEL.get(k, (None, None))
        ok = lo is None or (v and all(lo <= x <= hi for x in v))
        print(f"{k:18s} {sorted(v)}" + ("" if lo is None else f"   panel {lo} .. {hi}" + ("" if ok else "   OUT OF RANGE")))
        if not ok:
            err.append(f"{k} {sorted(v)} outside {lo} .. {hi}")
        if len(v) > 1 and not (k in ("VS period", "V front porch") and max(v) - min(v) <= 1):   # (562 / 563)
            err.append(f"{k} not constant: {sorted(v)}")
    print("FAIL:\n  " + "\n  ".join(err) if err else "PASS")
    sys.exit(1 if err else 0)


if __name__ == "__main__":
    main()
