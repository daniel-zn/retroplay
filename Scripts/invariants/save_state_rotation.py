#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Exhaustive crash-point model of SaveStateStore (quick.pending.state + quick.state, quick-1..4).

Each file holds (version, complete). A save is the sequence of atomic file-system steps that
PlayView.writeQuickSave runs: stagingSaveURL, the core's in-place write, commitStagedQuickSave.
The app can crash after any step, or the core can fail. After a crash the next launch reads
resolvedEntries and auto-resume loads the first complete entry.

Invariants checked over every sequence of up to MAX_SAVES saves with crashes and failures:
  I1 the newest save made (see save_steps) is in resolvedEntries (never hidden);
  I2 auto-resume (first loadable entry) loads it;
  I3 no complete state newer than the oldest kept one is lost, except by rotating out of quick-4.

Run: python3 Scripts/invariants/save_state_rotation.py [--old] [--saves=N]   (--old models ea4f143)
"""
import sys

OLD = "--old" in sys.argv
MAX_SAVES = int(next((a.split("=")[1] for a in sys.argv if a.startswith("--saves=")), 6))
SLOTS = 5
P = "P"
Q = [f"Q{i}" for i in range(SLOTS)]


W = "W"  # quick.writing.state: the core's in-place target (fixed design only)


def rotate_and_promote(fs=None):
    steps = []
    if OLD or fs is None:
        start = SLOTS - 1
    else:
        start = next((i for i in range(SLOTS) if Q[i] not in fs), SLOTS - 1)
    for d in range(start, 0, -1):
        def rm(fs, d=d):
            fs = dict(fs); fs.pop(Q[d], None); return fs
        def mv(fs, d=d):
            fs = dict(fs)
            if Q[d - 1] in fs:
                fs[Q[d]] = fs.pop(Q[d - 1])
            return fs
        steps += [rm, mv]
    def promote(fs):
        fs = dict(fs); fs[Q[0]] = fs.pop(P); return fs
    steps.append(promote)
    return steps


def save_steps(fs, version):
    """(steps, index of the step after which the core has finished writing)."""
    target = P if OLD else W
    steps = []
    def staging(fs):
        fs = dict(fs)
        fs.pop(target, None)
        return fs
    steps.append(staging)
    if not OLD and P in fs:
        # stagingSaveURL finishes an interrupted commit: a pending file is always complete.
        steps += rotate_and_promote(fs)
    def start(fs):
        fs = dict(fs); fs[target] = (version, False); return fs
    def finish(fs):
        fs = dict(fs); fs[target] = (version, True); return fs
    steps += [start, finish]
    def guard(fs):
        if target not in fs:
            raise RuntimeError("no staged file")
        fs = dict(fs)
        if not OLD:
            fs[P] = fs.pop(W)  # the finished write becomes the pending save
        return fs
    steps.append(guard)
    # A save counts as made once it is durable under a name readers trust: for the old design
    # the core's last byte (P is read directly), for the fixed one the W -> P rename. A crash
    # before that point may lose the save in progress but must keep the previous one.
    finished = len(steps) - (2 if OLD else 1)
    steps += rotate_and_promote()
    return steps, finished


def resolved(fs):
    committed = [fs[q] for q in Q if q in fs]
    if P not in fs:
        return committed
    # Modification times follow version order: a newer write has a newer mtime.
    if OLD and Q[0] in fs and fs[P][0] <= fs[Q[0]][0]:
        return committed
    if OLD:
        return [fs[P]] + [fs[q] for q in Q[1:] if q in fs]
    return [fs[P]] + committed


def first_loadable(entries):
    return next((e for e in entries if e[1]), None)


def check(fs, newest_done, history):
    entries = resolved(fs)
    if newest_done is not None:
        if (newest_done, True) not in entries:
            return f"I1 newest finished state v{newest_done} hidden; files={fs}"
        if first_loadable(entries) != (newest_done, True):
            return f"I2 auto-resume loads {first_loadable(entries)} not v{newest_done}; files={fs}"
    kept = sorted({v for v, ok in fs.values() if ok})
    if kept:
        lost = [v for v in history if v > kept[0] and v not in kept]
        if lost:
            return f"I3 lost finished states {lost}; files={fs}"
    return None


def explore():
    seen = set()
    stack = [({}, 0, None, ())]
    states = 0
    while stack:
        fs, n, newest_done, history = stack.pop()
        key = (tuple(sorted(fs.items())), n, newest_done, history)
        if key in seen:
            continue
        seen.add(key)
        states += 1
        err = check(fs, newest_done, history)
        if err:
            return states, err
        if n == MAX_SAVES:
            continue
        version = n + 1
        steps, finished = save_steps(fs, version)
        cur = fs
        done = newest_done
        hist = history
        failed = False
        for i, step in enumerate(steps):
            try:
                cur = step(cur)
            except RuntimeError:
                failed = True
                break
            if i == finished:
                done, hist = version, history + (version,)
            # crash after this step: relaunch, check, continue with more saves
            stack.append((cur, n + 1, done, hist))
            if i == finished - (1 if OLD else 2):
                # core failure after a partial write: PlayView discards the staged file
                failed_fs = dict(cur); failed_fs.pop(P if OLD else W, None)
                stack.append((failed_fs, n + 1, newest_done, history))
        if not failed:
            stack.append((cur, n + 1, done, hist))
    return states, None


if __name__ == "__main__":
    states, err = explore()
    label = "ea4f143 (old)" if OLD else "fixed"
    if err:
        print(f"{label}: COUNTEREXAMPLE after {states} states: {err}")
        sys.exit(1)
    print(f"{label}: all invariants hold over {states} states ({MAX_SAVES} saves, every crash point)")
