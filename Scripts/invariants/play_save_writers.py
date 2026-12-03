#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Exhaustive interleaving model of PlayView's save writers (main actor).

Code between two awaits runs atomically on the main actor, so each process below is a list of
atomic blocks; the checker tries every interleaving. Processes: Quick Save from the menu, the
background save (scene goes to .background), the battery-save import, and Quit (leave).
Each may run twice. A block returns the new state, or None when it is blocked (waits).

Invariants (docs/invariants.md T4):
  W1 at most one writeQuickSave is in flight (they share quick.writing.state);
  W2 a write is in flight only while busy is set (so the next writer waits for it).

Run: python3 Scripts/invariants/play_save_writers.py [--old]   (--old models ea4f143)
"""
import sys
from itertools import product

OLD = "--old" in sys.argv


def upd(s, **kw):
    d = dict(s); d.update(kw); return d


def write_start(s):
    return upd(s, writers=s["writers"] + 1)


def write_end(s):
    return upd(s, writers=s["writers"] - 1)


# Each process: list of blocks. A block may also return "stop" to end the process early.
def quick_save():
    return [
        lambda s: write_start(upd(s, busy=True)) if not s["busy"] and not s["leaving"] else "stop",
        lambda s: upd(write_end(s), busy=False),
    ]


def background_save():
    return [
        lambda s: upd(s, busy=True) if not s["busy"] and not s["leaving"] else "stop",
        # await hadRuntimeError, then writeQuickSave starts
        lambda s: write_start(s),
        lambda s: upd(write_end(s), busy=False),
    ]


def save_import():
    if OLD:
        return [
            lambda s: upd(s, importing=True) if not s["importing"] else "stop",
            lambda s: s if not s["busy"] else None,      # waitForSaveIdle returns
            # await hadRuntimeError; then busy = true and the write starts
            lambda s: write_start(upd(s, busy=True)),
            lambda s: upd(write_end(s), busy=False, importing=False),
        ]
    return [
        lambda s: upd(s, importing=True) if not s["importing"] else "stop",
        lambda s: upd(s, busy=True) if not s["busy"] else None,  # idle, then busy claimed at once
        lambda s: write_start(s),                                 # after await hadRuntimeError
        lambda s: upd(write_end(s), busy=False, importing=False),
    ]


def leave():
    if OLD:
        return [
            lambda s: upd(s, leaving=True) if not s["leaving"] else "stop",
            lambda s: s if not s["busy"] else None,          # waitForSaveIdle
            # await hadRuntimeError; then busy = true and the write starts
            lambda s: write_start(upd(s, busy=True)),
            lambda s: upd(write_end(s), busy=False),
        ]
    return [
        lambda s: upd(s, leaving=True) if not s["leaving"] else "stop",
        lambda s: upd(s, busy=True) if not s["busy"] else None,  # idle, then busy claimed at once
        lambda s: write_start(s),                                 # after await hadRuntimeError
        lambda s: upd(write_end(s), busy=False),
    ]


PROCS = [quick_save(), quick_save(), background_save(), background_save(), save_import(), leave()]


def check(s):
    if s["writers"] > 1:
        return "W1 two quick-save writes in flight"
    if s["writers"] > 0 and not s["busy"]:
        return "W2 a write is in flight while busy is clear"
    return None


def explore():
    init = (dict(busy=False, leaving=False, importing=False, writers=0), (0,) * len(PROCS), ())
    stack, seen, count = [init], set(), 0
    while stack:
        s, pcs, trace = stack.pop()
        key = (tuple(sorted(s.items())), pcs)
        if key in seen:
            continue
        seen.add(key)
        count += 1
        err = check(s)
        if err:
            return count, err, trace
        for i, proc in enumerate(PROCS):
            if pcs[i] >= len(proc):
                continue
            r = proc[pcs[i]](s)
            if r is None:
                continue
            npcs = list(pcs)
            if r == "stop":
                npcs[i] = len(proc); r = s
            else:
                npcs[i] += 1
            stack.append((r, tuple(npcs), trace + ((i, pcs[i]),)))
    return count, None, None


NAMES = ["quickSave#1", "quickSave#2", "backgroundSave#1", "backgroundSave#2", "import", "leave"]

if __name__ == "__main__":
    count, err, trace = explore()
    label = "ea4f143 (old)" if OLD else "fixed"
    if err:
        steps = ", ".join(f"{NAMES[i]}.{b}" for i, b in trace)
        print(f"{label}: COUNTEREXAMPLE ({err}) after {count} states: {steps}")
        sys.exit(1)
    print(f"{label}: W1 and W2 hold over all {count} reachable states")
