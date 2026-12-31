"""Load geometry-engine programs (gp/*.gpa) into the board through the program port (src/geng.v: GP_ADDR 63,
GP_DATA_LO 81, GP_DATA_HI 82, written in order). The brain loads its programs from its own tables
(tools/gen_gp_tables.py); this command line is for development only and needs a serial link to the board.

    python tools/gp_load.py gp/water2.gpa gp/mirror.gpa [--set P0=120 P16=960] [--off]

Programs are gp_asm.py assembly with entry labels `frame:`, `row:`, `line:` (each a contiguous region up to
the next entry label; any may be missing) and directives:
    .p N value      parameter P<N>'s value (16 bits; --set overrides)
    .rows           the row fetch on (else the compositor's rows)
    .table i v ...  table words from index i on (TBL)
    .use NAME       the snippet gp/_NAME.inc, inlined here (its labels made unique per use)
    .walk N lo hi step   the director random-walks P<N> within lo .. hi, at most step a frame (host_gp.py)

Composition: several programs (normally one row program and one column program) are chained per event: every
END in one program's frame / row / line region becomes a jump to the next program's handler for that event.
Conventions (wiki: Geometry-Engine): row programs use P0 .. P15 (P15 their amount, 0 = plain .. 256),
m0 .. m15, and own the row outputs and the light; column programs P16 .. P31 (P31 the amount), m16 .. m31,
and own the column outputs. The registers are scratch within an event.
--off stops the engine (the display back to the compositor, plain columns).
"""
import argparse
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gp_asm import assemble_full, const_expr  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GP_DIR = os.path.join(ROOT, "gp")
GP_ADDR, GP_LO, GP_HI = 63, 81, 82
A_TABLE, A_PARAM, A_ENTRY, A_CTL = 768, 1024, 1056, 1059   # (768-word programs)
EVENTS = ("frame", "row", "line")


def read_walks(path):
    """-> [(n, lo, hi, step)] from the .walk directives"""
    out = []
    for ln in open(path, encoding="utf-8"):
        t = ln.split(";")[0].split()
        if t and t[0] == ".walk":
            out.append(tuple(const_expr(x) for x in t[1:5]))   # (expressions: no spaces)
    return out


def _snippet(name, k):
    """the snippet's lines, its labels suffixed _u<k>"""
    src = [l.rstrip("\n") for l in open(os.path.join(GP_DIR, f"_{name}.inc"), encoding="utf-8")]
    labs = set()
    for l in src:
        labs |= set(_labels_of(l)[0])
    out = []
    for l in src:
        code, sep, com = l.partition(";")
        for lab in labs:
            code = re.sub(r"\b" + re.escape(lab) + r"\b", f"{lab}_u{k}", code)
        out.append(code + sep + com)
    return out


def read_prog(path):
    """-> (source lines without directives, params, table, rows)"""
    lines, params, table, rows = [], {}, {}, False
    uses = 0
    for ln in open(path, encoding="utf-8"):
        t = ln.split(";")[0].strip()
        if t.startswith(".p "):
            _, n, v = t.split()[:3]
            params[int(n)] = const_expr(v) & 0xFFFF
        elif t == ".rows":
            rows = True
        elif t.startswith(".table "):
            f = t.split()[1:]
            for k, v in enumerate(f[1:]):
                table[const_expr(f[0]) + k] = const_expr(v) & 0xFFFF
        elif t.startswith(".use "):
            lines += _snippet(t.split()[1], uses)
            uses += 1
        elif t.startswith(".walk "):
            pass
        else:
            lines.append(ln.rstrip("\n"))
    return lines, params, table, rows


def _labels_of(line):
    t = line.split(";")[0]
    out = []
    while ":" in t:
        l, t = t.split(":", 1)
        out.append(l.strip())
    return out, t.strip()


