"""src/gp.v against tools/gp_asm.py (instruction-accurate): random programs (every instruction, loops, runaways
that hit the 4096-instruction limit), random tables and parameters, and a directed program; the full state
after every event compared.

    .venv\\Scripts\\python tools\\test_gp.py [--programs 30] [--events 12] [--seed 1]
"""
import argparse
import shutil
import os
import random
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_gp_progs import G  # noqa: E402
from gp_asm import GP, assemble, word  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT_IDX = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 16, 17, 18, 19, 20, 21, 22, 23, 24]
RESET_OUT = {0: 0, 1: 65536, 2: 0, 3: 0, 4: 0, 5: 0, 6: 0, 7: 256, 8: 0, 9: 0, 16: 0, 17: 0, 18: 65536, 19: 0, 20: 3, 21: 0, 22: 0, 23: 0, 24: 0}

DIRECTED = """
; frame: a camera that glides; row: a mirror about P0; line: start / step from P1, P2
frame:  LD r1, 0
        IN r2, P3
        ADD r1, r1, r2
        ST 0, r1
        END
row:    IN r3, ROW
        IN r4, P0
        BLT r3, r4, plain
        SUB r5, r4, r3
        ADD r5, r5, r4
        OUT SRCROW, r5
        LDI r6, 192
        OUT U0, r6
        END
plain:  OUT SRCROW, r3
        LDI r6, 255
        OUT DVC, r6
        END
line:   IN r7, Y
        IN r8, P1
        MUL r9, r7, r8, 4
        LD r10, 0
        ADD r9, r9, r10
        OUT START, r9
        IN r11, P2
        LDI r12, 1
        SHL r12, r12, 16
        DIV r13, r12, r11, 8
        OUT DU, r13
        SIN r14, r9
        OUT SHIFT, r14
        TBL r15, r7
        OUT S0, r15
        IN r1, RAND
        OUT DS, r1
        END
"""


