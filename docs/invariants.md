# Implicit invariants

What RetroPlay's own code (App/, the bridges in AppHost/Sources, Scripts/) relies on without
saying so, stated precisely, with how each one was settled. App/Vendor is third-party and out of
scope; where an invariant rests on a vendored core it is marked **assumed**.

Status:

- **proved**: a written argument from the code (file:line), or an exhaustive model in
  `Scripts/invariants/`.
- **fixed**: a counterexample was found and fixed; a test pins the invariant.
- **open**: a counterexample is known and not fixed; the note says why and what the fix would be.
- **assumed**: depends on the platform or a vendored core; not checked here.

The models run with no build: `python3 -I Scripts/invariants/<name>.py`. `--old` models the code
before the fix and prints the counterexample.

| Script | Fixed | `--old` |
|---|---|---|
| `save_state_rotation.py` | all invariants hold over 574 states (6 saves, every crash point) | I1: v5 is hidden behind a partly written pending file |
| `play_save_writers.py` | W1 and W2 hold over all 624 reachable states | W1: leave.0, leave.1, import.0, import.1, leave.2, import.2 gives two writers |
| `psp_disc_id.py` | D1 and D3 hold over 54240 inputs, 1250 IDs, 5000 folders | D1: `"\nNPUH01١٢"` normalizes to a non-ASCII ID |
| `vulkan_present_waiter.py` | V1, V2, and V3 hold over all 39 reachable states | V2: `sink_` invoked after `StopWaiter` or teardown (`render.0, gpu.0, waiter.0, waiter.1, render.1, waiter.2`) |
| `play_lifecycle.py` | U1, U2, and U3 hold over all 300 reachable states | U3: `SaveImportSheet` released access or session lock while commit was still writing (`sheetSwipe.0, sheetCommit.0`) |
| `library_import_cancel.py` | L2a, L2b, and L2c hold over all 24 reachable states (7 terminal) | L2a: cancelled import left state behind (`worker.0, worker.1, worker.2, worker.3, worker.4, cancel.0, commit.0`) |

## S: Save states (`SaveStateStore.swift`, `EmulatorCore.swift`)

| ID | Invariant | Status | Evidence |
|---|---|---|---|
| S1 | The newest finished quick save is what the menu shows first and what auto-resume loads, at every crash point. | **fixed** | Before the fix, a crash while the core wrote `quick.pending.state` left a partial file that hid the newer slot 0, because pending was preferred by mtime. Now the core writes `quick.writing.state`, which is renamed to `quick.pending.state` only when finished, then rotated in (`SaveStateStore.swift:53-120`). `FreshBoot.isPending` also counts a leftover `quick.pending.state`. Model: `save_state_rotation.py` I1, I2. Tests: `SaveStateHistoryTests.testPartialWriteNeverShadowsCommittedSave`, `testInterruptedCommitListsPendingFirstAndKeepsSlotZero`, `SaveStateMachinePropertyTests.testQuickSavesSurviveAnyCrashImportAndRelaunch`. |
| S2 | A save is lost only by rotating out of `quick-4`. | **fixed** | A crash mid-rotation is finished by the next save, which rotates the leftover pending file in first (`stagingSaveURL`). Model I3. Test: `testNextSavePromotesPendingLeftByInterruptedCommit`. |
| S3 | List entries have unique IDs. | **fixed** | A pending entry and slot 0 are both slot 0, so `Entry.id` is now the URL. |
| S4 | A failed write never hides or removes a committed slot, nor leaves a `.tmp` staging file behind. | **fixed** | `discardPendingQuickSave` removes only `quick.writing.state`; `NativeEmulatorCore.saveState` removes `temp` in a `defer` on error (`EmulatorCore.swift`). Tests: `SaveStateHistoryTests.testDiscardAfterFailedSaveKeepsCommittedSlots`, `InvariantsPass2Tests.testFailedSaveStateCleansUpTemporaryFile`. |
| S5 | Each game's states live in their own folder `States/<system>/<UUID>/`; two games never share one. | **proved** | The UUID comes from the row and is unique and stable (`LibraryGame.id`, decoded unchanged). |
| S6 | Renames within States/ are atomic. | **assumed** | Same-volume `rename(2)` on APFS. There is no fsync, so a power cut (not an app crash) can still reorder writes. |