def compose(progs):
    """progs: list of source-line lists -> one source text (labels prefixed p0_, p1_ ..; ENDs chained)"""
    out = []
    has = [set() for _ in progs]
    for i, lines in enumerate(progs):
        for ln in lines:
            labs, _ = _labels_of(ln)
            has[i] |= {l for l in labs if l in EVENTS}
    for i, lines in enumerate(progs):
        names = set()
        for ln in lines:
            names |= set(_labels_of(ln)[0])
        region = None
        for ln in lines:
            labs, ins = _labels_of(ln)
            for l in labs:
                if l in EVENTS:
                    region = l
            pre = "".join(f"p{i}_{l}: " for l in labs)
            if ins:
                mn = ins.split()[0].upper()
                if mn == "END" and region:
                    nxt = next((j for j in range(i + 1, len(progs)) if region in has[j]), None)
                    ins = f"JMP p{nxt}_{region}" if nxt is not None else "END"
                elif mn in ("BLT", "BGE", "BEQ", "BNE", "JMP", "CALL"):
                    head, _, last = ins.rpartition(",") if "," in ins else (ins.split()[0], " ", ins.split()[1])
                    tgt = last.strip()
                    if tgt in names:
                        ins = (f"{head}, p{i}_{tgt}" if "," in ins else f"{mn} p{i}_{tgt}")
            out.append(pre + ins)
    return "\n".join(out), [{e for e in EVENTS if e in has[i]} for i in range(len(progs))]


def words_of(path):
    """a program's words alone"""
    from gp_asm import assemble_full
    return len(assemble_full("\n".join(read_prog(path)[0]))[0])


def build(paths):
    """-> (words, entries, params, table, rows)"""
    progs, params, table, rows = [], {}, {}, False
    for p in paths:
        lines, pp, tt, rr = read_prog(p)
        progs.append(lines); params.update(pp); table.update(tt); rows |= rr
    text, has = compose(progs)
    words, lab = assemble_full(text)
    end = len(words)
    words.append(28 << 27)                                   # (a shared END for missing entries)
    ent = {}
    for e in EVENTS:
        first = next((i for i in range(len(progs)) if e in has[i]), None)
        ent[e] = lab[f"p{first}_{e}"] if first is not None else end
    if len(words) > 768:
        raise ValueError(f"composed program is {len(words)} words (> 768)")
    return words, ent, params, table, rows


def put(b, addr, data):
    b.write(GP_ADDR, addr)
    b.write(GP_LO, data & 0xFFFF)
    b.write(GP_HI, (data >> 16) & 0xFFFF)


def put_params(b, params):
    """parameters, in runs of consecutive numbers (the address steps: two writes a word)"""
    last = None
    for n, v in sorted(params.items()):
        if last is None or n != last + 1:
            b.write(GP_ADDR, A_PARAM + n)
        b.write(GP_LO, v & 0xFFFF)
        b.write(GP_HI, 0)
        last = n


def load(b, paths, sets=None, run=True):
    words, ent, params, table, rows = build(paths)
    params.update(sets or {})
    put(b, A_CTL, 0)                                          # stopped while it loads
    b.write(GP_ADDR, 0)
    for w in words:
        b.write(GP_LO, w & 0xFFFF)
        b.write(GP_HI, w >> 16)
    if table:
        lo = min(table)                                       # (written whole from its first index)
        b.write(GP_ADDR, A_TABLE + lo)
        for i in range(lo, max(table) + 1):
            b.write(GP_LO, table.get(i, 0)); b.write(GP_HI, 0)
    put_params(b, params)
    put(b, A_ENTRY, ent["frame"]); put(b, A_ENTRY + 1, ent["row"]); put(b, A_ENTRY + 2, ent["line"])
    if run:
        put(b, A_CTL, 1 | (2 if rows else 0))
    return len(words), ent, rows, params


# ---- the director's own loading (host_gp.py; gp_dir.c the same): the row program at 0, the column program right below
# the shared END at 767, so either can be replaced while the other runs (swap_rows.gpa, swap_cols.gpa between them)
END_AT = 767
END, JMP = 28 << 27, 27 << 27


def is_branch(w):
    op = w >> 27
    return 23 <= op <= 27 or op == 29


