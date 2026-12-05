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
| `save_state_rotation.py` | all invariants hold over 1881 states (6 saves, every crash point) | I1: v5 is hidden behind a partly written pending file |
| `play_save_writers.py` | W1 and W2 hold over all 624 reachable states | W1: leave.0, leave.1, import.0, import.1, leave.2, import.2 gives two writers |
| `psp_disc_id.py` | D1 and D3 hold over 54240 inputs, 1250 IDs, 5000 folders | D1: `"\nNPUH01١٢"` normalizes to a non-ASCII ID |

## S: Save states (`SaveStateStore.swift`)

| ID | Invariant | Status | Evidence |
|---|---|---|---|
| S1 | The newest finished quick save is what the menu shows first and what auto-resume loads, at every crash point. | **fixed** | Before the fix, a crash while the core wrote `quick.pending.state` left a partial file that hid the newer slot 0, because pending was preferred by mtime. Now the core writes `quick.writing.state`, which is renamed to `quick.pending.state` only when finished, then rotated in (`SaveStateStore.swift:53-120`). `FreshBoot.isPending` also counts a leftover `quick.pending.state`. Model: `save_state_rotation.py` I1, I2. Tests: `SaveStateHistoryTests.testPartialWriteNeverShadowsCommittedSave`, `testInterruptedCommitListsPendingFirstAndKeepsSlotZero`, `SaveStateMachinePropertyTests.testQuickSavesSurviveAnyCrashImportAndRelaunch`. |
| S2 | A save is lost only by rotating out of `quick-4`. | **fixed** | A crash mid-rotation is finished by the next save, which rotates the leftover pending file in first (`stagingSaveURL`). Model I3. Test: `testNextSavePromotesPendingLeftByInterruptedCommit`. |
| S3 | List entries have unique IDs. | **fixed** | A pending entry and slot 0 are both slot 0, so `Entry.id` is now the URL. |
| S4 | A failed write never hides or removes a committed slot. | **fixed** | `discardPendingQuickSave` removes only `quick.writing.state`. Test: `testDiscardAfterFailedSaveKeepsCommittedSlots`. |
| S5 | Each game's states live in their own folder `States/<system>/<UUID>/`; two games never share one. | **proved** | The UUID comes from the row and is unique and stable (`LibraryGame.id`, decoded unchanged). |
| S6 | Renames within States/ are atomic. | **assumed** | Same-volume `rename(2)` on APFS. There is no fsync, so a power cut (not an app crash) can still reorder writes. |

## T: Threading and the play lifecycle