## T: Threading and the play lifecycle

| ID | Invariant | Status | Evidence |
|---|---|---|---|
| T1 | Only the emulation thread calls into a core. | **proved** | `EmulationThread.swift:14`: one FIFO thread; every core call goes through `run`/`sync`. |
| T2 | A game's teardown finishes before the next game loads. | **proved** | `evictResident` runs first on the same FIFO thread before each load; `PlaySession.reboot` awaits `oldCore?.stopAndWait()` before starting the replacement (`PlaySession.swift`). |
| T3 | Every continuation is resumed exactly once. | **proved** | Each `withCheckedContinuation` site resumes on all paths. `PlayLoad.loadState`'s `CancellationError` catch is unreachable. |
| T4 | At most one quick-save write is in flight, and only while `busy` is held. | **fixed** | Import and Quit set `busy` after awaiting `hadRuntimeError()`, so the two could interleave. Now they claim `busy` before the await (`PlaySession.swift`), and `writeQuickSave` asserts `busy`. Model: `play_save_writers.py`. Test: `PlaySessionStateMachinePropertyTests.testPlaySessionStateMachineHoldsAllInvariants`. |
| T5 | No save is written while auto-resume is still pending. | **proved** | Every writer checks `!autoResumePending` in the same main-actor step that sets `busy` (`PlaySession.swift`). Test: `PlaySessionStateMachinePropertyTests.testN64NeverOverwritesSlotZeroBeforeAutoResumeLands`. |
| T6 | Ticks run only while started and not paused; calls after stop do nothing; a double stop is safe. | **proved** | Guarded flags on the emulation thread. |
| T7 | Background-task begin and end calls are balanced. | **proved** | Each `begin` has a `defer` end. The 1 s expiry backstop is **assumed** to be enough. |
| T8 | Concurrent imports of the same file add it once. | **proved** | Names are reserved on the main actor before staging (`reservedFileNames`), and each staged file joins the duplicate check. |
| L2 | Cancelling an import stops it and leaves nothing behind. | **fixed** | `stageFile` and `copyDiscFolder` check `cancellation.check()` right before moving staged temp files into `Games/` and clean up on cancel; `stage` checks cancellation before/after cover installation; and `importGamesInBackground` rolls back any `.added` item whose cancel arrived before `@MainActor` commit (`LibraryStore.swift`). Model: `library_import_cancel.py`. Tests: `InvariantsPass2Tests.testCancellingImportAfterCopyFinishesRollsBackGameAndTempFiles`, `InvariantsPropertyTests.testCancellingSubsetOfRunningBatchNeverAddsCancelledJobsOrLeavesTempFiles`. |
| L3 | Import work (including cover/picture extraction) runs inside its background task. | **fixed** | `LibraryStore.importActivityCount` wraps the full `importInBackground` span (`LibraryStore.swift`) and `ImportBackgroundTask` holds a `BackgroundTask` while either `importActivityCount > 0` or `importsInProgress > 0` (`BackgroundTask.swift`). Test: `InvariantsPass2Tests.testImportActivityCountReturnsToZeroAfterBackgroundImport`. |
| L4 | The Quit auto-save and battery-save flush finish when the app goes to the background. | **fixed** | `PlaySession.leave()` wraps quick-save write and `await shutdown()` (`stopAndWait()`) inside `beginBackgroundTask("RetroPlay.QuitSave")` (`PlaySession.swift`). Test: `PlaySessionStateMachinePropertyTests.testBackgroundAndQuitSavesAlwaysHoldBackgroundTask`. |
| T9 | Battery-save flush finishes before `leave()` returns and dismisses. | **fixed** | `PlaySession.leave()` awaits `shutdown()` (`running?.stopAndWait()`) before calling `onDismiss()` (`PlaySession.swift`). |
| T10 | SwiftUI `scenePhase` matches `UIApplication.applicationState`; the file importer never fires `onDisappear`. | **assumed** | Platform behaviour. |

## F: Files and migrations (`SavePaths.swift`, `GameArtifactCleanup.swift`, `LibrarySaveImport.swift`)

