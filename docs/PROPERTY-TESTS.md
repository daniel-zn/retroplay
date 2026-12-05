# Property tests

Every fixed bug and implicit invariant in RetroPlay mapped to the property test that guards it.

All property tests use the seeded generator in `App/Tests/RetroPlayCoreTests/PropertyTesting.swift` (`forAll`, `forAllAsync`, `SplitMix64`). High-seed sweeps can be run without code edits via:

- `RETROPLAY_PROPERTY_SCALE=<N>` — multiplies each property's case count by `N`
- `RETROPLAY_PROPERTY_SEED=<hex or dec>` — overrides the starting seed

## Fixed bugs and invariants covered by property tests

### Save states and play session lifecycle

| Bug / Invariant | Commit(s) | Property | Test |
|---|---|---|---|
| Partial quick-save write shadowed slot 0; crash mid-commit lost saves; duplicate entry IDs; failed write clobbered slots (S1–S4) | `5406d95`, `ef4b0c4` | Across random sequences of saves, crashes at `.writing`/`.pending`/mid-rotation, failed writes, deletes, battery imports and relaunches: newest finished save is always first, `Entry.id` is unique, failed writes leave slots intact, rotation resumes from the first empty slot | `SaveStateMachinePropertyTests.testQuickSavesSurviveAnyCrashImportAndRelaunch` |
| `FreshBoot.isPending` missed a `.pending` quick save left by a crash (found by property sweep, seed `0x5eed2032`) | `f4f3bf0` | `FreshBoot` matches `listQuickSaves` across every crash point including leftover `quick.pending.state` | `SaveStateMachinePropertyTests.testQuickSavesSurviveAnyCrashImportAndRelaunch` |
| Concurrent quick-save writers (Quit / Import / Background / Manual) interleaved across `await hadRuntimeError()` (T4) | `1dfc3f4`, `812de48` | At most one quick-save write is ever in flight, only while `busy` is held, never after `leave()`, and never on a core that hit a runtime error | `PlaySessionStateMachinePropertyTests.testPlaySessionStateMachineHoldsAllInvariants` |
| Quit auto-save lacked a background task (L4) | `812de48` | Both background auto-save and Quit auto-save run inside a balanced `beginBackgroundTask`/`end` scope | `PlaySessionStateMachinePropertyTests.testBackgroundAndQuitSavesAlwaysHoldBackgroundTask` |
| N64 auto-resume could be overwritten before landing (T5); `didFirstFrame` timing | `a72826a`, `3e37837` | No save is written while `autoResumePending` is true; slot 0 is never overwritten before N64 auto-resume finishes | `PlaySessionStateMachinePropertyTests.testN64NeverOverwritesSlotZeroBeforeAutoResumeLands` |
| Foreground return while paused or after background save left the core frozen (found by property sweep, seed `0x5eed2045`) | `3e37837`, `6333d11` | Returning to `.active` with menu closed and no in-flight save/import resumes the core; never resumes while `busy` or `importingSave` is held | `PlaySessionStateMachinePropertyTests.testForegroundActiveSessionNeverStaysPaused`, `testPlaySessionStateMachineHoldsAllInvariants` |
| Battery save import raced with in-flight `boot()` / `restart`, installing while a core was live (found by property sweep, seed `0x5eed209c`) | `6333d11` | `performSaveImport` cancels pending loads, invalidates in-flight boots, and never installs a battery save while a core is running | `PlaySessionStateMachinePropertyTests.testPlaySessionStateMachineHoldsAllInvariants` |
| `PlaySessionToken`, `PlaybackResumePolicy`, `LeavePlayPolicy`, `PlayLoadReducer`, `PlayLoadActionCoordinator` contracts | `a72826a`, `812de48` | Tokens supersede strictly; resume/leave policies hold across all flags; load reducer rejects overlapping loads; coordinator cancels superseded tickets | `UIStatePropertyTests.testPlaybackPoliciesAndLoadReducerContracts`, `testPlayLoadActionCoordinatorSupersedesAndCancelsOldTickets` |

### Library, imports, persistence and file safety