| ID | Invariant | Status | Evidence |
|---|---|---|---|
| T1 | Only the emulation thread calls into a core. | **proved** | `EmulationThread.swift:14`: one FIFO thread; every core call goes through `run`/`sync`. |
| T2 | A game's teardown finishes before the next game loads. | **proved** | `evictResident` runs first on the same FIFO thread before each load. |
| T3 | Every continuation is resumed exactly once. | **proved** | Each `withCheckedContinuation` site resumes on all paths. `SaveStateLoader`'s `CancellationError` catch is unreachable. |
| T4 | At most one quick-save write is in flight, and only while `busy` is held. | **fixed** | Import and Quit set `busy` after awaiting `hadRuntimeError()`, so the two could interleave. Now they claim `busy` before the await (`PlaySession.swift:209, 370, 444, 499`), and `writeQuickSave` asserts `busy`. Model: `play_save_writers.py`. Test: `PlaySessionStateMachinePropertyTests.testPlaySessionStateMachineHoldsAllInvariants`. |
| T5 | No save is written while auto-resume is still pending. | **proved** | Every writer checks `!autoResumePending` in the same main-actor step that sets `busy` (`PlaySession.swift:208, 367, 441, 497`). Test: `PlaySessionStateMachinePropertyTests.testN64NeverOverwritesSlotZeroBeforeAutoResumeLands`. |
| T6 | Ticks run only while started and not paused; calls after stop do nothing; a double stop is safe. | **proved** | Guarded flags on the emulation thread. |
| T7 | Background-task begin and end calls are balanced. | **proved** | Each `begin` has a `defer` end. The 1 s expiry backstop is **assumed** to be enough. |
| T8 | Concurrent imports of the same file add it once. | **proved** | Names are reserved on the main actor before staging (`reservedFileNames`), and each staged file joins the duplicate check. |
| L2 | Cancelling an import stops it. | **open** | A file whose copy already finished is still added (`LibraryStore.swift:537`). This may be intended (the copy is done); a fix would check `control` again after `.added`. It is a product decision. |
| L3 | Import work runs inside its background task. | **open** | Picture reads run after the task's `defer` ends it. If iOS suspends the app right then, only the cover is lost. |
| L4 | The Quit auto-save finishes when the app goes to the background. | **fixed** | `PlaySession.leave()` now wraps its auto-save in `beginBackgroundTask("RetroPlay.QuitSave")` (`PlaySession.swift:445`) with a balanced `defer` end. Test: `PlaySessionStateMachinePropertyTests.testBackgroundAndQuitSavesAlwaysHoldBackgroundTask`. |
| T9 | The leave dismiss happens before the battery-save flush. | **assumed** | `AppEntry` dismisses, then stops. A `stopAndWait` would make it certain. |
| T10 | SwiftUI `scenePhase` matches `UIApplication.applicationState`; the file importer never fires `onDisappear`. | **assumed** | Platform behaviour. |

## F: Files and migrations (`SavePaths.swift`, `GameArtifactCleanup.swift`)

| ID | Invariant | Status | Evidence |
|---|---|---|---|
| F1 | Deleting a game never removes another row's game file or cue track. | **fixed** | A row named `Crash.bin` and a sheet `Crash-1.cue` that names `Crash.bin` shared the file. Deleting the cue game removed it. Now paths in `filesUsed(by:)` (`GameArtifactCleanup.swift:246`) are skipped. Tests: `GameArtifactCleanupTests.testDeletingCueGameKeepsTrackThatIsAnotherRowsGame`, `testDeletingGameKeepsFileAnotherCueSheetNames`. |
| F2 | Deleting a game removes only its own saves and states, never by prefix. | **proved** | Exact base-name and UUID matches. PSP folders: see D3. |
| F3 | Imports never surface half-copied files. | **proved** | Staging into a temporary name, then a rename. |
| F4 | A migration never overwrites data already in place. | **proved** | `mergeDirectory` skips names that exist. `migrateROMAdjacentSaves` skips when `Saves/<rom>.sav` exists. It runs every launch, by design: a `.sav` dropped next to a ROM is picked up. |
| F5 | Migrations touch only the app's own legacy folders. | **open** | `Documents/Cache` is deleted every launch after its merge (`SavePaths.swift:229-234`). A user-made folder with that name loses files whose names collide with cache entries. The names are app-internal and legacy, so the risk is low. The fix is to merge without deleting the leftovers. |
| F6 | PSP saves in a legacy `Documents/PPSSPP` reach the memory stick. | **fixed** | The merge is one level deep, and `psp-memstick/PSP` exists after the first launch, so the SAVEDATA slots were skipped. Slots now move from SAVEDATA directly, and an existing slot is never mixed. Test: `SavePathsTests.testMigrationMovesPPSSPPSavedataWhenMemstickAlreadyExists`. |
| F7 | A crash mid cue import leaves nothing behind. | **open** | It can leave an orphan disc folder in Games/. It is harmless and is not listed. A launch sweep could remove it. |
| F8 | A deleted game stays deleted. | **open** | A crash between `remove()` saving the library and deleting the files leaves the files, and the next scan adds the game back. |
| F9 | A game keeps its saves when its file is renamed in Files. | **open** | The renamed file becomes a new row (new UUID), and deleting the old missing row deletes saves keyed by the old name. A fix needs a rename-detection design. |
| F11 | Base names are unique across Games/. | **fixed** | Cue imports now name the `.cue` sheet after its unique folder (`Crash-1/Crash-1.cue`) and match tracks only inside the same folder (`LibraryStore.swift:462`). Test: `LibraryStateMachinePropertyTests.testLibraryKeepsItsInvariantsOverAnyRunOfActions`. |
| F12 | The duplicate check flags only true copies. | **open** | `isDuplicate` (`LibraryStore.swift:745`) matches on the same size and name, or the same size and the same first and last 64 KB. Counterexample: a ROM hack that changes only the middle of a 16 MB GBA ROM, or a different game with the same file name and size, is skipped as a duplicate. A cheap fix is to compare the whole file when it is small (cartridge ROMs), keeping the fingerprint for disc images. That is a product decision on cost. |
| F13 | Kept saves are attached exactly once. | **open** | A crash between commit and attach orphans the KeptSaves entry. It is kept on disk, not lost. |
| F14 | The cover origin is recorded with the cover. | **open** | The origin is written after the image. A crash between them re-fetches the cover. |
| F15 | An N64 save merge starts from the existing save. | **open** | It starts from a blank save when the part being merged is the only one present. |
| F16 | The file system is case-insensitive and normalization-insensitive. | **assumed** | APFS default. `filesUsed` lower-cases, and everything else compares standardized paths. |