| ID | Invariant | Status | Evidence |
|---|---|---|---|
| F1 | Deleting a game never removes another row's game file or cue track. | **fixed** | A row named `Crash.bin` and a sheet `Crash-1.cue` that names `Crash.bin` shared the file. Deleting the cue game removed it. Now paths in `filesUsed(by:)` (`GameArtifactCleanup.swift:246`) are skipped. Tests: `GameArtifactCleanupTests.testDeletingCueGameKeepsTrackThatIsAnotherRowsGame`, `testDeletingGameKeepsFileAnotherCueSheetNames`. |
| F2 | Deleting a game removes only its own saves and states, never by prefix. | **proved** | Exact base-name and UUID matches. PSP folders: see D3. |
| F3 | Imports never surface half-copied files. | **proved** | Staging into a temporary name, then a rename. |
| F4 | A migration never overwrites data already in place. | **proved** | `mergeDirectory` skips names that exist. `migrateROMAdjacentSaves` skips when `Saves/<rom>.sav` exists. It runs every launch, by design: a `.sav` dropped next to a ROM is picked up. |
| F5 | Migrations touch only RetroPlay's own legacy folders and never delete unrelated user files. | **fixed** | `migrateAppDataOutOfDocuments` now moves only RetroPlay's known `boxart` and `psp` subdirectories out of `Documents/Cache` and removes `Documents/Cache` only if empty (`SavePaths.swift:216`). Test: `InvariantsPass2Tests.testMigrationPreservesUserFilesInLegacyCacheDirectory`. |
| F6 | PSP saves in a legacy `Documents/PPSSPP` reach the memory stick. | **fixed** | The merge is one level deep, and `psp-memstick/PSP` exists after the first launch, so the SAVEDATA slots were skipped. Slots now move from SAVEDATA directly, and an existing slot is never mixed. Test: `SavePathsTests.testMigrationMovesPPSSPPSavedataWhenMemstickAlreadyExists`. |
| F7 | A crash mid-import leaves no orphan `.importing-*` staging files; visible disc folders are not silently lost. | **fixed** | `reconcileWithGamesFolder` sweeps orphan `.importing-*` files/folders whenever no import is active and adopts untracked multi-file `.cue` disc folders (renaming base-name clashes to preserve F11) instead of deleting or stranding them (`LibraryStore.swift`). Tests: `InvariantsPass2Tests.testReconcileSweepsOrphansAndDropsRemovedMissingIDs`, `InvariantsPass2Tests.testReconcileAdoptsUntrackedCueFoldersAndSweepsPartialImports`, `InvariantsPropertyTests.testReconcileAdoptsAllCompleteUntrackedCueFoldersWithUniqueBaseNames`, `LibraryStateMachinePropertyTests.testLibraryKeepsItsInvariantsOverAnyRunOfActions`. |
| F8 | A deleted game stays deleted across crashes. | **accepted: kept simple** | A crash between `remove()` saving the library and deleting the files leaves the files, and the next scan adds the game back. Accepted: kept simple (tiny crash window, never leaves a broken row). |
| F9 | A game keeps its saves when its file is renamed in Files. | **accepted: kept simple** | The renamed file becomes a new row (new UUID), and deleting the old missing row deletes saves keyed by the old name. Accepted: kept simple (filename-keyed model). |
| F11 | Base names are unique across `Games/`, including `.cue` disc folders. | **fixed** | Cue imports name the `.cue` sheet after its unique folder (`Crash-1/Crash-1.cue`), match tracks only inside the same folder, and `takenBaseNames()` includes top-level disc folder names (`LibraryStore.swift`). Tests: `LibraryStateMachinePropertyTests.testLibraryKeepsItsInvariantsOverAnyRunOfActions`, `InvariantsPass2Tests.testCueFolderImportRenamesSheetToAvoidBaseNameCollision`. |
| F12 | The duplicate check flags only true copies. | **fixed** | `DuplicateIndex` drops the name-plus-size shortcut, hashes first/middle/last 64 KB, and confirms fingerprint matches byte-for-byte (`filesEqual`) for files up to 64 MB (`duplicateFullCompareLimit`), keeping sampled hashing for discs over 64 MB (`LibraryStore.swift`). Tests: `InvariantsPass2Tests.testDuplicateCheckDistinguishesROMHacksAndSameNameDifferentBytes`, `LibraryImportSpeedTests.testDuplicateCheckFindsContentMatchesAndIgnoresNameOnlyMatches`, `LibraryImportSpeedTests.testDuplicateCheckUsesSampledHashAbove64MB`, `InvariantsPropertyTests.testDuplicateCheckNeverSkipsROMHacksAndAlwaysFlagsExactCopies`. |
| F13 | Kept saves are attached exactly once. | **open** | Accepted crash window: a crash between commit and attach orphans the `KeptSaves` entry. Data is kept on disk, never lost. |
| F14 | The cover origin is recorded with the cover. | **open** | Accepted crash window: the origin is written after the image; a crash between them merely re-fetches the cover. |
| F15 | An N64 partial save merge never overwrites an unreadable existing combined save with a blank one. | **fixed** | `LibrarySaveImporter` now propagates `Data(contentsOf:)` errors instead of swallowing them with `try?` and falling back to an empty combined save (`LibrarySaveImport.swift`). Test: `InvariantsPass2Tests.testN64PartialSaveMergeFailsInsteadOfWipingWhenExistingSaveUnreadable`. |
| F16 | The file system is case-insensitive and normalization-insensitive. | **assumed** | APFS default. `filesUsed` lower-cases, and everything else compares standardized paths. |

