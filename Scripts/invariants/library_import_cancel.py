#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Exhaustive interleaving model of LibraryStore import staging vs cancel (invariant L2).

Models two concurrent actors on one import job:
  - Worker thread (`LibraryStore.stage` / `stageFile`):
      0. write `.importing-*` temp file (check cancel during copy)
      1. pre-move check + atomic move from temp file into `Games/`
      2. build library entry (`makeLibraryEntry`)
      3. install embedded cover (`covers.installFromGameFile`)
      4. post-cover check before appending `.added`
  - Main actor (`GameImports.cancel` / `LibraryStore.importGamesInBackground`):
      - `cancel` may fire at any point while `item_running` is True (including after the
        copy/move finished, while another job in the batch is copying, or right before
        `commit` runs on `@MainActor`).
      - `commit` runs atomically on `@MainActor` after worker step 4, reconciling cancels,
        rolling back cancelled `.added` items, committing survivors, and marking
        `item_running = False`.

Invariants (docs/invariants.md L2):
  L2a  If the player cancelled while the import was running, completion leaves no library
       row, no game file in Games/, no temp file, and no cover file.
  L2b  Completion never leaves a temp file behind, and Games/ matches library.json.
  L2c  Without a cancel, completion adds the game and keeps its file in Games/.

Run: python3 -I Scripts/invariants/library_import_cancel.py [--old]
"""
import sys

OLD = "--old" in sys.argv


def upd(s, **kw):
    d = dict(s)
    d.update(kw)
    return d


def worker_steps():
    def copy_step(s):
        # Copy writes temp file; if already cancelled during copy, clean temp and stop.
        if s["cancelled"]:
            return upd(s, worker_done=True, staged="cancelled", temp_file=False)
        return upd(s, temp_file=True)

    def move_step(s):
        if s["worker_done"]:
            return "stop"
        if not OLD and s["cancelled"]:
            # Fixed: check cancellation right before moving temp into Games/.
            return upd(s, worker_done=True, staged="cancelled", temp_file=False)
        return upd(s, temp_file=False, game_file=True)

    def entry_step(s):
        if s["worker_done"]:
            return "stop"
        if not OLD and s["cancelled"]:
            # Fixed: cancel after move cleans up destination before returning.
            return upd(s, worker_done=True, staged="cancelled", game_file=False)
        return upd(s, entry_built=True)

    def cover_step(s):
        if s["worker_done"]:
            return "stop"
        if not OLD and s["cancelled"]:
            return upd(s, worker_done=True, staged="cancelled", game_file=False)
        return upd(s, cover_file=True)

    def finish_stage_step(s):
        if s["worker_done"]:
            return "stop"
        if not OLD and s["cancelled"]:
            # Fixed: rollBack removes game file and cover if cancel arrived during cover install.
            return upd(s, worker_done=True, staged="cancelled", game_file=False, cover_file=False)
        return upd(s, worker_done=True, staged="added")

    return [copy_step, move_step, entry_step, cover_step, finish_stage_step]


def cancel_steps():
    # Player taps Cancel (or stopAll fires) at any point while item_running is True.
    return [
        lambda s: upd(s, cancelled=True) if s["item_running"] and not s["cancelled"] else "stop",
    ]


def commit_steps():
    def commit(s):
        if not s["worker_done"] or s["finished"]:
            return "stop"
        if not OLD and s["cancelled"] and s["staged"] == "added":
            # Fixed: main-actor pre-commit rollback catches cancels that arrived after
            # staging returned (e.g. while another job in the same batch was copying).
            return upd(
                s,
                game_file=False,
                cover_file=False,
                in_library=False,
                outcome="cancelled",
                item_running=False,
                finished=True,
            )
        if s["staged"] == "added":
            return upd(s, in_library=True, outcome="added", item_running=False, finished=True)
        return upd(s, in_library=False, outcome="cancelled", item_running=False, finished=True)

    return [commit]


PROCS = [
    ("worker", worker_steps()),
    ("cancel", cancel_steps()),
    ("commit", commit_steps()),
]


def check(s):
    if not s["finished"]:
        return None
    if s["temp_file"]:
        return "L2b: temp .importing-* file left behind after completion"
    if s["cancelled"]:
        if s["in_library"] or s["game_file"] or s["cover_file"] or s["outcome"] != "cancelled":
            return (
                f"L2a: cancelled import left state behind "
                f"(in_library={s['in_library']}, game_file={s['game_file']}, "
                f"cover_file={s['cover_file']}, outcome={s['outcome']})"
            )
    else:
        if not s["in_library"] or not s["game_file"] or s["outcome"] != "added":
            return f"L2c: uncancelled import did not commit cleanly ({s})"
    if s["in_library"] != s["game_file"]:
        return f"L2b: library row ({s['in_library']}) disagrees with Games/ file ({s['game_file']})"
    return None


def freeze(s, pcs):
    return (tuple(sorted(s.items())), pcs)


def main():
    init = dict(
        item_running=True,
        cancelled=False,
        temp_file=False,
        game_file=False,
        entry_built=False,
        cover_file=False,
        worker_done=False,
        staged=None,
        in_library=False,
        outcome=None,
        finished=False,
    )
    pcs = (0, 0, 0)
    queue = [(init, pcs, ())]
    seen = {freeze(init, pcs)}
    terminal = 0

    while queue:
        s, pcs, trace = queue.pop(0)
        err = check(s)
        if err:
            print(f"VIOLATION ({'old' if OLD else 'fixed'}): {err}")
            print("trace:", ", ".join(trace))
            sys.exit(1)
        if s["finished"]:
            terminal += 1
        for i, (name, steps) in enumerate(PROCS):
            pc = pcs[i]
            if pc >= len(steps):
                continue
            nxt = steps[pc](s)
            if nxt == "stop":
                continue
            npcs = pcs[:i] + (pc + 1,) + pcs[i + 1 :]
            key = freeze(nxt, npcs)
            if key not in seen:
                seen.add(key)
                queue.append((nxt, npcs, trace + (f"{name}.{pc}",)))

    print(f"OK ({'old' if OLD else 'fixed'}): L2a, L2b, and L2c hold over all {len(seen)} reachable states ({terminal} terminal)")


if __name__ == "__main__":
    main()
