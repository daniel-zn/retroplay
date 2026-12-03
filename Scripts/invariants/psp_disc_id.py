#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Checks the PSP ID invariants (docs/invariants.md D1, D3) on generated inputs, without a build.

Mirrors PSPProductIDNormalizer.normalize, SaveGameImporter's ID patterns and
pspSaveFolderOwner, and the bridge's cleanDiscID. Python's `re` with re.ASCII and `\\Z`
behaves like ICU with [0-9] and `\\z`. `--old` uses the patterns before the fix.
  D1  normalize(x) is None or ASCII [A-Z0-9], normalize is idempotent, and
      cleanDiscID(normalize(x)) == normalize(x)
  D3  every SAVEDATA folder has at most one owner among library IDs, and a folder that is
      exactly a library ID is owned by that ID
"""
import itertools, re, sys

OLD = "--old" in sys.argv
if OLD:  # \d takes any script's digits, $ matches before a final newline, no ASCII guard
    PID = re.compile(r"^(UC|UL|NP|EP|EB|HB|NPUH|NPEG|NPHH)[A-Z0-9]{4,8}(\d{2})?$")
else:
    PID = re.compile(r"^(UC|UL|NP|EP|EB|HB|NPUH|NPEG|NPHH)[A-Z0-9]{4,8}([0-9]{2})?\Z")
STD = re.compile(r"^[A-Z]{4}[0-9]{5}\Z")
FOLDER = re.compile(r"^[A-Z]{4}[0-9]{5}[A-Z0-9_\-]{1,23}\Z")

def normalize(raw):
    t = raw.strip(" \t\n\r\x0b\x0c\x85\xa0  ")
    if not t or (not OLD and not t.isascii()):
        return None
    c = t.upper().replace("-", "")
    return c if PID.match(c) else None

def clean(raw):
    return "".join(ch for ch in raw if ch.isascii() and ch.isalnum())[:16]

def belongs(folder, pid):
    f, i = folder.upper(), pid.upper()
    return f == i or (bool(STD.match(i)) and f.startswith(i) and bool(FOLDER.match(f)))

def owners(folder, ids):
    hits = [i for i in ids if belongs(folder, i)]
    if OLD:
        return hits  # each caller took the first or every match
    return [max(hits, key=lambda i: (len(i), [-ord(c) for c in i]))] if hits else []

def fail(msg):
    print(("old" if OLD else "fixed") + ": COUNTEREXAMPLE " + msg)
    sys.exit(1)

pieces = ["UL", "US", "ul", "UC", "NPUH", "1004", "10041", "01", "-", "ß", "١٢", "\n", " ", "ﬁ", "A"]
inputs = {"".join(p) for n in range(1, 5) for p in itertools.product(pieces, repeat=n)}
for raw in sorted(inputs):
    n = normalize(raw)
    if n is None:
        continue
    if not re.fullmatch(r"[A-Z0-9]+", n, re.A):
        fail(f"D1 normalize({raw!r}) = {n!r} is not ASCII [A-Z0-9]")
    if normalize(n) != n:
        fail(f"D1 normalize is not idempotent on {raw!r}")
    if clean(n) != n:
        fail(f"D1 cleanDiscID({n!r}) = {clean(n)!r}")

ids = sorted({x for x in (normalize(r) for r in inputs) if x})
folders = ids + [i + s for i in ids for s in ("DATA00", "01", "SYSTEM")]
for f in folders:
    o = owners(f, ids)
    if len(o) > 1:
        fail(f"D3 folder {f} has owners {o}")
    if f in ids and o != [f]:
        fail(f"D3 folder {f} is owned by {o}")
print(("old" if OLD else "fixed") + f": D1 and D3 hold over {len(inputs)} inputs, {len(ids)} IDs, {len(folders)} folders")