## P: Persistence formats

| ID | Invariant | Status | Evidence |
|---|---|---|---|
| P1 | One unreadable library row never empties the library or is lost on the next save. | **fixed** | The whole file decodes in one pass; if that fails, rows decode one by one. Unreadable rows (objects or JSON primitives) are kept wrapped as raw JSON, written back on `save()` and backed up once (`LibraryStore.swift`). Tests: `LibraryStoreLoadTests.testUnreadableRowKeepsOtherRowsAndSurvivesSave`, `InvariantsPropertyTests.testLibraryLoadSurvivesUnreadableRowsAndPreservesThemAcrossSave`. |
| P2 | Older library formats still decode. | **proved** | `LibraryGame.init(from:)` uses `decodeIfPresent` for every field added later. |
| P3 | Rows have unique UUIDs. | **proved** | Generated once and decoded unchanged. |
| P4 | `missingGameIDs` only references games still present in `games`. | **fixed** | `reconcileWithGamesFolder` intersects `scan.missing` with the live `Set(games.map(\.id))` before assigning `missingGameIDs` (`LibraryStore.swift:833`). Test: `InvariantsPass2Tests.testReconcileSweepsOrphansAndDropsRemovedMissingIDs`. |

## D: PSP disc and product IDs

| ID | Invariant | Status | Evidence |
|---|---|---|---|
| D1 | A product ID is only ever ASCII `[A-Z0-9]`; `normalize` is idempotent; the bridge's `cleanDiscID` leaves a normalized ID unchanged. | **fixed** | Upper-casing turned `"UCUß10041"` into a valid-looking ID, and `\d` and `$` let other scripts' digits and a trailing newline through. Now there is an ASCII guard, `[0-9]` and `\z` (`SaveGameImporter.swift:89`, `PSPProductIDNormalizer.swift`). Model: `psp_disc_id.py`. Test: `PSPProductIDTests.testNormalizerAcceptsOnlyASCIIIDs`. |
| D2 | The game's SAVEDATA folders start with the normalized `DISC_ID`. | **assumed** | PPSSPP names folders from the game's own `gameName`, not from RetroPlay's ID. Swift's PARAM.SFO parsing differs from PPSSPP's in edge cases (param_len vs max_len, fmt, duplicate keys, root PARAM.SFO, the PBP homebrew condition), but nothing relies on the two agreeing. |
| D3 | A SAVEDATA folder has one owner across inventory, import, delete, and `lastSaved`: the longest library ID it belongs to. | **fixed** | `pspSaveFolderOwner` (`SaveGameImporter.swift:501`) is used by inventory, import, delete, and now `InGameSave.lastSaved(for:in:paths:)` (`KeptSaves.swift:142`, called with `libraryGames` from `PlayView`). Model: `psp_disc_id.py`. Tests: `PSPProductIDTests.testSaveFolderBelongsToLongestMatchingID`, `LibrarySaveImportTests.testPSPFolderGoesToLongestMatchingID`, `InvariantsPass2Tests.testInGameSaveLastSavedUsesLongestMatchingPSPProductID`. |
| D9 | The PARAM.SFO parser and little-endian readers work on any `Data`, including slices with non-zero `startIndex`. | **fixed** | `value(forKey:)` rebases slices, and `u16LE`/`u32LE` index from `startIndex` (`PSPParamSFO.swift`, `PSPProductIDExtractor.swift`, `CoverArtExtractor.swift`). Tests: `PSPProductIDTests.testParamSFOParsesSlicedData`, `KeptSavesTests.testParamSFOTitleFromSlicedData`. |
| D4 | `cleanDiscID` returns `[A-Za-z0-9]{1,16}`, and its fallback is never empty. | **proved** | `RetroPlayPPSSPPBridge.mm:115`. The fallback `GenerateFakeID` always contains letters. |
| D5 | The disc-ID hook runs before anything reads the ID. | **proved** | It runs on the boot thread while `PSP_Init` waits (`RetroPlayPPSSPPBridge.mm:380-390`). Config and memstick paths are set before boot. |
| D6 | A PSP boot starts from a clean `g_paramSFO` even after an earlier failed load. | **fixed** | `rp_ppsspp_load` clears `g_paramSFO` and `g_paramSFORaw` before `PSP_Init` and on boot failure (`RetroPlayPPSSPPBridge.mm`). Test: `BridgeInvariantsTests.testPPSSPPRepeatedFailedLoadsCleanUpParamSFOAndVFS`. |
| D7 | Repeated `NativeInit` / `NativeShutdown` cycles do not accumulate duplicate `g_VFS` registrations. | **fixed** | `g_VFS.Clear()` runs before `NativeInit(...)` and after `NativeShutdown()` (`RetroPlayPPSSPPBridge.mm`). Test: `BridgeInvariantsTests.testPPSSPPRepeatedFailedLoadsCleanUpParamSFOAndVFS`. |
| D8 | No dead `ppsspp.ini` is written by Swift. | **fixed** | Dead `ppsspp.ini` writer was removed in `3298f16`; file-loading settings are enforced directly in the bridge. |

