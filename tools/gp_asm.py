"""Geometry processor (src/gp.v): assembler and instruction-accurate model (wiki: Geometry-Engine).

    from gp_asm import assemble, GP
    words = assemble(open("prog.gpa").read())        # 32-bit program words
    gp = GP(); gp.prog[:len(words)] = words; gp.run("LINE", inputs)

Assembly: one instruction per line, `;` comments, `label:` lines, operands separated by commas.
    LDI r1, -5        LUI r1, 3         ADD r1, r2, r3     ADDI r1, r2, 100
    AND/OR/XOR r1, r2, r3                SHL/SHR/SAR r1, r2, 4
    MIN/MAX r1, r2, r3                   ABS r1, r2
    MUL r1, r2, r3, 8  (r1 = r2 x r3 >> 8)       DIV r1, r2, r3, 16  (r1 = (r2 << 16) / r3)
    SIN r1, r2        TBL r1, r2         IN r1, 32 (or IN r1, P0 / Y / ROW / FRAME / RAND ...)
    OUT START, r1 (or OUT 0, r1)         LD r1, 5          ST 5, r1
    BLT/BGE/BEQ/BNE r1, r2, label        JMP label         END      NOP
Numbers: decimal, 0x.., negative. Registers r0 .. r15.
Mode constants: W, H (the picture in pixels), GW, GH (in cells, W/4 x H/4) and arithmetic on them
(+ - * // << >> and brackets, no spaces needed): LDI r1, W*128   ADDI r2, r2, -GH. They are 1080p
unless NV_VIDEO=lcd (800x480) is in the environment, or set_mode() is called before assembling (NV_VIDEO=hd720: the 720p
build, composed as the HDMI build's 1920 x 1080).
"""
import ast
import os
import re

MODES = {"hdmi": (1920, 1080), "lcd": (800, 480), "hd720": (1920, 1080)}   # (hd720: composed as hdmi, scaled on output)
SYMS = {}