def module(name):
    """-> dict(words, region: each word's event (3 none), entry: -1 none, params, rows, table)"""
    lines, params, table, rows = read_prog(os.path.join(GP_DIR, name + ".gpa"))
    words, labels = assemble_full("\n".join(lines))
    region, reg = [], 3
    for ln in lines:
        labs, ins = _labels_of(ln)
        for l in labs:
            if l in EVENTS:
                reg = EVENTS.index(l)
        if ins:
            region += [reg] * (2 if ins.split()[0].upper() == "LDI" and len(assemble_full(ins)[0]) == 2 else 1)
    assert len(region) == len(words), name
    return dict(words=words, region=region, entry=[labels.get(e, -1) for e in EVENTS], params=params, rows=rows, table=table)


def handlers(m, base):
    """the program's handlers when it sits at base (-1 none)"""
    return [base + e if e >= 0 else -1 for e in m["entry"]]


def jump(t):
    """a word that goes on to handler t, or ends the event"""
    return JMP | t if t >= 0 else END


def place(m, base, nxt=None, old=None, new=None):
    """the module's words for base: branches moved, the ENDs jumping on to nxt's handlers (a row program's: the
    column program's), a stand-in's targets 1000 .. filled in (old's, new's, nxt's handlers; none: the shared END)"""
    out = []
    for w, reg in zip(m["words"], m["region"]):
        if is_branch(w):
            t = w & 0x3FF
            if t >= 1000:
                h = (old, new, nxt)[(t - 1000) >> 2][t & 3]
                w = (w & ~0x3FF) | (h if h >= 0 else END_AT)
            else:
                w = (w & ~0x3FF) | (t + base)
        elif w == END and nxt and reg < 3:
            w = jump(nxt[reg])
        out.append(w)
    return out


def put_words(b, at, words):
    b.write(GP_ADDR, at)
    for w in words:
        b.write(GP_LO, w & 0xFFFF)
        b.write(GP_HI, w >> 16)


def put_table(b, table, skip=None):
    """a program's table, whole from its first index; skip: the word to leave alone"""
    run = None
    for i in range(min(table), max(table) + 1) if table else ():
        if i == skip:
            run = None
            continue
        if run is None:
            b.write(GP_ADDR, A_TABLE + i)
        run = i
        b.write(GP_LO, table.get(i, 0))
        b.write(GP_HI, 0)


def load_pair(b, R, C, params):
    """stop the engine and load the two modules (both plain on the screen: the stop does not show). FRAME alone is
    entered: a ROW or a LINE before the program's first FRAME would run on what the old one left (the rest of that
    frame a single picture row); start_pair, once a frame has started, enters them"""
    cb = END_AT - len(C["words"])
    hc = handlers(C, cb)
    put(b, A_CTL, 0)
    put_words(b, 0, place(R, 0, hc))
    put_words(b, cb, place(C, cb) + [END])
    put_table(b, R["table"] or C["table"])
    put_params(b, {**R["params"], **C["params"], **params})
    for e in range(3):
        put(b, A_ENTRY + e, END_AT if e else entry_of(R, hc, e))


def entry_of(R, hc, e):
    return R["entry"][e] if R["entry"][e] >= 0 else hc[e] if hc[e] >= 0 else END_AT


def start_pair(b, R, C):
    """load_pair's second half: the first FRAME has run, ROW and LINE follow; then the row fetch"""
    hc = handlers(C, END_AT - len(C["words"]))
    for e in (1, 2):
        put(b, A_ENTRY + e, entry_of(R, hc, e))
    put(b, A_CTL, 1 | (2 if R["rows"] or C["rows"] else 0))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("programs", nargs="*")
    ap.add_argument("--set", nargs="*", default=[], help="P<n>=value ...")
    ap.add_argument("--off", action="store_true")
    a = ap.parse_args()
    import ctl
    b = ctl.Board()
    if a.off or not a.programs:
        put(b, A_CTL, 0)
        print("engine off")
        return
    sets = {}
    for s in a.set:
        k, v = s.split("=")
        sets[int(k.strip().upper().lstrip("P"))] = int(v, 0) & 0xFFFF
    n, ent, rows, _ = load(b, a.programs, sets)
    print(f"{' + '.join(a.programs)}: {n} words, entries {ent}, rows {'on' if rows else 'off'}")


if __name__ == "__main__":
    main()