## B: Native bridges (`AppHost/Sources`)

| ID | Invariant | Status | Evidence |
|---|---|---|---|
| B1 | The audio ring is single-producer single-consumer with `0 ≤ W−R ≤ C` (`C = 16384`), and priming stays live at any finite positive sample rate. | **fixed** | `AudioRingBuffer.swift`: producer advances only W, consumer only R, indices mod C. `AudioRenderState.render` now caps `target <= ring.capacity / 2` (`AudioOutput.swift:221`), proving liveness unconditionally instead of failing above 327 kHz. Test: `InvariantsPass2Tests.testAudioRenderGuardsNonFiniteAndHighRatesAndReprimes`. |
| B2 | The PSP present waiter's stop flag is race-free. | **fixed** | `stopWaiter_` is `std::atomic<bool>` (`RetroPlayPPSSPPVulkan.mm`). |
| B3 | One game is resident at a time, so the `gHost` globals belong to it. | **proved** | Guaranteed by T2. Callbacks after unload null-check the host. |
| B4 | Audio staging holds an even sample count; `readAudio` returns `≤ maxFrames` and never reads on `maxFrames <= 0`. | **fixed** | Stereo pairs throughout; `MGBANativeDriver.readAudio` now guards `maxFrames > 0` before calling `mAudioBufferRead` (`MGBANativeDriver.swift`). |
| B5 | Video buffers fit every core's largest frame, and `convertFrame` never performs misaligned reads. | **fixed** | Sized from `max_width × max_height × bpp`; `LibretroCommon.h::convertFrame` uses `memcpy` instead of misaligned `uint16_t*`/`uint32_t*` casts. Core pitch correctness is **assumed**. |
| B6 | Every `snprintf` into a caller buffer terminates it. | **proved** | Each passes the buffer's real length (`RetroPlayPPSSPPBridge.mm`). |
| B7 | Pause resets the audio render state without racing the realtime render callback. | **fixed** | `AudioOutput.pause()` sets an atomic `needsReprime` flag consumed on the render thread instead of mutating render-thread fields directly (`AudioOutput.swift:96, 214`). `engine.pause()` quiescing the callback before `ring.reset()` remains **assumed** (`AVAudioEngine`). Test: `InvariantsPass2Tests.testAudioRenderGuardsNonFiniteAndHighRatesAndReprimes`. |
| B8 | Analog inputs to every bridge guard NaN/Infinity; libretro string pointers outlive their use; mGBA audio buffer holds 8192 frames. | **fixed** (analog) / **assumed** (core contracts) | `rp_ppsspp_set_analog` (`RetroPlayPPSSPPBridge.mm`) and `LibretroCommon.h` now clamp/zero non-finite floats before float-to-int conversion. Test: `BridgeInvariantsTests.testBridgesGuardNonFiniteAnalogInputs`. PPSSPP save callback lifetime is now proved in B10. |
| B9 | Libretro state size check refuses states larger than `serialize_size`. | **proved** | Oversized states are rejected before passing to the core; smaller states are validated by the core (**assumed**). |
| B10 | PPSSPP save/load state callbacks never dereference a destroyed stack frame if executed asynchronously. | **fixed** | `rp_ppsspp_save_state` and `rp_ppsspp_load_state` capture `std::shared_ptr<Result>` instead of a stack `[&result]` reference (`RetroPlayPPSSPPBridge.mm`). |
| B11 | Loading a PPSSPP save state after a CPU runtime error restores `CORE_RUNNING_CPU`. | **fixed** | `rp_ppsspp_load_state` resets `coreState` from `CORE_RUNTIME_ERROR`/`CORE_STEPPING_CPU` to `CORE_RUNNING_CPU`, and `PlaySession.watchForRuntimeError` re-arms after recovery (`RetroPlayPPSSPPBridge.mm`, `PlaySession.swift`). |
| B12 | Vulkan present waiter never invokes `sink_` after `StopWaiter()` and never destroys a fence/image still in flight on the GPU. | **fixed** | `WaiterLoop` checks `stopWaiter_` on wakeup, leaves `img.state == Pending` on `VK_TIMEOUT` so `Destroy()` waits on the GPU fence before `vkDestroy*`, and suppresses `sink_` when `stopWaiter_` is set on `VK_SUCCESS` (`RetroPlayPPSSPPVulkan.mm`). Model: `vulkan_present_waiter.py` (V1–V3 over 39 states). |
| B13 | N64 host initializes `GET_VARIABLE_UPDATE`, null-checks environment pointers, updates AV info, cleans up GL on init failure, and rejects malformed states. | **fixed** | `N64LibretroHost.mm` writes `*(bool *)data = false` in `GET_VARIABLE_UPDATE`, null-checks `data`, handles `SET_SYSTEM_AV_INFO`, resets per-ROM state on `LoadROM`, clears `hwFramePending` on software frames, calls `destroyGL` on `createGL` failure, and rejects `expected < 10` in `LoadState`. `N64NativeDriver` creates the SRAM parent directory before `LoadROM`; `LibretroHost.mm` null-checks `data` in directory callbacks. Test: `BridgeInvariantsTests.testN64HostRejectsMissingROMAndMalformedState`. |
| B14 | A failed melonDS ROM load leaves no stale paths; `Platform_ios` guards negative `ftell`. | **fixed** | `MelonDSBridge.cpp` commits `romPath`/`savePath`/`save` only after `NDSCart::ParseROM` succeeds; `Platform_ios.cpp` guards `ftell(f) < 0` in `FilePosition`/`FileLength`. Test: `BridgeInvariantsTests.testMelonDSFailedLoadLeavesCleanStateForResetAndFlush`. |

