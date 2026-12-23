"""Generate firmware/bl616_brain/gp_tables.h: the geometry-engine programs (gp/*.gpa) as relocatable modules
for the BL616 brain's director (gp_dir.c, as tools/host_gp.py): each program's words, the handler region of
every word (frame / row / line), its entries, parameter defaults, row-fetch flag and table; and the old
display fields the director reads. The brain composes a row + column program at run time (branches moved,
the row program's ENDs jumping on to the column program's handlers) -- checked here, for every pair, against
tools/gp_load.py's composition.

    python tools/gen_gp_tables.py                  (NV_VIDEO=lcd: the LCD build's gp_tables_lcd.h)
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import regfields  # noqa: E402
import gp_load  # noqa: E402
import gp_asm  # noqa: E402
from gp_asm import assemble_full  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "firmware", "bl616_brain",                       # (NV_VIDEO=lcd: the LCD build's, gp_dir.c
                   "gp_tables_lcd.h" if gp_asm.SYMS["W"] != 1920 else "gp_tables.h")   #  includes it with NV_LCD)
from host_gp import ROWS, COLS, FAMILY, WALKS, MUSIC_ONLY, CALM_ONLY, CALM_E, CALM_KEEP, CL_WRITERS, SOLO_ROWS, NO_PAIRS, pair_ok  # noqa: E402
OLD_ROWS = ["rows_plain", "water", "floor", "drum", "tiles"]       # the old fields' choices (host_gp.targets)
OLD_COLS = ["cols_plain", "mirror"]
FIELDS = ["dr_mode", "dr_kind", "mirror", "m7_out", "m7_tilt", "dr_speed", "dr_axis", "dr_side", "dr_ripple",
          "dr_ripple_len", "dr_dark", "m7_horizon", "dr_depth", "dr_corridor", "dr_travel", "m7_cap", "mirror_strip",
          "mirror_tilt", "mirror_tilt_dir", "mirror_axis", "mirror_phase", "mirror_shift", "mirror_wave",
          "mirror_wave_freq", "mirror_phase_amp", "mirror_phase_period", "mirror_phase_shape", "mirror_phase_scroll",
          "fb_enable"]
END, JMP = 28, 27


def module(name):
    """-> dict(words, region, entry, params, rows, table)"""
    lines, params, table, rows = gp_load.read_prog(os.path.join(gp_load.GP_DIR, name + ".gpa"))
    text = "\n".join(lines)
    words, labels = assemble_full(text)
    region, reg, idx = [], 3, 0
    for ln in lines:
        labs, ins = gp_load._labels_of(ln)
        for l in labs:
            if l in gp_load.EVENTS:
                reg = gp_load.EVENTS.index(l)
        if ins:
            n = 2 if ins.split()[0].upper() == "LDI" and len(assemble_full(ins)[0]) == 2 else 1
            region += [reg] * n
            idx += n
    assert idx == len(words), name
    entry = [labels.get(e, -1) for e in gp_load.EVENTS]
    return dict(words=words, region=region, entry=entry, params=params, rows=rows, table=table)


def compose_rt(row, col):
    """the runtime composition (gp_dir.c): -> (words, entries)"""
    base = len(row["words"])
    out = []
    for i, w in enumerate(row["words"]):
        op = w >> 27
        if 23 <= op <= 27 or op == 29:
            w = (w & ~0x3FF) | ((w + 0) & 0x3FF)              # (row program at 0: targets unchanged)
        if op == END and row["region"][i] < 3 and col["entry"][row["region"][i]] >= 0:
            w = (JMP << 27) | ((base + col["entry"][row["region"][i]]) & 0x3FF)
        out.append(w)
    for w in col["words"]:
        op = w >> 27
        if 23 <= op <= 27 or op == 29:                  # (branches and CALL)
            w = (w & ~0x3FF) | ((w + base) & 0x3FF)
        out.append(w)
    end = len(out)
    out.append(END << 27)
    ent = [row["entry"][e] if row["entry"][e] >= 0 else (base + col["entry"][e] if col["entry"][e] >= 0 else end)
           for e in range(3)]
    return out, ent


def is_branch(w):
    op = w >> 27
    return 23 <= op <= 27 or op == 29


def rel_words(words):
    """branch / CALL targets relative to the word's own index (gp_dir.c's load adds the index back): shared
    snippets then pack the same wherever they sit"""
    return [(w & ~0x3FF) | ((w - i) & 0x3FF) if is_branch(w) else w for i, w in enumerate(words)]


def _nb(x):
    return 0 if x == 0 else 1 if x < 0x100 else 2 if x < 0x10000 else 3


def _lit(w):
    """a literal word -> bytes: a head byte (class << 5 | op), rd / ra, then the 19-bit rb / imm field in 0..3
    bytes (big-endian), as is (classes 0..3) or rotated imm << 4 | rb (classes 4..6), whichever is shorter"""
    f = w & 0x7FFFF
    y = ((f & 0x7FFF) << 4) | (f >> 15)
    c, x = (_nb(f), f) if _nb(f) <= _nb(y) else (3 + _nb(y), y)
    nb = c - 3 if c > 3 else c
    return bytes([(c << 5) | (w >> 27), (w >> 19) & 0xFF]) + x.to_bytes(nb, "big")


def _match(off, ln):
    """a copy of ln (2 .. 33) words from off back: 0xE0 | ln - 2, then off in one byte (< 128) or two"""
    return bytes([0xE0 | (ln - 2)]) + (bytes([off]) if off < 128 else bytes([0x80 | off >> 8, off & 0xFF]))


def pack_words(seq):
    """LZ over 32-bit words (the cheapest parse: dynamic programming over every match)"""
    n = len(seq)
    cost, choice, cands, idx = [0] * (n + 1), [None] * n, [[] for _ in range(n)], {}
    for i in range(n - 1):
        for j in idx.get((seq[i], seq[i + 1]), []):
            k = 0
            while i + k < n and k < 33 and seq[j + k] == seq[i + k]:
                k += 1
            cands[i].append((i - j, k))
        idx.setdefault((seq[i], seq[i + 1]), []).append(i)
    for i in range(n - 1, -1, -1):
        best, ch = len(_lit(seq[i])) + cost[i + 1], None
        for off, k in cands[i]:
            assert off < 0x8000
            for ln in range(2, k + 1):
                c = len(_match(off, ln)) + cost[i + ln]
                if c < best:
                    best, ch = c, (off, ln)
        cost[i], choice[i] = best, ch
    out, i = bytearray(), 0
    while i < n:
        if choice[i]:
            out += _match(*choice[i])
            i += choice[i][1]
        else:
            out += _lit(seq[i])
            i += 1
    return bytes(out)


def unpack_words(z, n):
    """gp_dir.c's unpack (the check)"""
    o, p = [], 0
    while len(o) < n:
        h = z[p]; p += 1
        if h >= 0xE0:
            off = z[p]; p += 1
            if off & 0x80:
                off = (off & 0x7F) << 8 | z[p]; p += 1
            for _ in range((h & 31) + 2):
                o.append(o[-off])
        else:
            c = h >> 5
            nb = c - 3 if c > 3 else c
            w = (h & 31) << 27 | z[p] << 19
            x = int.from_bytes(z[p + 1:p + 1 + nb], "big")
            p += 1 + nb
            if c > 3:
                x = (x >> 4) | (x & 15) << 15
            o.append(w | x)
    assert p == len(z)
    return o


