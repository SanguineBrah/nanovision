"""Check that edits to files changed only comments: each file's code, with comments (and, in Python,
docstrings) stripped, must be identical token for token to the same file at a git revision.

    python tools/comment_guard.py [--rev HEAD] [files ...]      (no files: every modified tracked file)

Languages by extension: .v .vh .c .h (// and /* */), .py (tokenize: comments and docstrings), .gpa .inc (;),
.tcl .ps1 .ini (#, and <# #> in .ps1), .cst .sdc (//, and # in .sdc), .md and .txt are free text (not checked).
Exit status 1 if any file's code differs.
"""
import ast
import io
import os
import re
import subprocess
import sys
import tokenize

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def strip_c(s):
    out, i, n = [], 0, len(s)
    while i < n:
        c = s[i]
        if c == '"':                                     # a string: kept whole
            j = i + 1
            while j < n and s[j] != '"':
                j += 2 if s[j] == "\\" else 1
            out.append(s[i:j + 1]); i = j + 1
        elif s.startswith("//", i):
            j = s.find("\n", i); i = n if j < 0 else j
        elif s.startswith("/*", i):
            j = s.find("*/", i + 2); i = n if j < 0 else j + 2; out.append(" ")
        else:
            out.append(c); i += 1
    return "".join(out)


def strip_hash(s, block=False):
    if block:
        s = re.sub(r"<#.*?#>", " ", s, flags=re.S)
    out = []
    for ln in s.splitlines():
        q, res = None, []
        for k, c in enumerate(ln):
            if q:
                res.append(c)
                if c == q:
                    q = None
            elif c in "\"'":
                q = c; res.append(c)
            elif c == "#" and (k == 0 or ln[k - 1] in " \t;{"):
                break
            else:
                res.append(c)
        out.append("".join(res))
    return "\n".join(out)


def strip_semi(s):
    return "\n".join(ln.split(";", 1)[0] for ln in s.splitlines())


def py_tokens(s):
    tree = ast.parse(s)
    docs = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)) and node.body:
            b = node.body[0]
            if isinstance(b, ast.Expr) and isinstance(getattr(b, "value", None), ast.Constant) and isinstance(b.value.value, str):
                docs.add(b.lineno)
    toks = []
    skip = {tokenize.COMMENT, tokenize.NL, tokenize.NEWLINE, tokenize.ENCODING, tokenize.ENDMARKER}
    for t in tokenize.generate_tokens(io.StringIO(s).readline):
        if t.type in skip or (t.type == tokenize.STRING and t.start[0] in docs):
            continue
        toks.append(t.type if t.type in (tokenize.INDENT, tokenize.DEDENT) else t.string)   # (indentation kept)
    return toks


def code_of(path, text):
    ext = os.path.splitext(path)[1].lower()
    if ext in (".v", ".vh", ".c", ".h", ".cst"):
        s = strip_c(text)
    elif ext == ".sdc":
        s = strip_hash(strip_c(text))
    elif ext == ".py":
        return py_tokens(text)
    elif ext in (".gpa", ".inc"):
        s = strip_semi(text)
    elif ext in (".tcl", ".ini"):
        s = strip_hash(text)
    elif ext == ".ps1":
        s = strip_hash(text, block=True)
    else:
        return None
    return re.findall(r"\"(?:\\.|[^\"\\])*\"|\w+|[^\w\s]", s)


def main(argv):
    rev = "HEAD"
    if argv[:1] == ["--rev"]:
        rev, argv = argv[1], argv[2:]
    files = argv or subprocess.run(["git", "diff", "--name-only", rev], cwd=ROOT, capture_output=True,
                                   text=True).stdout.split()
    bad = 0
    for f in files:
        f = f.replace("\\", "/")
        old = subprocess.run(["git", "show", f"{rev}:{f}"], cwd=ROOT, capture_output=True)
        if old.returncode:
            print(f"new   {f}"); continue
        p = os.path.join(ROOT, f)
        if not os.path.exists(p):
            print(f"gone  {f}"); continue
        a = code_of(f, old.stdout.decode("utf8", "replace"))
        if a is None:
            print(f"text  {f}"); continue
        b = code_of(f, open(p, encoding="utf8", errors="replace").read())
        if a == b:
            print(f"ok    {f}")
        else:
            k = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
            print(f"CODE  {f}: first difference at token {k}: {a[max(0, k - 5):k + 5]} -> {b[max(0, k - 5):k + 5]}")
            bad += 1
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main(sys.argv[1:])
