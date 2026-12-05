#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Exhaustive interleaving model of PPSSPP's Vulkan present waiter & teardown.

Models RetroPlayPPSSPPVulkan.mm (PresentRing::QueuePresent, WaiterLoop, StopWaiter, Destroy)
across three concurrent actors:
  - render_thread: submits a frame into the ring (state=Pending, gpu_busy=True), then calls
    Destroy() which stops/joins the waiter, waits any still-Pending GPU fences, destroys Vulkan
    images/fences, and tears down the sink.
  - waiter_thread: pops a pending slot, polls vkWaitForFences with a timeout, invokes sink_ on
    completion, and marks the slot Free.
  - gpu: completes submitted work (gpu_busy -> False) at any time, or may still be busy when
    Destroy() starts.

Invariants (docs/invariants.md B12):
  V1  vkDestroyFence/vkDestroyImage never runs on a slot while its GPU work is still in flight;
  V2  sink_ is never invoked after stop_waiter is observed (nor after sink teardown);
  V3  waiter_thread always exits once stop_waiter is set, even if the GPU has not completed yet.

Run: python3 -I Scripts/invariants/vulkan_present_waiter.py [--old]   (--old models 017d5ec)
"""
import sys

OLD = "--old" in sys.argv


def upd(s, **kw):
    d = dict(s)
    d.update(kw)
    return d


def step_render(s, pc):
    if pc == 0:
        # QueuePresent: acquire Free slot 0, submit GPU work, enqueue to waiter.
        return upd(s, slot_state="pending", gpu_busy=True, queued=True), 1
    if pc == 1:
        # Destroy -> StopWaiter: set stop flag and notify waiter.
        return upd(s, stop_waiter=True), 2
    if pc == 2:
        # StopWaiter: join waiter_thread (blocks until waiter_exited).
        if not s["waiter_exited"]:
            return None
        return s, 3
    if pc == 3:
        # Destroy: wait fence for any slot still marked Pending.
        if s["slot_state"] == "pending" and s["gpu_busy"]:
            return upd(s, gpu_busy=False), 4
        return s, 4
    if pc == 4:
        # Destroy: vkDestroyFence / vkDestroyImage + tear down sink.
        return upd(s, destroyed=True, sink_alive=False), 5
    return None


def step_waiter(s, pc):
    if pc == 0:
        # Wait on cv until stop_waiter or queued.
        if s["stop_waiter"]:
            return upd(s, waiter_exited=True), 4
        if not s["queued"]:
            return None
        return upd(s, queued=False, waiter_has_slot=True), 1
    if pc == 1:
        # vkWaitForFences(timeout): either VK_SUCCESS (if !gpu_busy) or VK_TIMEOUT.
        if not s["gpu_busy"]:
            return upd(s, wait_result="success"), 2
        # Timeout branch: check stop_waiter.
        if s["stop_waiter"]:
            if OLD:
                # 017d5ec bug: marked Pending slot Free on stop timeout, skipping Destroy's fence wait!
                return upd(s, slot_state="free", waiter_has_slot=False, waiter_exited=True), 4
            # Fixed: leave slot_state == "pending" so Destroy() waits the GPU fence before vkDestroy*.
            return upd(s, waiter_has_slot=False, waiter_exited=True), 4
        # Still waiting (stay at pc=1, no state change).
        return None
    if pc == 2:
        # VK_SUCCESS path: check stop_waiter before invoking sink_.
        if not OLD and s["stop_waiter"]:
            return upd(s, slot_state="free", waiter_has_slot=False, waiter_exited=True), 4
        # Invoke sink_.
        return upd(s, sink_called_after_stop=s["stop_waiter"] or not s["sink_alive"]), 3
    if pc == 3:
        # Mark slot Free and loop back to pc=0.
        return upd(s, slot_state="free", waiter_has_slot=False, wait_result="none"), 0
    return None


def step_gpu(s, pc):
    if pc == 0 and s["gpu_busy"]:
        return upd(s, gpu_busy=False), 1
    return None


def check(s):
    if s["destroyed"] and s["gpu_busy"]:
        return "V1 vkDestroyFence/vkDestroyImage ran while GPU work was still in flight"
    if s["sink_called_after_stop"]:
        return "V2 sink_ invoked after stop_waiter or teardown"
    return None


def explore():
    init_state = dict(
        slot_state="free",
        gpu_busy=False,
        queued=False,
        stop_waiter=False,
        waiter_has_slot=False,
        waiter_exited=False,
        wait_result="none",
        destroyed=False,
        sink_alive=True,
        sink_called_after_stop=False,
    )
    init = (init_state, (0, 0, 0), ())
    stack, seen, count = [init], set(), 0
    steppers = [("render", step_render), ("waiter", step_waiter), ("gpu", step_gpu)]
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
        moved = False
        for i, (name, fn) in enumerate(steppers):
            res = fn(s, pcs[i])
            if res is None:
                continue
            ns, npc = res
            npcs = list(pcs)
            npcs[i] = npc
            moved = True
            stack.append((ns, tuple(npcs), trace + ((name, pcs[i]),)))
        if not moved and pcs[0] < 5:
            return count, "V3 deadlock before Destroy completed", trace
    return count, None, None


if __name__ == "__main__":
    count, err, trace = explore()
    label = "017d5ec (old)" if OLD else "fixed"
    if err:
        steps = ", ".join(f"{name}.{pc}" for name, pc in trace)
        print(f"{label}: COUNTEREXAMPLE ({err}) after {count} states: {steps}")
        sys.exit(1)
    print(f"{label}: V1, V2, and V3 hold over all {count} reachable states")