def delta2_bytes(vals):
    """a smooth 16-bit table -> its second differences as zigzag LEB128 bytes (mathf.c's nv_undelta2 unpacks
    it)"""
    out, pv, pd = bytearray(), 0, 0
    for x in vals:
        d = x - pv
        dd, pv, pd = d - pd, x, d
        u = 2 * dd if dd >= 0 else -2 * dd - 1
        while True:
            out.append((u & 127) | (128 if u >> 7 else 0))
            u >>= 7
            if not u:
                break
    v = d = 0                                              # (the check: nv_undelta2)
    p, back = 0, []
    while len(back) < len(vals):
        u = s = 0
        while True:
            b = out[p]; p += 1
            u |= (b & 127) << s; s += 7
            if not b & 128:
                break
        d += (u >> 1) ^ -(u & 1)
        v += d
        back.append(v & 0xFFFF)
    assert back == [x & 0xFFFF for x in vals] and p == len(out)
    return bytes(out)


def main():
    mods = {n: module(n) for n in ROWS + COLS}
    for r in ROWS:                                           # the runtime composition = gp_load's
        for c in COLS:
            if not pair_ok(r, c):
                continue                                     # (never composed: the director never pairs them)
            w, ent = compose_rt(mods[r], mods[c])
            w2, ent2, _, _, _ = gp_load.build([gp_load.os.path.join(gp_load.GP_DIR, r + ".gpa"),
                                               gp_load.os.path.join(gp_load.GP_DIR, c + ".gpa")])
            assert w == w2 and ent == [ent2[e] for e in gp_load.EVENTS], f"composition differs: {r} + {c}"
            assert len(w) <= 768
    L = ["// Generated by tools/gen_gp_tables.py from gp/*.gpa -- regenerate, don't edit.",
         "// The geometry-engine programs as relocatable modules (gp_dir.c composes a row + column program).",
         "#pragma once", "#include <stdint.h>", "",
         "typedef struct { uint16_t w, n; int16_t entry[3]; uint8_t rows;   // w: its first word in GPZ unpacked; (a word's handler: the entry at or before it)",
         "                 uint8_t p, np, t0, t1, k, nwalk; uint16_t table_n; } gp_mod_t;   // GPPN / GPPV[p ..], GPH[t0], GPH[t1] (its second half), GPK[k ..]",
         "                                                                   // (walk: {n, lo, hi, step})",
         "typedef struct { uint8_t reg, sh, wd, sgn; } gp_field_t;", ""]
    L += [f"enum {{ {', '.join(f'GP_{n.upper()}' for n in ROWS + COLS)}, GP_NPROG }};", ""]
    L += [f"enum {{ {', '.join(f'GO_{n.upper()}' for n in OLD_ROWS + OLD_COLS)} }};   // the families the drift fields choose (host_gp.targets)"]
    L.append(f"static const uint8_t GP_FAMN[{len(OLD_ROWS + OLD_COLS)}] = {{" + ", ".join(str(len(FAMILY[n])) for n in OLD_ROWS + OLD_COLS) + "};")
    L.append(f"static const uint8_t GP_FAM[{len(OLD_ROWS + OLD_COLS)}][{max(len(v) for v in FAMILY.values())}] = {{")
    for n in OLD_ROWS + OLD_COLS:
        L.append("    {" + ", ".join(f"GP_{x.upper()}" for x in FAMILY[n]) + f"}},   // {n}")
    L += ["};", ""]
    L.append("static const uint8_t GP_MUSIC_ONLY[GP_NPROG] = {" + ", ".join("1" if n in MUSIC_ONLY else "0" for n in ROWS + COLS)
             + "};   // nothing without music: not drawn in silence")
    L.append("static const uint8_t GP_CALM_ONLY[GP_NPROG] = {" + ", ".join("1" if n in CALM_ONLY else "0" for n in ROWS + COLS)
             + f"}};   // drawn only in calm chapters (energy < {CALM_E}; kept on until {CALM_KEEP})")
    L.append(f"#define GP_CALM_E {CALM_E}")
    L.append(f"#define GP_CALM_KEEP {CALM_KEEP}")
    L.append("static const uint8_t GP_CLW[GP_NPROG] = {" + ", ".join("1" if n in CL_WRITERS else "0" for n in ROWS + COLS)
             + "};   // writes the column list: never a row and a column one together")
    L.append("static const uint8_t GP_SOLO[GP_NPROG] = {" + ", ".join("1" if n in SOLO_ROWS else "0" for n in ROWS + COLS)
             + "};   // a row program only with cols_plain (its lines' time)")
    L.append("static const uint8_t GP_NOPAIR[GP_NPROG] = {" + ", ".join(str(sum(1 << i for i, c in enumerate(COLS) if (n, c) in NO_PAIRS)) for n in ROWS + COLS)
             + "};   // a row program's column programs judged out (bit: the column program's index - GP_COLS_PLAIN)")
    L += [f"enum {{ {', '.join(f'GF_{n.upper()}' for n in FIELDS)}, GF_N }};"]
    L.append("static const gp_field_t GP_FIELD[GF_N] = {")
    for n in FIELDS:
        reg, sh, wd, lo, hi, _ = regfields.FIELDS[n]
        L.append(f"    {{{reg}, {sh}, {wd}, {1 if lo < 0 else 0}}},   // {n}")
    L += ["};", ""]
    pn, pv, wk_all, poff, koff = [], [], [], {}, {}       # (every program's parameters and walks in one array each)
    for n in ROWS + COLS:
        m = mods[n]
        for i, rg in enumerate(m["region"]):                # (the regions are the stretches from each entry: gp_dir.c)
            before = [e for e in range(3) if 0 <= m["entry"][e] <= i]
            assert rg == (max(before, key=lambda e: m["entry"][e]) if before else 3), (n, i)
        poff[n], koff[n] = len(pn), len(wk_all)
        for k, v in sorted(m["params"].items()):
            pn.append(k)
            pv.append(v)
        for w in WALKS[n]:                                 # (the BL616's director walks in int16: a wider range
            assert all(-32768 <= x <= 32767 for x in w), f"{n}: walk {w} outside 16 bits"   #  would overflow there)
            wk_all.append(w)
    assert len(pn) < 256 and len(wk_all) < 256
    L.append(f"static const uint8_t GPPN[{len(pn)}] = {{" + ", ".join(map(str, pn)) + "};")
    L.append(f"static const uint16_t GPPV[{len(pv)}] = {{" + ", ".join(map(str, pv)) + "};")
    L.append(f"static const int16_t GPK[{len(wk_all)}][4] = {{" + ", ".join("{" + ", ".join(map(str, w)) + "}" for w in wk_all) + "};")
    # the tables in 128-word halves, each distinct half stored once (the drum and the glass rod share asin)
    halves, tref = [], {}
    for n in ROWS + COLS:
        m = mods[n]
        if m["table"]:
            assert min(m["table"]) == 0
            tn = max(m["table"]) + 1
            vals = [m["table"].get(i, 0) for i in range(tn)]
            refs = []
            for h in range(0, tn, 128):
                part = tuple(vals[h:h + 128]) + (0,) * max(0, h + 128 - tn)   # (a short last half: zeros, never read)
                if part not in halves:
                    halves.append(part)
                refs.append(halves.index(part))
            tref[n] = (refs, tn)
    hz = delta2_bytes([v for part in halves for v in part])            # (smooth: packed; gp_dir.c unpacks them)
    L += [f"#define GP_NHALF {len(halves)}", f"static const uint8_t GPHZ[{len(hz)}] = {{   // GPH[GP_NHALF][128], packed"]
    L += ["    " + ", ".join(str(b) for b in hz[i:i + 32]) + "," for i in range(0, len(hz), 32)]
    L.append("};")
    # the words: every program's, in this order, branch targets relative, packed (gp_dir.c unpacks them at start)
    seq, off = [], {}
    for n in ROWS + COLS:
        off[n] = len(seq)
        seq += rel_words(mods[n]["words"])
    z = pack_words(seq)
    assert unpack_words(z, len(seq)) == seq
    L += ["", f"#define GP_NWORDS {len(seq)}", f"static const uint8_t GPZ[{len(z)}] = {{   // {4 * len(seq)} bytes of words, packed"]
    L += ["    " + ", ".join(str(b) for b in z[i:i + 32]) + "," for i in range(0, len(z), 32)]
    L += ["};", "", "static const gp_mod_t GP_MOD[GP_NPROG] = {"]
    for n in ROWS + COLS:
        m = mods[n]
        refs, tn = tref.get(n, ([0], 0))
        L.append(f"    {{{off[n]}, {len(m['words'])}, {{{', '.join(map(str, m['entry']))}}}, {1 if m['rows'] else 0}, "
                 f"{poff[n]}, {len(m['params'])}, {refs[0]}, {refs[1] if len(refs) > 1 else 0}, {koff[n]}, {len(WALKS[n])}, {tn}}},")
    L += ["};", "", f"#define GP_MAX_NWALK {max(len(WALKS[n]) for n in ROWS + COLS)}   // (gp_dir.h GPD_MAXWALK must hold it)", ""]
    with open(OUT, "w", newline="\n") as f:
        f.write("\n".join(L))
    size = sum(len(m["words"]) * 4 + len(m["params"]) * 3 + len(m["table"]) * 2 for m in mods.values())
    print(f"wrote {OUT}: {len(mods)} programs, ~{size} bytes; runtime composition = gp_load for all {sum(1 for r in ROWS for c in COLS if pair_ok(r, c))} pairs")


if __name__ == "__main__":
    main()