| Bug / Invariant | Commit(s) | Property | Test |
|---|---|---|---|
| Import name clash | `0e72422` | Stored name keeps its extension, uses a free base, and picks the lowest free `-N` | `LibraryImportPropertyTests.testAClashingNameGetsAFreeNumberedName` |
| Legacy raw titles cleaned on load | `65e45e1` | Raw-named rows are cleaned once; custom names are never overwritten; second load is a no-op | `LibraryImportPropertyTests.testLegacyTitlesAreCleanedOnceAndCustomNamesNever` |
| Multi-disc `.cue` sheets collided on inner base name (F11) and stole tracks from sibling folders (found by property sweep, seeds `0x5eed2027`, `0x5eed2034`, `0x5eed203b`) | `ea677c8` | Every game has a unique base name across `Games/`; `.cue` sheets name after their folder and match tracks only in the same folder; concurrent imports linearize cleanly | `LibraryStateMachinePropertyTests.testLibraryKeepsItsInvariantsOverAnyRunOfActions` |
| Deleting a game removed another row's game file or `.cue` track (F1) | `1c2488f` | Deleting any subset of games never removes a file or track still used by any surviving row | `InvariantsPropertyTests.testDeletingGamesNeverRemovesAnotherRowsFileOrCueTrack` |
| Legacy migrations skipped `Documents/PPSSPP/PSP/SAVEDATA` once memstick existed (F6) or risked clobbering existing saves (F4) | `3744f03` | Legacy migrations move non-colliding data, never overwrite existing files or PSP slots, and are idempotent | `InvariantsPropertyTests.testLegacyMigrationsMoveNonCollidingDataNeverOverwriteAndAreIdempotent` |
| One unreadable row emptied `library.json` (P1); primitive JSON elements crashed `JSONSerialization` (found by property test) | `dfea23f`, `4f8e3ea` | Unreadable object or primitive rows keep all valid rows readable and survive `save()` verbatim; corrupt top-level JSON is backed up verbatim | `InvariantsPropertyTests.testLibraryLoadSurvivesUnreadableRowsAndPreservesThemAcrossSave`, `testCorruptTopLevelLibraryJSONIsBackedUpVerbatim` |
| Kept saves attachment and ambiguity handling | `InvariantsPropertyTests` | Attach picks the newest kept save, never overwrites an existing save, and preserves ambiguous matches | `InvariantsPropertyTests.testKeptSavesAttachPicksNewestNeverOverwritesAndKeepsAmbiguous` |
| Embedded ROM/ISO cover extraction on arbitrary/truncated bytes | `InvariantsPropertyTests` | `CoverArtExtractor` never crashes on arbitrary bytes and returns only valid PNG headers | `InvariantsPropertyTests.testCoverArtExtractorNeverCrashesAndReturnsValidPNGHeader` |
| Box art missed server spellings; grouped lookup drift | `0a92cfe`, `70965c5` | Titles match with `_` spellings, `&`/`and`, case, extension and tags; grouped lookup equals naive scan | `LibraryPropertyTests.testATitleMatchesHoweverTheServerSpellsIt`, `testGroupedLookupPicksWhatCheckingEveryNameWould` |
| Search by words, accents, system name | `6aa312f` | Any subset of words finds the title; system name lists only that system's games | `LibraryPropertyTests.testAnyOfATitlesWordsFindIt`, `testASystemsNameListsItsGamesOnly` |
| Title glitch timer in the past; unreadable burst | `501e370`, `6a9f784` | Next change is strictly later; nothing changes before it; bursts keep timings and hack at most half the glyphs | `LibraryPropertyTests.testNextChangeIsLaterAndNothingChangesBefore`, `testBurstsKeepTheirTimings`, `testAGlitchedTitleStillReads` |
| Import progress popover button vanished while status was open | `beefd6e`, `7c973f5` | `GameImports` state machine preserves totals/counts and `showsButton` stays true whenever imports are running or the status popover is open | `UIStatePropertyTests.testGameImportsStateMachineAndButtonVisibility` |
| Library sort order stability | `bf907af`, `3dad428` | Every `LibrarySort` mode is deterministic, total, preserves elements, and is idempotent | `UIStatePropertyTests.testLibrarySortOrderingAndIdempotency` |
| Cover prefetch order, custom covers, recent searches | `0e10416`, `828b714`, `0210b88` | Prefetch order stays in-bounds, unique and centered on anchor; custom covers match case-insensitive leaf base name; recent searches cap/dedupe/round-trip | `UIStatePropertyTests.testCoverArtPrefetchOrderInvariants`, `testCustomCoversMatchesByCaseInsensitiveLeafBaseName`, `testRecentSearchesInvariantsAndCodableRoundTrip` |

