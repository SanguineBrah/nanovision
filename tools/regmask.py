"""Regenerate REG_MASK in src/top.v: the bits each control register really has.

Every rg[...] use in top.v contributes its bits (a whole-word use keeps all 16). Bits no logic uses read back as 0 and cost no
flip-flops. Also lists the tools/regfields.py fields with no FPGA bits: settings only the brain
reads (drift, modulation routes, the governor, mirror and display fields). A field meant for the
FPGA showing up there means top.v does not use it yet.
Run after adding or widening a register field:

    .venv\\Scripts\\python tools\\regmask.py [-v]
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
from regfields import FIELDS  # noqa: E402
from comment_guard import strip_c  # noqa: E402

def main():
    path = os.path.join(ROOT, "src", "top.v")
    raw = open(path, newline="").read()
    nl = "\r\n" if "\r\n" in raw else "\n"
    top = raw.replace("\r\n", "\n")
    consts = {m[1]: int(m[2]) for m in re.finditer(r"\b(R_[A-Z0-9_]+)\s*=\s*(\d+)", top)}
    nregs = int(re.search(r"localparam NREGS = (\d+)", top)[1])
    used = [0] * nregs

    def addr(expr):
        for k, v in sorted(consts.items(), key=lambda kv: -len(kv[0])):
            expr = expr.replace(k, str(v))
        return eval(expr)  # noqa: S307 -- constant arithmetic from our own source

    code = strip_c(top)                                  # (uses in comments don't count)
    for m in re.finditer(r"rg\[([^\]]+)\](\[(\d+)(?::(\d+))?\])?", code):
        if "rti" in m[1] or m[1] in ("ri", "..."):
            continue
        a = addr(m[1])
        if m[2] is None:
            used[a] = 0xFFFF
        else:
            hi, lo = int(m[3]), int(m[4]) if m[4] else int(m[3])
            used[a] |= ((1 << (hi - lo + 1)) - 1) << lo
    brain_only = [name for name, (reg, sh, w, *_) in FIELDS.items() if (((1 << w) - 1) << sh) & ~used[reg]]
    if "-v" in sys.argv:
        for name in brain_only:
            reg, sh, w = FIELDS[name][:3]
            print(f"  {name} (register {reg}, bits {((1 << w) - 1) << sh:04x}): no FPGA bits")
    words = ", ".join(f"16'h{used[i]:04x}" for i in reversed(range(nregs)))
    new, n = re.subn(r"localparam \[16\*NREGS-1:0\] REG_MASK = \{[^}]*\};",
                     f"localparam [16*NREGS-1:0] REG_MASK = {{{words}}};", top)
    if n != 1:
        raise SystemExit("REG_MASK not found in top.v")
    if new != top:
        open(path, "w", newline="").write(new.replace("\n", nl))
        print("REG_MASK updated")
    else:
        print("REG_MASK up to date")
    print(f"{sum(bin(u).count('1') for u in used)} of {16 * nregs} register bits kept; "
          f"{len(brain_only)} fields have no FPGA bits (brain only; -v lists them)")


if __name__ == "__main__":
    main()