## P: Persistence formats

| ID | Invariant | Status | Evidence |
|---|---|---|---|
| P1 | One unreadable library row never empties the library or is lost on the next save. | **fixed** | The whole file decodes in one pass; if that fails, rows decode one by one. Unreadable rows (objects or JSON primitives) are kept wrapped as raw JSON, written back on `save()` and backed up once (`LibraryStore.swift`). Tests: `LibraryStoreLoadTests.testUnreadableRowKeepsOtherRowsAndSurvivesSave`, `InvariantsPropertyTests.testLibraryLoadSurvivesUnreadableRowsAndPreservesThemAcrossSave`. |
| P2 | Older library formats still decode. | **proved** | `LibraryGame.init(from:)` uses `decodeIfPresent` for every field added later. |
| P3 | Rows have unique UUIDs. | **proved** | Generated once and decoded unchanged. |

## D: PSP disc and product IDs

| ID | Invariant | Status | Evidence |
|---|---|---|---|
| D1 | A product ID is only ever ASCII `[A-Z0-9]`; `normalize` is idempotent; the bridge's `cleanDiscID` leaves a normalized ID unchanged. | **fixed** | Upper-casing turned `"UCUß10041"` into a valid-looking ID, and `\d` and `$` let other scripts' digits and a trailing newline through. Now there is an ASCII guard, `[0-9]` and `\z` (`SaveGameImporter.swift:89`, `PSPProductIDNormalizer.swift`). Model: `psp_disc_id.py`. Test: `PSPProductIDTests.testNormalizerAcceptsOnlyASCIIIDs`. |
| D2 | The game's SAVEDATA folders start with the normalized `DISC_ID`. | **assumed** | PPSSPP names folders from the game's own `gameName`, not from RetroPlay's ID. Swift's PARAM.SFO parsing differs from PPSSPP's in edge cases (param_len vs max_len, fmt, duplicate keys, root PARAM.SFO, the PBP homebrew condition), but nothing relies on the two agreeing. |
| D3 | A SAVEDATA folder has one owner: the longest library ID it belongs to. | **fixed** | Folder `ULUS1004101` was counted, imported and deleted as game ULUS10041's. `pspSaveFolderOwner` (`SaveGameImporter.swift:501`) is now used by the inventory, the save import and delete. Model: `psp_disc_id.py`. Tests: `PSPProductIDTests.testSaveFolderBelongsToLongestMatchingID`, `LibrarySaveImportTests.testPSPFolderGoesToLongestMatchingID`. `InGameSave.lastSaved` (`KeptSaves.swift:154`) still matches by prefix. It only sees one game, so for ULUS10041 it can show ULUS1004101's date. That is display only and **open**. |
| D9 | The PARAM.SFO parser and the little-endian readers work on any `Data`, including a slice whose `startIndex` is not 0. | **fixed** | The readers indexed from 0: `PSPParamSFO.discID(from: data[37...])` traps with an out-of-bounds index. No caller passes a slice today (they all pass fresh reads, `Data(contentsOf:)` or `subdata`), but `discID(from:)` is public. `value(forKey:)` now rebases a slice, and the `u16LE`/`u32LE` readers in `PSPParamSFO.swift`, `PSPProductIDExtractor.swift` and `CoverArtExtractor.swift` count from `startIndex`. Tests: `PSPProductIDTests.testParamSFOParsesSlicedData` (DISC_ID), `KeptSavesTests.testParamSFOTitleFromSlicedData` (TITLE). |
| D4 | `cleanDiscID` returns `[A-Za-z0-9]{1,16}`, and its fallback is never empty. | **proved** | `RetroPlayPPSSPPBridge.mm:115`. The fallback `GenerateFakeID` always contains letters. |
| D5 | The disc-ID hook runs before anything reads the ID. | **proved** | It runs on the boot thread while `PSP_Init` waits (`RetroPlayPPSSPPBridge.mm:380-390`). Config and memstick paths are set before boot. |
| D6 | A boot starts from a clean `g_paramSFO`. | **open** | After a failed boot, the next `rp_ppsspp_load` can see the previous game's values until PSP_Init reloads them. A possible fix, `g_paramSFO.Clear()` before `PSP_Init`, needs checking against the pinned PPSSPP. |
| D7 | Repeated `NativeInit` calls leave the VFS the same. | **open** | `g_VFS` gains a registration per init, and the memstick is a fallback there. It grows but stays correct. |
| D8 | The `ppsspp.ini` that Swift writes is read. | **open** | PPSSPP never reads it. It is dead output, and the file-loading features are forced off in code anyway. |

