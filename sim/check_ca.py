"""Check sim/tb_ca.v's grid dumps against a reference cyclic cellular automaton (toroidal grid).

Each line of ca_frames.txt after the header is one grid (hex digit per cell, row-major) and the
activity the hardware reported for the generation that produced it.
"""
import sys

import numpy as np


def offsets(shape, r):
    """neighbour offsets: shape 0 von Neumann, 1 Moore, 2 cross, 3 circle (radius r)"""
    out = []
    for dy in range(-3, 4):
        for dx in range(-3, 4):
            if dy == 0 and dx == 0:
                continue
            if shape == 0:
                ok = abs(dy) + abs(dx) <= r
            elif shape == 1:
                ok = max(abs(dy), abs(dx)) <= r
            elif shape == 2:
                ok = (dy == 0 or dx == 0) and max(abs(dy), abs(dx)) <= r
            else:
                ok = dy * dy + dx * dx <= r * r + r
            if ok:
                out.append((dy, dx))
    return out


def step(g, n, t, moore, tdepth=0, nbhd=0, radius=1, variant=0, gen=None, rb=None):
    """One generation. The field stand-in (sim/tb_ca.v) is f = cell*37 + (row mod 3)*91 (8 bit);
    it shifts the threshold locally and, with nbhd, flips the Moore bit of the shape where f >= 128.
    rb = (src, family, t, bhi, slo, shi): rule B where f >= 128 (src 1) or where the picture stand-in
    ((cell*13 + (row mod 3)*5) >> 2) & 1 is set (src 2); each cell counts its own rule's target."""
    gh, gw = g.shape
    r = max(1, radius)
    cell = np.arange(gw)[None, :]; rm3 = np.arange(gh)[:, None] % 3
    f = (cell * 37 + rm3 * 91) & 255
    pic = (((cell * 13 + rm3 * 5) >> 2) & 1).astype(bool) & np.ones((gh, gw), bool)
    src = rb[0] if rb else 0
    sel = (f > rb[6]) if src == 1 else pic if src == 2 else np.zeros((gh, gw), bool)
    fam_a = gen is not None
    fam_b = bool(rb[1]) if rb else False
    fam = np.where(sel, fam_b, fam_a)
    t_base = np.where(sel, rb[2] if rb else t, t)
    t_loc = np.clip(t_base + (((f - 128) * tdepth) >> 9), 1, 48)
    shape = variant * 2 + moore
    alt = shape ^ 1
    nxt = np.where(fam, 1, (g + 1) % n)                   # the state counted (per cell)

    def count(shp):
        return sum((np.roll(g, (-dy, -dx), axis=(0, 1)) == nxt).astype(int) for dy, dx in offsets(shp, r))

    cnt = np.where((nbhd == 1) & (f >= 128), count(alt), count(shape))
    cyc = np.where(cnt >= t_loc, nxt, g)
    ga = gen if gen else (0, 0, 0)
    gb = rb[3:6] if rb else (0, 0, 0)
    bhi = np.where(sel, gb[0], ga[0]); slo = np.where(sel, gb[1], ga[1]); shi = np.where(sel, gb[2], ga[2])
    born = (cnt >= t_loc) & (cnt <= bhi)                  # generations: birth t_loc..bhi, survival slo..shi
    surv = (cnt >= slo) & (cnt <= shi)
    gn = np.where(g == 0, born.astype(int),
                  np.where(g == 1, np.where(surv, 1, 0 if n == 2 else 2),
                           np.where(g + 1 >= n, 0, g + 1)))
    return np.where(fam, gn, cyc)


def main(path):
    with open(path) as fh:
        hdr = list(map(int, fh.readline().split()))
        gw, gh, n, t, moore = hdr[:5]
        tdepth, nbhd = (hdr[5], hdr[6]) if len(hdr) > 5 else (0, 0)
        radius, variant = (hdr[7], hdr[8]) if len(hdr) > 8 else (1, 0)
        gen = tuple(hdr[10:13]) if len(hdr) > 12 and hdr[9] else None
        rb = tuple(hdr[13:20]) if len(hdr) > 19 and hdr[13] else None
        frames = []
        for line in fh:
            cells, act = line.split()
            if "x" in cells or "z" in cells:      # memory not yet initialised (before the reseed)
                if frames:
                    raise SystemExit("undefined cells after initialisation: FAIL")
                continue
            frames.append((np.array([int(c, 16) for c in cells]).reshape(gh, gw), int(act)))
    rbtxt = (", rule B by %s: %s t %d birth..%d survival %d..%d" % (("field", "picture")[rb[0] - 1], "generations" if rb[1] else "cyclic",
                                                                    rb[2], rb[3], rb[4], rb[5])) if rb else ""
    print(f"grid {gw}x{gh}, states {n}, threshold {t}, {'Moore' if moore else 'von Neumann'}, "
          f"radius {radius}, shape {['VN', 'Moore', 'cross', 'circle'][variant * 2 + moore]}, "
          f"field->threshold {tdepth}, field neighbourhood {nbhd}"
          f"{f', generations birth {t}..{gen[0]} survival {gen[1]}..{gen[2]}' if gen else ''}"
          f"{rbtxt}: {len(frames)} frames")
    bad = 0
    for k in range(1, len(frames)):
        prev, cur = frames[k - 1][0], frames[k][0]
        exp = step(prev, n, t, moore, tdepth, nbhd, radius, variant, gen, rb)
        diff = np.argwhere(exp != cur)
        changed = int((cur != prev).sum())
        status = "ok" if len(diff) == 0 else f"{len(diff)} cells WRONG, first at (x,y)={tuple(diff[0][::-1])}"
        print(f"  gen {k}: changed {changed:4d} cells, hw activity {frames[k][1]:4d}: {status}")
        bad += len(diff)
        if len(diff) and bad < 200:
            y0, x0 = diff[0]
            print("    prev rows around it:\n", prev[max(0, y0 - 1):y0 + 2], "\n    expected:", exp[y0, max(0, x0 - 2):x0 + 3],
                  " got:", cur[y0, max(0, x0 - 2):x0 + 3])
    if (frames[0][0] == frames[0][0].flat[0]).all():
        print("  WARNING: initial grid is uniform (reseed did not happen?)")
        bad += 1
    print("PASS" if bad == 0 else "FAIL")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else "ca_frames.txt"))
