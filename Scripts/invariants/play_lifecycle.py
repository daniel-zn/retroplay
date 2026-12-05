#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Exhaustive interleaving model of PlayView / PlayMenuView / SaveImportSheet UI lifecycles.

Models three main-actor UI state machines (every block between awaits runs atomically):
  1. PlayView Quit (`leave`) vs controller Back (`PlayMenuView.handle(.back)`) and
     `scenePhase == .active` (`handleScenePhase`): core must never resume during leave/busy/import.
  2. PlayView `handleSaveImportSelection` (async `planImport`) vs `leave()` / `shutdown()`:
     once `didLeave` is set, a finishing plan must close its security-scoped access and never
     set `pendingImport` or start an import.
  3. AppEntry `SaveImportSheet` swipe-dismiss vs `commitSaveImport`: while committing,
     dismissal must neither close `saveImportAccess` nor cancel the `SaveImportSessions` lock.

Invariants (docs/invariants.md U1, U2, U3):
  U1  core is never resumed while leaving, busy, or importingSave is set;
  U2  after leave/shutdown finishes, no pendingImport or security-scoped access remains open;
  U3  while library save commit is in flight, security-scoped access and session lock stay held.

Run: python3 -I Scripts/invariants/play_lifecycle.py [--old]   (--old models 017d5ec)
"""
import sys

OLD = "--old" in sys.argv


def upd(s, **kw):
    d = dict(s)
    d.update(kw)
    return d


def play_leave():
    return [
        # Start leaving; fixed pauses the core immediately, cancels pending import, and begins exit save.
        lambda s: upd(s, did_leave=True, leaving=True, busy=True,
                      core_running=s["core_running"] if OLD else False,
                      pending_import=s["pending_import"] if OLD else False,
                      pending_access=s["pending_access"] if OLD else False)
        if not s["did_leave"] else "stop",
        # Finish exit save, shutdown, stopAndWait.
        lambda s: upd(s, busy=False, core_running=False, shutdown_done=True),
    ]


def controller_back():
    if OLD:
        return [
            # 017d5ec bug: handle(.back) calls onResume() without checking !leaving!
            lambda s: upd(s, menu_open=False, core_running=True)
            if s["menu_open"] and not s["shutdown_done"] else "stop",
        ]
    return [
        # Fixed: handle(.back) guards !leaving, and onChange(menuOpen) guards !leaving && !busy && !importing.
        lambda s: upd(s, menu_open=False,
                      core_running=True if (not s["leaving"] and not s["busy"] and not s["importing"]) else s["core_running"])
        if s["menu_open"] and not s["leaving"] and not s["shutdown_done"] else "stop",
    ]


def scene_active():
    if OLD:
        return [
            # 017d5ec bug: resumes core whenever !menuOpen, ignoring leaving/busy/importing.
            lambda s: upd(s, core_running=True)
            if not s["menu_open"] and not s["shutdown_done"] else "stop",
        ]
    return [
        lambda s: upd(s, core_running=True)
        if not s["menu_open"] and not s["leaving"] and not s["busy"] and not s["importing"] and not s["shutdown_done"]
        else "stop",
    ]


def in_game_import_plan():
    if OLD:
        return [
            lambda s: upd(s, importing=True, plan_access=True)
            if not s["importing"] and not s["did_leave"] else "stop",
            # After await planImport: 017d5ec does not check !didLeave.
            lambda s: upd(s, importing=False, plan_access=False, pending_import=True, pending_access=True),
        ]
    return [
        lambda s: upd(s, importing=True, plan_access=True, core_running=False)
        if not s["importing"] and not s["did_leave"] else "stop",
        lambda s: upd(s, importing=False, plan_access=False)
        if s["did_leave"] else upd(s, importing=False, plan_access=False, pending_import=True, pending_access=True),
    ]


def sheet_commit():
    return [
        # Tap Import -> beginCommit, start detached commit.
        lambda s: upd(s, sheet_phase="committing") if s["sheet_phase"] == "reviewing" else "stop",
        # Commit finishes -> stop access, end session, dismiss sheet.
        lambda s: upd(s, sheet_phase="idle", sheet_access=False, sheet_locked=False),
    ]


def sheet_swipe_dismiss():
    if OLD:
        return [
            # 017d5ec bug: sheet can be swiped down while committing, running onDismiss cleanup.
            lambda s: upd(s, sheet_access=False, sheet_locked=False)
            if s["sheet_phase"] in ("reviewing", "committing") else "stop",
        ]
    return [
        # Fixed: interactiveDismissDisabled + onDismiss guard keep committing intact.
        lambda s: upd(s, sheet_phase="idle", sheet_access=False, sheet_locked=False)
        if s["sheet_phase"] == "reviewing" else "stop",
    ]


PROCS = [
    play_leave(),
    controller_back(),
    scene_active(),
    in_game_import_plan(),
    sheet_commit(),
    sheet_swipe_dismiss(),
]
NAMES = ["leave", "controllerBack", "sceneActive", "inGamePlan", "sheetCommit", "sheetSwipe"]


def check(s):
    if s["core_running"] and (s["leaving"] or s["busy"] or s["importing"]):
        return "U1 core resumed while leaving, busy, or importingSave"
    if s["shutdown_done"] and not s["importing"] and (s["pending_import"] or s["pending_access"] or s["plan_access"]):
        return "U2 pendingImport or security-scoped access leaked after leave/shutdown"
    if s["sheet_phase"] == "committing" and (not s["sheet_access"] or not s["sheet_locked"]):
        return "U3 SaveImportSheet released access or session lock while commit was still writing"
    return None


def explore():
    init_state = dict(
        menu_open=True,
        core_running=False,
        did_leave=False,
        leaving=False,
        busy=False,
        importing=False,
        plan_access=False,
        pending_import=False,
        pending_access=False,
        shutdown_done=False,
        sheet_phase="reviewing",
        sheet_access=True,
        sheet_locked=True,
    )
    init = (init_state, (0,) * len(PROCS), ())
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
                npcs[i] = len(proc)
                r = s
            else:
                npcs[i] += 1
            stack.append((r, tuple(npcs), trace + ((i, pcs[i]),)))
    return count, None, None


if __name__ == "__main__":
    count, err, trace = explore()
    label = "017d5ec (old)" if OLD else "fixed"
    if err:
        steps = ", ".join(f"{NAMES[i]}.{b}" for i, b in trace)
        print(f"{label}: COUNTEREXAMPLE ({err}) after {count} states: {steps}")
        sys.exit(1)
    print(f"{label}: U1, U2, and U3 hold over all {count} reachable states")