### Save import, N64 saves and PSP disc/product IDs

| Bug / Invariant | Commit(s) | Property | Test |
|---|---|---|---|
| Save scan missed saves in layouts; empty SMB/iCloud listings; silent drops at limits | `6065653`, `a941cd3`, `0029df1`, `6bcc886`, `d478dce`, `653816c`, `8bdfc50`, `a57907e` | Every battery save and PSP slot (any case) is found once; folders listed empty are read from their zipped copy; under any limits nothing is silently dropped | `SaveImportPropertyTests.testScanFindsEverySaveInAnyFolderLayout`, `testFoldersListedEmptyAreReadFromTheirZippedCopy`, `testNoSaveIsMissedSilentlyUnderAnyLimits` |
| Entry-budget truncation inside a mixed-case PSP slot misclassified internal `SLOT.SAV` as a standalone battery save (found by 30× sweep, seed `0x5eed209d`) | `113c5fe` | Under any depth/entry/candidate limit, scanned candidates are always a subset of real saves and truncated PSP/Vita slots never emit internal files or bogus missing-metadata skips | `SaveImportPropertyTests.testNoSaveIsMissedSilentlyUnderAnyLimits`, `SaveImportWalkTests.testTruncatedPSPSlotListingDoesNotMisclassifyInternalSavesOrReportMissingMetadata` |
| PSP save slot case matching and `PARAM.SFO` parsing | `6bcc886`, `a941cd3`, `0029df1`, `a57907e` | A slot belongs to its game in any case and to no other; `PARAM.SFO` returns the named ID and never crashes on arbitrary bytes | `SaveImportPropertyTests.testASlotBelongsToItsGameInAnyCase`, `testParamSFOGivesTheProductIDItNames`, `testParamSFOSurvivesAnyBytes` |
| N64 loose saves merge, byte swapping, controller paks, folder hints | `37beb24` | Merge writes only its regions; regions tile; word swap is involutive; pak reads either byte order; four-pak slots extract cleanly; SRA/FLA follow folder hints; wrong sizes refused | `N64SavePropertyTests` (7 tests) |
| PSP disc ID path escape / instability | `e03a0dd` | Cleaned ID is alphanumeric, ≤ 16 chars, idempotent, and never escapes its folder | `RetroPlayHostTests.PSPDiscIDPropertyTests` |
| PSP product ID from `.cso` vs `.iso` | `488538e` | `.cso` and `.iso` give the same ID for any block layout; truncated/corrupted/garbage images never crash and return only valid IDs or nil | `PSPProductIDPropertyTests.testCSOAndISOGiveTheSameIDForAnyBlockLayout`, `testTruncatedCSOGivesTheIDOrNothing`, `testCorruptedCSONeverCrashesAndGivesOnlyValidIDs`, `testGarbageGivesNoID` |
| Non-ASCII digits / trailing newline in product ID (D1) | `1f2e4c1` | `PSPProductIDNormalizer` accepts only ASCII `[A-Z0-9]` with no trailing newline and is idempotent | `PSPProductIDPropertyTests.testNormalizerAcceptsOnlyASCIIAndIsIdempotent` |
| Prefix-overlapping PSP product IDs misattributed saves (D3) | `1f2e4c1` | `pspSaveFolderOwner`, `PSPSavedataInventory`, and `GameArtifactCleanup` agree that every slot belongs solely to its longest matching library ID | `PSPProductIDPropertyTests.testOverlappingPSPProductIDsAgreeAcrossOwnerInventoryAndCleanup` |
| Sliced `Data` (non-zero `startIndex`) trapped `PARAM.SFO` and LE readers (D9) | `12c3b6b`, `03e12cf` | `PSPParamSFO.discID` and `title` produce identical results for slices at arbitrary non-zero `startIndex` | `PSPProductIDPropertyTests.testParamSFOParsesNonZeroStartIndexSlicesIdentically` |