## A: Audio and video (`AudioOutput.swift`, `GameScreenView.swift`)

| ID | Invariant | Status | Evidence |
|---|---|---|---|
| A1 | `AudioOutput.setSourceRate` and `AudioRenderState.render` never trap or produce NaN on non-finite/non-positive rates or fractional overflow. | **fixed** | Non-finite/≤0 rates zero out and output silence; `fraction` is guarded before `Int(fraction)` (`AudioOutput.swift:46, 204, 256`). Test: `InvariantsPass2Tests.testAudioRenderGuardsNonFiniteAndHighRatesAndReprimes`. |
| A2 | `appliedCategory` only records a category that `AVAudioSession.setCategory` actually applied. | **fixed** | `appliedCategory = category` now executes only inside the `do` branch after `setCategory` succeeds (`AudioOutput.swift:67`). |
| A3 | Swapping `GameScreenView`'s frame store never leaves stale NDS split-screen layers behind; ambient sampling validates IOSurface geometry. | **fixed** | `GameScreenView` clears `topHalf.contents` and `bottomHalf.contents` when the store changes; `AmbientScreenUIView.sample` requires `bytesPerElement >= 4` and `rowBytes >= width * 4` (`GameScreenView.swift`). |

## C: Controllers and input (`GameControllerInput.swift`, `PadHitTesting.swift`)