## B: Native bridges (AppHost/Sources)

| ID | Invariant | Status | Evidence |
|---|---|---|---|
| B1 | The audio ring is single-producer single-consumer with `0 ≤ W−R ≤ C` (C = 16384). | **proved** | `AudioRingBuffer.swift`: the producer advances only W and the consumer only R, and indices are taken mod C. Liveness assumes the target fill stays ≤ C, which holds below a 327 kHz rate. |
| B2 | The PSP present waiter's stop flag is race-free. | **fixed** | `StopWaiter` wrote it under the mutex while the waiter read it between fence waits without the mutex. It is now `std::atomic<bool>` (`RetroPlayPPSSPPVulkan.mm`). Proof: the only unlocked access is that read. |
| B3 | One game is resident at a time, so the `gHost` globals belong to it. | **proved** | Guaranteed by T2. Callbacks after unload null-check the host. |
| B4 | Audio staging holds an even sample count; `readAudio` returns ≤ `maxFrames`. | **proved** | Frames are stereo pairs, and reads are clamped. |
| B5 | Video buffers fit every core's largest frame. | **proved** | Sized from each core's `max_width` × `max_height` × bytes per pixel. `convertFrame` uses the core's pitch, which is **assumed** to be correct. |
| B6 | Every `snprintf` into a caller buffer terminates it. | **proved** | Each passes the buffer's real length (`RetroPlayPPSSPPBridge.mm:401`). |
| B7 | `engine.pause()` stops the render callback before the ring's `reset()`. | **assumed** | AVAudioEngine behaviour. |
| B8 | Libretro string pointers outlive their use; analog input is never NaN; PPSSPP save callbacks are synchronous; mGBA's audio buffer holds 8192 frames. | **assumed** | Core behaviour. |
| B9 | The libretro state size check refuses another core's state. | **proved** for "larger than `serialize_size`". The comment said truncated files were refused too, and that was wrong. It now says a smaller state goes to the core, which is **assumed** to check the length (`LibretroHost.mm:LoadState`). |