def rand_prog(rng, n):
    ops = ["LDI", "LUI", "ADD", "SUB", "ADDI", "AND", "OR", "XOR", "SHL", "SHR", "SAR", "MIN", "MAX", "ABS",
           "MUL", "DIV", "SIN", "TBL", "IN", "OUT", "LD", "ST", "BLT", "BGE", "BEQ", "BNE", "JMP", "NOP", "CALL", "RET", "CLM"]
    w = []
    for i in range(n - 1):
        o = rng.choice(ops)
        R = lambda: rng.randrange(16)
        imm = rng.randrange(1 << 15)
        if o in ("BLT", "BGE", "BEQ", "BNE", "JMP", "CALL"):
            imm = rng.randrange(n) if rng.random() < 0.3 else min(n - 1, i + 1 + rng.randrange(4))   # mostly forward
        if o == "IN":
            imm = rng.choice([rng.randrange(12), 32 + rng.randrange(32), rng.randrange(64)])
        if o == "OUT":
            imm = rng.choice(OUT_IDX + [42, 43, 43, rng.randrange(32)])   # (42 / 43: table pointer / write)
        if o in ("MUL", "DIV", "SHL", "SHR", "SAR"):
            imm = rng.randrange(32)
        from gp_asm import OPS
        w.append(word(OPS[o], R(), R(), R(), imm))
    w.append(word(28))
    return w


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--programs", type=int, default=30)
    ap.add_argument("--events", type=int, default=12)
    ap.add_argument("--seed", type=int, default=1)
    a = ap.parse_args()
    rng = random.Random(a.seed)
    stim, expect, mclk = [], [], []
    gp = G()                                    # (check_gp_progs's: the clocks too)
    gp.strict = False                           # (random programs: runaways are expected, the RTL cuts them the same)
    def write(addr, data):
        stim.append(f"W {addr} {data}")
        if addr < 768:
            gp.prog[addr] = data
        elif addr < 1024:
            gp.table[addr - 768] = data & 0xFFFF
        elif addr < 1056:
            gp.p[addr - 1024] = data & 0xFFFF
        elif addr == 1056:
            gp.entry["FRAME"] = data & 1023
        elif addr == 1057:
            gp.entry["ROW"] = data & 1023
        elif addr == 1058:
            gp.entry["LINE"] = data & 1023
    progs = []
    dw = assemble(DIRECTED)
    lab = {"frame": 0}
    progs.append((dw, (0, DIRECTED.split("row:")[0].count("\n") - 2, 0)))
    for _ in range(a.programs):
        n = rng.randrange(8, 740)          # (programs past 512 words: the 10-bit pc)
        progs.append((rand_prog(rng, n), (0, rng.randrange(n), rng.randrange(n))))
    write(1059, 1)
    for pi, (words, ent) in enumerate(progs):
        if pi == 0:          # the directed program's entries by its labels
            txt = [ln.split(";")[0].strip() for ln in DIRECTED.splitlines()]
            txt = [t for t in txt if t]
            idx, labels = 0, {}
            for t in txt:
                while ":" in t:
                    l, t = t.split(":", 1); labels[l.strip()] = idx; t = t.strip()
                if t:
                    idx += 1
            ent = (labels["frame"], labels["row"], labels["line"])
        for i, w in enumerate(words):
            write(i, w)
        for i in range(256):
            if pi == 0 or rng.random() < 0.3:
                write(768 + i, (i * 257 if pi == 0 else rng.randrange(65536)))
        for i in range(32):
            write(1024 + i, rng.randrange(65536) if pi else [140, 3, 2000, 5][i] if i < 4 else 0)
        write(1056, ent[0]); write(1057, ent[1]); write(1058, ent[2])
        for e in range(a.events):
            ev = rng.randrange(3)
            ins = {0: rng.randrange(1080), 1: rng.randrange(270), 2: rng.randrange(65536), 4: rng.randrange(256),
                   5: rng.randrange(2), 6: rng.randrange(256), 7: rng.randrange(256), 8: 1920, 9: 270, 10: 480, 11: rng.randrange(2)}
            stim.append("E " + " ".join(map(str, [ev, ins[0], ins[1], ins[2], ins[4], ins[5], ins[6], ins[7], ins[8], ins[9], ins[10], ins[11]])))
            n = gp.run(["FRAME", "ROW", "LINE"][ev], ins)
            mclk.append((gp.clk, n))
            outs = [gp.out[i] & 0xFFFFFF if gp.out[i] is not None else 0 for i in OUT_IDX]
            expect.append([n] + gp.r[:] + gp.m[:] + outs)
    # (the RTL's outputs start at their reset values: start the model's the same way)
    open(os.path.join(ROOT, "sim", "gp_stim.txt"), "w").write("\n".join(stim) + "\n")
    env = dict(os.environ, PATH=os.path.join(ROOT, ".tools", "iv", "mingw64", "bin") + os.pathsep + os.environ["PATH"])
    if not os.path.isdir(os.path.join(ROOT, ".tools")):
        env["PATH"] = os.path.join(os.path.dirname(ROOT), "nanovision", ".tools", "iv", "mingw64", "bin") + os.pathsep + os.environ["PATH"]
    fb = open(os.path.join(ROOT, "src", "feedback.v")).read()          # (turb_sin lives in feedback.v)
    i0 = fb.index("module turb_sin"); i1 = fb.index("endmodule", i0) + len("endmodule")
    open(os.path.join(ROOT, "sim", "_turb_sin.v"), "w").write(fb[i0:i1] + chr(10))
    IV = os.path.join(ROOT, ".tools", "iv", "mingw64", "bin")             # the bundled Icarus, else the PATH
    if not os.path.isdir(IV):
        IV = os.path.dirname(shutil.which("iverilog") or "iverilog")
    r = subprocess.run([os.path.join(IV, "iverilog"), "-g2012", "-o", "sim/tb_gp.vvp", "sim/tb_gp.v", "src/gp.v", "sim/_turb_sin.v"],
                       cwd=ROOT, capture_output=True, text=True, env=env)
    if r.returncode:
        sys.exit(r.stdout + r.stderr)
    subprocess.run([os.path.join(IV, "vvp"), "-n", "sim/tb_gp.vvp"], cwd=ROOT, capture_output=True, text=True, env=env)
    got = [list(map(int, ln.split()[1:])) for ln in open(os.path.join(ROOT, "sim", "gp_out.txt")) if ln.startswith("D")]
    names = ["icount"] + [f"r{i}" for i in range(16)] + [f"m{i}" for i in range(32)] + [f"out{i}" for i in OUT_IDX]
    bad = 0
    for k, (e, g) in enumerate(zip(expect, got)):
        if e != g:
            bad += 1
            if bad <= 5:
                diffs = [(names[i], e[i], g[i]) for i in range(len(e)) if e[i] != g[i]]
                print(f"event {k}: model / RTL differ: {diffs[:6]}")
    print(f"{len(progs)} programs, {len(expect)} events, {len(got)} dumped; events that differ: {bad}")
    rclk = [int(ln.split()[1]) for ln in open(os.path.join(ROOT, "sim", "gp_out.txt")) if ln.startswith("C")]
    offs = sorted({r - m for (m, n), r in zip(mclk, rclk) if n < 4096})     # (the clock model, check_gp_progs's budgets:
    exact = sum(1 for (m, n), r in zip(mclk, rclk) if n < 4096 and r - m == offs[-1])   #  never under the RTL)
    print(f"clock model: the RTL's clocks less the model's over {len(rclk)} events: at most {offs[-1]} ({exact} events), "
          f"at least {offs[0]} (the model only ever over: early-out DIVs)")
    ok = bad == 0 and len(got) == len(expect) and offs[-1] <= 2
    print("PASS" if ok else "FAIL")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