| ID | Invariant | Status | Evidence |
|---|---|---|---|
| C1 | `GameControllerInput` callbacks always execute on the main queue before `MainActor.assumeIsolated`. | **fixed** | Sets `current.handlerQueue = .main` and `keyboard.handlerQueue = .main` before installing handlers (`GameControllerInput.swift`). |
| C2 | Releasing one alias key (e.g. Right Shift) while another key for the same role (e.g. Backspace) is still held keeps the role pressed, and `stop()` clears keyboard state. | **fixed** | Tracks pressed `GCKeyCode`s in `keyboardRoleKeys` and recomputes active `PadRole`s; `stop()` clears `keyboardRoleKeys` and `keyboardRight` (`GameControllerInput.swift`). |
| C3 | Touch pad and analog hit-testing never trap or emit NaN/Infinity for degenerate inputs (`NaN`, `±∞`, `deadzone >= 1`). | **fixed** | `dpad`, `analog`, `circleToSquare`, `analogUnit`, and `ndsTouch` guard finite inputs, use `hypot`, and require `deadzone < 1` (`PadHitTesting.swift`). Test: `InvariantsPass2Tests.testPadHitTestingGuardsNonFiniteAndDegenerateInputs`. |

## U: UI lifecycle and caches (`PlaySession.swift`, `PlayMenuView.swift`, `AppEntry.swift`, `CoverFlow*`)

| ID | Invariant | Status | Evidence |
|---|---|---|---|
| U1 | Once `leave()` starts, neither the menu controller shortcut, `setMenuOpen(false)`, nor `scenePhase(.active)` can resume the core; `leave()` and in-game save import pause immediately. | **fixed** | `PlayMenuView` guards `!leaving` (and `!busy` for `.importSave`); `PlaySession` guards `!leaving, !busy, !importingSave` before resuming, cancels pending imports on leave/shutdown, passes `sessionToken` into `waitForFirstFrame`, and pauses `core` immediately at the top of `leave()` and `handleSaveImportSelection` (`PlaySession.swift`, `PlayMenuView.swift`). Model: `play_lifecycle.py` (U1, U2). |
| U2 | Dismissing `SaveImportSheet` cannot drop security-scoped URL access or session state while a commit is still writing. | **fixed** | `AppEntry` applies `.interactiveDismissDisabled(saveImports.phase == .committing)`, skips `onDismiss` cleanup while committing, and cleans up on commit completion (`AppEntry.swift:349, 808`). Model: `play_lifecycle.py` (U3). |
| U3 | `AppEntry.refreshActivity()` never leaves stale concurrent activity tasks racing each other. | **fixed** | Cancels prior `activityTask` before launching a new one (`AppEntry.swift:146`). |
| U4 | Cover art cache evictions clear box-art entries too, Cover Flow reflects `missing` changes directly in SwiftUI box state, and Cover Flow command handling clamps `liveIndex`. | **fixed** | `CoverArtImageCache.remove`/`removeAll` also clear `boxArt`; `CoverFlowBox` takes `missing` directly from `missingGameIDs`; `LibraryCoverFlowView` clamps `liveIndex` to `0..<games.count`. |