### Cover Flow, controls and audio

| Bug / Invariant | Commit(s) | Property | Test |
|---|---|---|---|
| Cover Flow stretching, overlap, tap areas, runaway swipes, rest | `22ac2fc`, `ad40c4d`, `91da2ea`, `d36ed8f` | Covers fit unstretched inside bounds, never pass each other, tap areas follow drawn covers, row rests on a cover, swipes are monotone and bounded, page rest is stable | `CoverFlowPropertyTests` (16 tests) |
| Analog stick direction, deadzone jump, path dependence, PSP square range | `baef1b4`, `f988c9a`, `6e65afa`, `7f726b8` | Reads in touch direction ≤ 1, full at rim, monotone past deadzone, depends only on current thumb position, maps circle to PSP square | `PlayPropertyTests.testStickReadsInTheTouchsDirectionUpToFullTilt`, `testStickGrowsSmoothlyWithThePush`, `testStickDependsOnlyOnWhereTheThumbIs`, `testRoundStickFillsThePSPsSquare` |
| D-pad opposites, analog clamp, DS touch bounds | `f89c9d6` | Analog stays within magnitude; D-pad never presses opposites; DS touch stays on screen | `PlayPropertyTests.testAnalogStaysWithinItsMagnitude`, `testDPadNeverPressesOpposites`, `testDSTouchStaysOnTheScreen` |
| Pause menu presses leaked into the game | `4f24c21`, `ed23560` | Game sees nothing while menu is open; held buttons require release after close | `PlayPropertyTests.testMenuPressesNeverReachTheGame` |
| Touch controls hidden without controller | `0c8e69f` | No connected controller always shows touch controls | `PlayPropertyTests.testNoControllerAlwaysShowsTheTouchControls` |
| Landscape centre row splitting and fallback styles | `d8ddc29`, `d62d9e2`, `19d45e0` | Split preserves order with extra on right and non-negative gaps; fallback styles only shrink | `PlayPropertyTests.testTheCentreRowSplitsInOrder`, `testRowStylesOnlyGetSmaller` |
| Pad redraw isolation and multi-touch/controller merge | `b9750f5`, `ce89362` | Updating one control invalidates only its own `withObservationTracking` slice; merged touch + controller state and `releaseAll()` hold across random sequences | `UIStatePropertyTests.testPadInputModelObservationIsolationAndMergeStateMachine` |
| Audio ring FIFO and overflow | `5028062` | Single-producer single-consumer ring preserves FIFO order and drops only overflow | `PlayPropertyTests.testAudioRingIsAFirstInFirstOutQueue` |

## Not property-tested (and why)

- **Typography table** (`a333dcc`, `17844b1`, `256f535`, `a11d3a0`): `TypeScale` is a fixed 11-entry table; `TypeScaleTests` already checks every entry exhaustively.
- **SwiftUI layout & view chrome** (`3ec5a1e`, `63da2c0`, `edd8fee`, `10c7645`, `70b2669`): pure view geometry (`ViewThatFits`, lifted cover, caption, popover anchor) stays covered by `RetroPlayAppTests` UI tests; the state logic behind them (`GameImports.showsButton`, `PadInputModel`, `RowStyles`) is property-tested above.
- **Native GPU / C++ threading & vendored cores** (`9ae59a4`, `4be13b6`, `500d819`, B2 `std::atomic<bool>` stop flag in `RetroPlayPPSSPPVulkan.mm`): hardware/GPU renderer and C++ synchronization invariants are verified by code proof (`docs/invariants.md`) and device/host tests rather than randomized Swift generators.