def set_mode(name):
    """The video mode the constants W, H, GW, GH stand for (hdmi: 1920 x 1080 in 4 x 4-pixel cells, lcd: 800 x 480
    in 2 x 2 -- the RTL's `define CELL2; hd720 as hdmi). CELL (pixels a cell, a grid row's
    lines) and CL2 (its log2) are constants too: SHR rY, rY, CL2 turns a line into its row."""
    w, h = MODES[name]
    c = 2 if name == "lcd" else 4
    SYMS.clear()
    SYMS.update(W=w, H=h, GW=w // c, GH=(h + c - 1) // c, CELL=c, CL2=c.bit_length() - 1)


set_mode(os.environ.get("NV_VIDEO", "hdmi"))


def const_expr(t):
    """An integer expression over the mode constants (ValueError if it isn't one)."""
    def ev(n):
        if isinstance(n, ast.Expression):
            return ev(n.body)
        if isinstance(n, ast.Constant) and isinstance(n.value, int):
            return n.value
        if isinstance(n, ast.Name) and n.id in SYMS:
            return SYMS[n.id]
        if isinstance(n, ast.UnaryOp) and isinstance(n.op, (ast.USub, ast.UAdd)):
            return -ev(n.operand) if isinstance(n.op, ast.USub) else ev(n.operand)
        if isinstance(n, ast.BinOp):
            a, b = ev(n.left), ev(n.right)
            ops = {ast.Add: lambda: a + b, ast.Sub: lambda: a - b, ast.Mult: lambda: a * b,
                   ast.FloorDiv: lambda: a // b, ast.LShift: lambda: a << b, ast.RShift: lambda: a >> b}
            if type(n.op) in ops:
                return ops[type(n.op)]()
        raise ValueError(f"not a constant expression: {t}")
    try:
        return ev(ast.parse(t.strip(), mode="eval"))
    except SyntaxError:
        raise ValueError(f"not a constant expression: {t}") from None

OPS = {"NOP": 0, "LDI": 1, "LUI": 2, "ADD": 3, "SUB": 4, "ADDI": 5, "AND": 6, "OR": 7, "XOR": 8, "SHL": 9,
       "SHR": 10, "SAR": 11, "MIN": 12, "MAX": 13, "ABS": 14, "MUL": 15, "DIV": 16, "SIN": 17, "TBL": 18,
       "IN": 19, "OUT": 20, "LD": 21, "ST": 22, "BLT": 23, "BGE": 24, "BEQ": 25, "BNE": 26, "JMP": 27,
       "END": 28, "CALL": 29, "RET": 30, "CLM": 31, "FLM": 31}   # (CALL / RET: one level, the link; CLM m: m -> the column list)
# (inputs 4 .. 7 -- BEATPH, BEAT, LEVEL, BARS -- are tied to 0 in geng.v: no names, so a program can't read them by
#  mistake; the music comes through the parameters: P13 beat phase + pulse, P9 bar phase, P11 level -- host_gp)
INPUTS = {"Y": 0, "ROW": 1, "FRAME": 2, "RAND": 3,
          "WIDTH": 8, "HEIGHT": 9, "PICW": 10, "SAFE": 11, **{f"P{i}": 32 + i for i in range(32)}}
OUTPUTS = {"START": 0, "DU": 1, "DDU": 2, "PERIOD": 3, "FOLD": 4, "S": 5, "SHIFT": 6, "S0": 7, "DS": 8,
           "DDS": 9, "SRCROW": 16, "V0": 16, "U0": 17, "DUC": 18, "DVC": 19, "FETCH": 20, "CW": 21, "CH": 22, "CX": 23, "CY": 24,
           "CL": 40, "FL": 41, "TP": 42, "TW": 43}   # (CL: the column list -- segment lists, wiki: Geometry-Engine)
QSIN = [2, 5, 8, 11, 14, 17, 20, 23, 26, 29, 32, 35, 38, 41, 44, 47, 50, 53, 56, 58, 61, 64, 67, 69, 72, 74,
        77, 79, 82, 84, 86, 89, 91, 93, 95, 97, 99, 101, 103, 105, 106, 108, 110, 111, 113, 114, 115, 117,
        118, 119, 120, 121, 122, 123, 124, 124, 125, 125, 126, 126, 127, 127, 127, 127]
M24 = (1 << 24) - 1


def s24(v):
    v &= M24
    return v - (1 << 24) if v & 0x800000 else v


def word(op, rd=0, ra=0, rb=0, imm=0):
    return (op << 27) | ((rd & 15) << 23) | ((ra & 15) << 19) | ((rb & 15) << 15) | (imm & 0x7FFF)


def assemble(text):
    """Text -> list of 32-bit words (two passes: labels first)."""
    return assemble_full(text)[0]


def assemble_full(text):
    """Text -> (words, labels). LDI of a constant outside -16384 .. 16383 becomes LDI + LUI (any 24 bits)."""
    lines, labels = [], {}
    for ln in text.splitlines():
        ln = ln.split(";")[0].strip()
        if not ln:
            continue
        while ":" in ln:                                   # (labels, possibly before an instruction)
            lab, ln = ln.split(":", 1)
            if lab.strip() in labels:                      # (otherwise a second definition would silently win)
                raise ValueError(f"label defined twice: {lab.strip()}")
            labels[lab.strip()] = len(lines)
            ln = ln.strip()
        if ln:
            mn, _, rest = ln.partition(" ")
            if mn.upper() == "LDI":
                rd, v = [x.strip() for x in rest.split(",")]
                try:
                    val = const_expr(v)
                except ValueError:
                    val = 0                                # (a label)
                if not -16384 <= val <= 16383:
                    lines.append(f"LDI {rd}, {val & 0x7FFF}")   # (the expression already evaluated)
                    lines.append(f"LUI {rd}, {(val >> 15) & 0x1FF}")
                    continue
            lines.append(ln)

    def reg(t):
        m = re.fullmatch(r"r(\d+)", t, re.I)
        if not m or int(m[1]) > 15:
            raise ValueError(f"register expected: {t}")
        return int(m[1])

    def num(t, table=None):
        t = t.strip()
        if table and t.upper() in table:
            return table[t.upper()]
        if t in labels:
            return labels[t]
        return const_expr(t)

    out = []
    for ln in lines:
        mn, _, rest = ln.partition(" ")
        mn = mn.upper()
        a = [x.strip() for x in rest.split(",")] if rest.strip() else []
        op = OPS[mn]
        if mn in ("NOP", "END", "RET"):
            w = word(op)
        elif mn in ("LDI", "LUI"):
            w = word(op, rd=reg(a[0]), imm=num(a[1]))
        elif mn in ("ADD", "SUB", "AND", "OR", "XOR", "MIN", "MAX"):
            w = word(op, rd=reg(a[0]), ra=reg(a[1]), rb=reg(a[2]))
        elif mn in ("ADDI", "SHL", "SHR", "SAR"):
            v = num(a[2])
            if mn == "ADDI" and not -16384 <= v <= 16383:      # (15-bit signed: 16384 would run as -16384)
                raise ValueError(f"ADDI immediate {v} outside -16384 .. 16383: {ln}")
            w = word(op, rd=reg(a[0]), ra=reg(a[1]), imm=v)
        elif mn in ("ABS", "SIN", "TBL"):
            w = word(op, rd=reg(a[0]), ra=reg(a[1]))
        elif mn in ("MUL", "DIV"):
            w = word(op, rd=reg(a[0]), ra=reg(a[1]), rb=reg(a[2]), imm=num(a[3]) if len(a) > 3 else 0)
        elif mn == "IN":
            w = word(op, rd=reg(a[0]), imm=num(a[1], INPUTS))
        elif mn == "OUT":
            w = word(op, ra=reg(a[1]), imm=num(a[0], OUTPUTS))
        elif mn == "LD":
            w = word(op, rd=reg(a[0]), imm=num(a[1]))
        elif mn == "ST":
            w = word(op, ra=reg(a[1]), imm=num(a[0]))
        elif mn in ("BLT", "BGE", "BEQ", "BNE"):
            w = word(op, ra=reg(a[0]), rb=reg(a[1]), imm=num(a[2]))
        elif mn in ("CLM", "FLM"):
            w = word(op, imm=num(a[0]) | (32 if mn == "FLM" else 0))
        elif mn in ("JMP", "CALL"):
            w = word(op, imm=num(a[0]))
        else:
            raise ValueError(mn)
        out.append(w)
    if len(out) > 768:
        raise ValueError("program longer than 768 words")
    return out, labels


def gp_sin(ph):
    ph &= 0xFFFF
    i = (~(ph >> 8) & 63) if ph & 0x4000 else ((ph >> 8) & 63)
    p = QSIN[i] * 255
    return -p if ph & 0x8000 else p


class GP:
    """The processor's architectural state; run() executes one event to END (or a step limit)."""
    MAX_STEPS = 8191      # (the RTL's: src/gp.v ends an event at 8191 instructions)

    def __init__(self):
        self.r = [0] * 16
        self.m = [0] * 32
        self.prog = [word(28)] * 768
        self.table = [0] * 256
        self.p = [0] * 32
        self.entry = {"FRAME": 0, "ROW": 0, "LINE": 0}
        self.out = [0] * 64                              # (the RTL's reset values: du 1, light 1 (256), a row's du 1)
        self.out[1], self.out[7], self.out[18], self.out[20] = 65536, 256, 65536, 3
        self.cl = []                                     # the column list handed over by the last LINE (segment lists)
        self.fl = []                                     # the fetch list (handed over by the last program that wrote one)
        self.link = 0
        self.tp = 0
        self._cl = []
        self.lfsr = 0xACE1                                 # (24-bit Galois LFSR, x^24 + x^23 + x^22 + x^17 + 1)

    def rand(self):
        lsb = self.lfsr & 1
        self.lfsr >>= 1
        if lsb:
            self.lfsr ^= 0xE10000
        return self.lfsr

    def run(self, event, inputs):
        """inputs: dict number -> value for IN 0 .. 11. Returns the number of instructions run."""
        pc, r, n = self.entry[event] & 1023, self.r, 0
        self.mul_steps = 0
        self._cl = None                                  # (a list starts with the event's first word)
        self._fl = None
        while n < self.MAX_STEPS:
            w = self.prog[pc]
            op, rd, ra, rb, imm = w >> 27, (w >> 23) & 15, (w >> 19) & 15, (w >> 15) & 15, w & 0x7FFF
            simm = imm - 0x8000 if imm & 0x4000 else imm
            A, B = r[ra], r[rb]
            sh = imm & 31
            npc = (pc + 1) & 1023
            n += 1
            if op == 28:
                break
            if op == 1:
                r[rd] = simm & M24
            elif op == 2:
                r[rd] = ((imm & 0x1FF) << 15) | (r[rd] & 0x7FFF)
            elif op == 3:
                r[rd] = (A + B) & M24
            elif op == 4:
                r[rd] = (A - B) & M24
            elif op == 5:
                r[rd] = (A + simm) & M24
            elif op == 6:
                r[rd] = A & B
            elif op == 7:
                r[rd] = A | B
            elif op == 8:
                r[rd] = A ^ B
            elif op == 9:
                r[rd] = (A << sh) & M24
            elif op == 10:
                r[rd] = A >> sh
            elif op == 11:
                r[rd] = (s24(A) >> sh) & M24
            elif op == 12:
                r[rd] = A if s24(A) < s24(B) else B
            elif op == 13:
                r[rd] = A if s24(A) > s24(B) else B
            elif op == 14:
                r[rd] = abs(s24(A)) & M24
            elif op == 15:
                r[rd] = ((s24(A) * s24(B)) >> sh) & M24
                self.mul_steps += max(1, abs(s24(B)).bit_length()) - 24   # (the RTL stops when |B| runs out of bits)
            elif op == 16:
                num, den = s24(A) << sh, s24(B)
                neg = (num < 0) != (den < 0)
                if den == 0 or abs(num) >= (abs(den) << 24) or abs(num) // abs(den) > 0x7FFFFF:
                    q = 0x7FFFFF
                else:
                    q = abs(num) // abs(den)
                r[rd] = (-q if neg else q) & M24
            elif op == 17:
                r[rd] = gp_sin(A) & M24
            elif op == 18:
                r[rd] = self.table[A & 255] & M24
            elif op == 19:
                k = imm & 63
                if k >= 32:
                    v = self.p[k - 32] & 0xFFFF
                elif k == 3:
                    v = self.rand()
                else:
                    v = inputs.get(k, 0)
                r[rd] = v & M24
            elif op == 20:
                if imm & 63 == 40:                       # OUT CL: the column list (128 words at most)
                    self._cl = self._cl if self._cl is not None else []
                    if len(self._cl) < 128:
                        self._cl.append(A & M24)
                elif imm & 63 == 42:                     # OUT TP: the table pointer
                    self.tp = A & 255
                elif imm & 63 == 43:                     # OUT TW: a table write, the pointer stepped
                    self.table[self.tp] = A & M24
                    self.tp = (self.tp + 1) & 255
                elif imm & 63 == 41:                     # OUT FL: the fetch list
                    self._fl = self._fl if self._fl is not None else []
                    if len(self._fl) < 128:
                        self._fl.append(A & M24)
                else:
                    self.out[imm & 63] = A
            elif op == 21:
                r[rd] = self.m[imm & 31]
            elif op == 22:
                self.m[imm & 31] = A
            elif op in (23, 24, 25, 26):
                c = {23: s24(A) < s24(B), 24: s24(A) >= s24(B), 25: A == B, 26: A != B}[op]
                if c:
                    npc = imm & 1023
            elif op == 29:
                self.link = npc
                npc = imm & 1023
            elif op == 30:
                npc = self.link
            elif op == 31:
                if imm & 32:                             # (FLM)
                    self._fl = self._fl if self._fl is not None else []
                    if len(self._fl) < 128:
                        self._fl.append(self.m[imm & 31] & M24)
                else:
                    self._cl = self._cl if self._cl is not None else []
                    if len(self._cl) < 128:
                        self._cl.append(self.m[imm & 31] & M24)
            elif op == 27:
                npc = imm & 1023
            pc = npc
        if self._fl is not None:
            self.fl = self._fl
        if self._cl is not None:
            self.cl = self._cl                           # (a new list: handed over when the program ends; it stays
                                                         #  in force until another)
        return n