## M: Core math (`PSPRenderResolution.swift`, `TitleGlitch.swift`)

| ID | Invariant | Status | Evidence |
|---|---|---|---|
| M1 | `PSPRenderResolution.auto.scale` never traps on non-finite or overflow-sized display pixel bounds. | **fixed** | Guards finite bounds and clamps before `Int(...)` (`PSPRenderResolution.swift`). Test: `InvariantsPass2Tests.testPSPRenderResolutionGuardsNonFiniteAndHugeSizes`. |
| M2 | `TitleGlitch` terminates immediately on non-finite timestamps instead of looping forever. | **fixed** | Guards `t.isFinite` in `burst(at:)` and `nextChange(after:)` (`TitleGlitch.swift`). Test: `InvariantsPass2Tests.testTitleGlitchGuardsNonFiniteTime`. |

## Product decisions

Items from the invariants pass whose user-visible behaviour was a product choice:

| ID | Counterexample | Resolution |
|---|---|---|
| **L2** | Cancelling an import after a file's copy already finished still added that game. | **fixed**: check cancellation right before moving staged files into `Games/` and roll back any `.added` item cancelled before commit, leaving no temp files or library entries. |
| **F12** | Duplicate detection matched same name+size or head+tail 64 KB, skipping ROM hacks patched in the middle or distinct games sharing filename and size. | **fixed**: dropped the name-plus-size shortcut; confirm sampled (head/middle/tail 64 KB) matches byte-for-byte up to 64 MB; keep sampled hashing for discs over 64 MB. |
| **F7** (visible folder) | A crash after moving a `.cue` disc folder into `Games/` but before saving `library.json` left an untracked disc folder. | **fixed**: `reconcileWithGamesFolder` adopts untracked `.cue` disc folders into the library (renaming base-name clashes for F11) while continuing to sweep `.importing-*` partials. |
| **F8** | A crash between `remove()` writing `library.json` and deleting the ROM resurrects the deleted game on next launch. | **accepted: kept simple** (tiny crash window, never leaves a broken row). |
| **F9** | Renaming a ROM in Files creates a new library row and detaches saves keyed by the old filename. | **accepted: kept simple** (keeps the simple filename-keyed model). |

## Sanitizers (Thread Sanitizer & Address Sanitizer)

Run against `RetroPlayCoreTests` and `RetroPlayHostTests` on the iOS Simulator (passing `-enableThreadSanitizer YES` / `-enableAddressSanitizer YES` to both `build-for-testing` and `test-without-building`):

- **Baseline (`017d5ec`, `RetroPlayHostTests`)**: 8/8 passed under TSan and 8/8 passed under ASan, 0 sanitizer reports.
- **Pass 2 ASan (`RetroPlayCoreTests` + `RetroPlayHostTests`)**: 576/576 `RetroPlayCoreTests` (6 skipped, 0 failures) + 12/12 `RetroPlayHostTests` (0 failures), 0 Address Sanitizer reports.
- **Pass 2 TSan (`RetroPlayCoreTests` + `RetroPlayHostTests`)**: caught two real data races in test doubles whose `nonisolated async` `EmulatorCore` methods accessed unlocked properties from the Swift cooperative thread pool while `@MainActor` tests wrote or polled them:
  1. `PlaySessionStateMachinePropertyTests.ProbeCore` (`loadState`/`saveState`/`loadROM`/`stopAndWait`/`hadRuntimeError` racing with main-actor flag mutations) — fixed by isolating all mutable `ProbeCore` state via `@MainActor`.
  2. `PlayLoadCommandTests.LoadRecordingCore` (`loadState(from:)` writing `loadStateCalled` while `waitUntil` polled it on `@MainActor`) — fixed by isolating `LoadRecordingCore.loadState(from:)` state access via `@MainActor`.
- **Pass 2 TSan re-verification (post-fix)**: 576/576 `RetroPlayCoreTests` (6 skipped, 0 failures) + 12/12 `RetroPlayHostTests` (0 failures), 0 Thread Sanitizer reports across all production and test code.
