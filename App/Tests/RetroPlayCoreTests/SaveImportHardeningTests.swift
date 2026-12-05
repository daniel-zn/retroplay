// SPDX-License-Identifier: GPL-3.0-or-later
import UniformTypeIdentifiers
import XCTest
@testable import RetroPlayCore

/// Save import hardening, review regressions, and real-world folder naming: hints, second cards,
/// symlinks, TOCTOU changes, fresh-boot markers, session locking, PSP bounds/swaps, and foreign trees.
final class SaveImportHardeningTests: SaveImportTestCase {
    private func savedataNames() throws -> [String] {
        try fm.contentsOfDirectory(atPath: paths.pspSavedataDirectory.path).filter { !$0.hasPrefix(".") }.sorted()
    }

    private func setDate(_ url: URL, _ date: Date) throws {
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    // MARK: Hints & memory cards

    /// A folder system hint that disagrees with the only matching game refuses the save.
    func testConflictingFolderHintIsRefusedEvenWithOneMatch() throws {
        try write("saves/melonDS/Chrono Trigger.sav", size: 524_288)
        let batch = plan(games: [game("Chrono Trigger.sfc", .snes)])
        XCTAssertTrue(batch.items.isEmpty, "\(batch.items.map(\.sourceName))")
        XCTAssertTrue(try XCTUnwrap(skipReason("Chrono Trigger.sav", in: batch)).contains("DS"))
    }

    /// An embedded ROM extension that disagrees with the matching game's system refuses the save.
    func testConflictingRomExtensionInNameIsRefused() throws {
        try write("Chrono Trigger.gba.sav")
        let batch = plan(games: [game("Chrono Trigger.sfc", .snes)])
        XCTAssertTrue(batch.items.isEmpty, "\(batch.items.map(\.sourceName))")
        XCTAssertNotNil(skipReason("Chrono Trigger.gba.sav", in: batch))
    }

    /// Contradictory folder and filename system hints choose neither system and report the conflict.
    func testNameAndFolderThatDisagreeChooseNeitherSystem() throws {
        let source = try write("Snes9x/Chrono Trigger.nds.sav", size: 524_288)
        let batch = plan([source.deletingLastPathComponent()], games: [game("Chrono Trigger.sfc", .snes)])
        XCTAssertTrue(batch.items.isEmpty, "\(batch.items.map(\.sourceName))")
        XCTAssertTrue(try XCTUnwrap(batch.skipped.first?.reason).contains("folder says"))
    }

    /// A hinted system still matches games by normalized title (stripping region tags).
    func testHintedSystemStillMatchesItsNormalizedTitle() throws {
        let source = try write("melonDS/Chrono Trigger.sav", size: 524_288)
        let ds = game("Chrono Trigger (USA).nds", .nds)
        let snes = game("Chrono Trigger.sfc", .snes)
        let batch = plan([source.deletingLastPathComponent()], games: [snes, ds])
        XCTAssertEqual(batch.items.map(\.game.id), [ds.id], "\(batch.skipped)")
    }

    /// DuckStation slot-2 PS1 memory cards (_2.mcd) are refused instead of overwriting slot 1.
    func testDuckStationSecondCardIsRefused() throws {
        try write("memcards/Crash Bandicoot (USA)_2.mcd", size: 131_072)
        let batch = plan(games: [game("Crash Bandicoot (USA).cue", .ps1)])
        XCTAssertTrue(batch.items.isEmpty)
        XCTAssertTrue(try XCTUnwrap(skipReason("_2.mcd", in: batch)).contains("card 2"))
    }

    /// A _1 card suffix identifies card 1 of the base title rather than matching a numbered sequel.
    func testFirstCardSuffixDoesNotFallThroughToANumberedTitle() throws {
        let sequel = game("Crash 1.cue", .ps1)
        try write("Crash_1.mcd", size: 131_072)
        let batch = plan(games: [sequel])
        XCTAssertFalse(batch.items.contains { $0.gameIDs.contains(sequel.id) })
        XCTAssertEqual(batch.forMissingGames.map(\.game.systemID), [.ps1])
    }

    // MARK: Links & TOCTOU safety

    /// Symlinked battery saves are refused instead of following links outside the picked folder.
    func testSymlinkedSaveIsNotImported() throws {
        let real = try write("Zelda.sav", under: root.appendingPathComponent("Elsewhere"))
        try fm.createSymbolicLink(at: pick.appendingPathComponent("Zelda.sav"), withDestinationURL: real)
        let batch = plan(games: [game("Zelda.nes", .nes)])
        XCTAssertTrue(batch.items.isEmpty)
        XCTAssertTrue(try XCTUnwrap(skipReason("Zelda.sav", in: batch)).contains("Links"))
    }

    /// A PSP SAVEDATA folder containing a symlink is refused.
    func testPSPFolderWithALinkInsideIsNotImported() throws {
        let slot = try pspSave("SAVEDATA/UCUS98737DATA00")
        let real = try write("ICON0.PNG", size: 10, under: root.appendingPathComponent("Elsewhere"))
        try fm.createSymbolicLink(at: slot.appendingPathComponent("ICON0.PNG"), withDestinationURL: real)
        let batch = plan(games: [psp("God of War", "UCUS98737")])
        XCTAssertTrue(batch.items.isEmpty)
        XCTAssertTrue(try XCTUnwrap(skipReason("UCUS98737DATA00", in: batch)).contains("links"))
    }

    /// A battery save truncated between planning and commit fails cleanly and preserves the existing save.
    func testSourceTruncatedAfterTheSummaryIsNotInstalled() throws {
        let zelda = game("Zelda.gba", .gba)
        let dest = paths.sramURL(forRelativeROMPath: zelda.relativePath)
        try Data(repeating: 1, count: 8_192).write(to: dest)
        let source = try write("Zelda.sav", fill: 2)
        let batch = plan(games: [zelda])
        XCTAssertEqual(batch.items.count, 1)
        try Data().write(to: source)

        let outcome = LibrarySaveImporter().commit(batch, replaceExisting: true, paths: paths, fileManager: fm)
        XCTAssertTrue(outcome.imported.isEmpty)
        XCTAssertEqual(outcome.failed.count, 1)
        XCTAssertEqual(try Data(contentsOf: dest), Data(repeating: 1, count: 8_192))
        XCTAssertEqual(try leftovers(in: paths.savesDirectory), [])
    }

    /// A PSP folder whose PARAM.SFO disappears after planning fails without harming the existing slot.
    func testPSPFolderEmptiedAfterTheSummaryLeavesTheOldSlot() throws {
        let gow = psp("God of War", "UCUS98737")
        let existing = paths.pspSavedataDirectory.appendingPathComponent("UCUS98737DATA00", isDirectory: true)
        try fm.createDirectory(at: existing, withIntermediateDirectories: true)
        try Data("OLD".utf8).write(to: existing.appendingPathComponent("PARAM.SFO"))
        let slot = try pspSave("SAVEDATA/UCUS98737DATA00")
        let batch = plan(games: [gow])
        XCTAssertEqual(batch.items.count, 1)
        try fm.removeItem(at: slot.appendingPathComponent("PARAM.SFO"))

        let outcome = LibrarySaveImporter().commit(batch, replaceExisting: true, paths: paths, fileManager: fm)
        XCTAssertEqual(outcome.failed.count, 1)
        XCTAssertEqual(try Data(contentsOf: existing.appendingPathComponent("PARAM.SFO")), Data("OLD".utf8))
        XCTAssertEqual(try leftovers(in: paths.pspSavedataDirectory), [])
    }

    /// A battery save that grows beyond the system limit after planning is rejected before copying.
    func testBatteryFileThatGrewAfterTheSummaryIsNotCopied() throws {
        let source = try write("Zelda.sav")
        let batch = plan([source], games: [game("Zelda.nes", .nes)])
        XCTAssertEqual(batch.items.count, 1)
        try Data(count: 2 << 20).write(to: source)
        let counting = TestFileManager()

        let outcome = LibrarySaveImporter().commit(batch, replaceExisting: true, paths: paths, fileManager: counting)
        XCTAssertEqual(outcome.failed.count, 1)
        XCTAssertEqual(counting.copies, 0)
    }

    /// A PSP folder that grows past the entry limit after planning stops copying early and leaves nothing installed.
    func testPSPFolderThatGrewAfterTheSummaryStopsCopyingEarly() throws {
        let slot = try pspSave("UCUS98737DATA00")
        let batch = plan([slot], games: [psp("God of War", "UCUS98737")])
        XCTAssertEqual(batch.items.count, 1)
        for index in 0..<400 { try write("UCUS98737DATA00/F\(index).BIN", size: 1) }
        let counting = TestFileManager()

        let outcome = LibrarySaveImporter().commit(batch, replaceExisting: true, paths: paths, fileManager: counting)
        XCTAssertEqual(outcome.failed.count, 1)
        XCTAssertLessThan(counting.copies, 300)
        XCTAssertFalse(fm.fileExists(atPath: paths.pspSavedataDirectory.appendingPathComponent("UCUS98737DATA00").path))
    }

    // MARK: Fresh-boot markers & session locking

    /// Failure to write the fresh-boot marker aborts commit before overwriting the existing save.
    func testMarkerFailureLeavesTheSaveUntouched() throws {
        let zelda = game("Zelda.gba", .gba)
        let dest = paths.sramURL(forRelativeROMPath: zelda.relativePath)
        try Data(repeating: 1, count: 8_192).write(to: dest)
        try write("Zelda.sav", fill: 2)
        let markers = paths.freshBootMarkerURL(for: zelda.id).deletingLastPathComponent()
        try fm.createDirectory(at: markers.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: markers)

        let outcome = LibrarySaveImporter().commit(plan(games: [zelda]), replaceExisting: true, paths: paths, fileManager: fm)
        XCTAssertTrue(outcome.imported.isEmpty)
        XCTAssertEqual(outcome.failed.count, 1)
        XCTAssertEqual(try Data(contentsOf: dest), Data(repeating: 1, count: 8_192))
    }

    /// Failed validation during commit writes no fresh-boot marker.
    func testFailedValidationLeavesNoFreshBootMarker() throws {
        let target = game("Zelda.gba", .gba)
        let source = try write("Zelda.sav")
        let batch = plan([source], games: [target])
        try Data().write(to: source)

        let outcome = LibrarySaveImporter().commit(batch, replaceExisting: true, paths: paths)
        XCTAssertEqual(outcome.failed.count, 1)
        XCTAssertFalse(FreshBoot.isPending(target.id, system: .gba, paths: paths))
    }

    /// A failed install restores each game's prior fresh-boot marker (or removes a newly created one).
    func testFailedInstallRestoresThePreviousMarker() throws {
        let marked = game("Zelda.gba", .gba)
        let unmarked = game("Mario.gba", .gba)
        try FreshBoot.mark(marked.id, at: Date(timeIntervalSince1970: 1_000), paths: paths)
        let before = FreshBoot.marker(marked.id, paths: paths)
        try write("Zelda.sav")
        try write("Mario.sav")
        let batch = plan(games: [marked, unmarked])
        XCTAssertEqual(batch.items.count, 2)

        let outcome = LibrarySaveImporter().commit(batch, replaceExisting: true, paths: paths, fileManager: TestFileManager(maxAllowedMoves: 0))
        XCTAssertEqual(outcome.failed.count, 2)
        XCTAssertEqual(FreshBoot.marker(marked.id, paths: paths), before)
        XCTAssertNil(FreshBoot.marker(unmarked.id, paths: paths))
    }

    /// A newer staged state from a crashed fresh session does not clear fresh-boot protection.
    func testCrashedPendingStateKeepsTheProtection() throws {
        let target = game("Mario.z64", .n64)
        let old = try SaveStateStore.quickSaveURL(system: .n64, gameID: target.id, paths: paths)
        try Data([1]).write(to: old)
        try setDate(old, Date(timeIntervalSince1970: 1))
        try FreshBoot.mark(target.id, paths: paths)
        let pending = try SaveStateStore.stagingSaveURL(system: .n64, gameID: target.id, paths: paths)
        try Data([0]).write(to: pending)
        try setDate(pending, Date().addingTimeInterval(60))
        XCTAssertTrue(FreshBoot.isPending(target.id, system: .n64, paths: paths))
    }

    /// AutoResumeLoader never falls back to a pre-import save state when the post-import state fails to load.
    @MainActor
    func testResumeNeverFallsBackToAStateFromBeforeTheImport() async throws {
        let target = game("Mario.z64", .n64)
        let dir = SaveStateStore.quickSaveDirectory(system: .n64, gameID: target.id, paths: paths)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let preImport = dir.appendingPathComponent("quick-1.state")
        try Data([1]).write(to: preImport)
        try setDate(preImport, Date(timeIntervalSince1970: 1))
        let newer = try SaveStateStore.quickSaveURL(system: .n64, gameID: target.id, paths: paths)
        try Data([2]).write(to: newer)
        try setDate(newer, Date(timeIntervalSince1970: 200))
        let core = RecordingCore(systemID: .n64)
        core.failing = [newer.lastPathComponent]

        let status = await AutoResumeLoader.apply(core: core, system: .n64, gameID: target.id, paths: paths, notBefore: Date(timeIntervalSince1970: 100))
        XCTAssertNotEqual(status, .loaded)
        XCTAssertNil(core.loaded)
    }

    /// SaveImportSessions allows one active session and ignores cancel/stale events while committing.
    @MainActor
    func testOverlappingImportsCanNotUnlockLaunchingWhileOneWrites() {
        let sessions = SaveImportSessions()
        let a = try! XCTUnwrap(sessions.beginScan())
        XCTAssertNil(sessions.beginScan())
        XCTAssertFalse(sessions.allowsImporting)
        XCTAssertTrue(sessions.scanFinished(a))
        XCTAssertTrue(sessions.beginCommit(a, gameOpen: false))
        sessions.cancel(a)
        XCTAssertFalse(sessions.scanFinished(a))
        XCTAssertEqual(sessions.phase, .committing)
        XCTAssertFalse(sessions.allowsLaunchingGames)
        sessions.end(a)
        XCTAssertTrue(sessions.allowsLaunchingGames)
    }

    /// A late completion from a cancelled scan cannot advance or terminate a newer session.
    @MainActor
    func testALateCompletionOfAnEndedScanIsIgnored() {
        let sessions = SaveImportSessions()
        let a = try! XCTUnwrap(sessions.beginScan())
        sessions.cancel(a)
        let b = try! XCTUnwrap(sessions.beginScan())
        XCTAssertFalse(sessions.scanFinished(a))
        XCTAssertFalse(sessions.beginCommit(a, gameOpen: false))
        sessions.end(a)
        XCTAssertEqual(sessions.phase, .scanning)
        XCTAssertTrue(sessions.scanFinished(b))
        XCTAssertFalse(sessions.beginCommit(b, gameOpen: true))
        XCTAssertEqual(sessions.phase, .reviewing)
    }

    // MARK: Extensions & limits

    /// In-game import continues accepting all legacy battery save extensions across every battery-save system.
    func testInGameImportTakesEveryExtensionItTookBefore() throws {
        let legacy = ["sav", "srm", "eep", "fla", "sra", "mpk", "mcr"]
        for system in SystemID.allCases where system != .psp && system != .n64 && system != .atari7800 {
            for ext in legacy {
                let source = try write("\(system.rawValue)/Game.\(ext)")
                let target = LibraryGame(displayName: "Game", systemID: system, relativePath: "Game.rom")
                XCTAssertNoThrow(try SaveGameImporter().planImport(from: source, for: target, paths: paths, fileManager: fm), "\(system) .\(ext)")
            }
        }
        let n64 = try write("n64/Game.srm", size: 296_960)
        XCTAssertNoThrow(try SaveGameImporter().planImport(from: n64, for: game("Game.z64", .n64), paths: paths, fileManager: fm))
    }

    /// Library folder scan accepts both RetroPlay (.sav) and RetroArch (.srm) battery extensions.
    func testLibraryScanTakesRetroPlayAndRetroArchExtensions() throws {
        let ff7 = game("FF7.cue", .ps1)
        let kirby = game("Kirby.nds", .nds)
        try write("FF7.sav", size: 131_072)
        try write("Kirby.srm", size: 524_288)
        XCTAssertEqual(Set(plan(games: [ff7, kirby]).items.map(\.game.id)), [ff7.id, kirby.id])
    }

    /// Directly picked PSP folders count toward maxCandidates and flag truncation.
    func testPickedPSPFoldersCountTowardTheLimits() throws {
        let slots = try (0..<10).map { try pspSave(String(format: "UCUS98737DATA%02d", $0)) }
        let scan = SaveFolderScanner.scan(slots, limits: SaveScanLimits(maxCandidates: 3), fileManager: fm)
        XCTAssertEqual(scan.candidates.count, 3)
        XCTAssertTrue(scan.truncated)
    }

    /// PSP folders with too many files, too many directories, or excessive nesting are refused.
    func testOversizedOrDeepPSPFolderIsRefused() throws {
        let gow = psp("God of War", "UCUS98737")
        try pspSave("SAVEDATA/UCUS98737DATA00", extraFiles: 300)
        let tooManyFiles = plan(games: [gow])
        XCTAssertTrue(tooManyFiles.items.isEmpty)
        XCTAssertTrue(try XCTUnwrap(skipReason("UCUS98737DATA00", in: tooManyFiles)).contains("Too big"))

        let manyDirs = try pspSave("Dirs/UCUS98737DATA01")
        for index in 0..<300 { try fm.createDirectory(at: manyDirs.appendingPathComponent("empty-\(index)"), withIntermediateDirectories: true) }
        XCTAssertTrue(plan([manyDirs], games: [gow]).items.isEmpty)

        let deep = try pspSave("Deep/UCUS98737DATA02")
        try write("Deep/UCUS98737DATA02/a/b/c/d/e/f/DATA.BIN", size: 3)
        XCTAssertTrue(plan([deep], games: [gow]).items.isEmpty)
    }

    /// Validating PARAM.SFO stays within the PSP folder entry budget instead of listing huge folders eagerly.
    func testFindingPARAMSFOStaysWithinTheEntryBudget() throws {
        let slot = pick.appendingPathComponent("UCUS98737DATA00")
        try write("UCUS98737DATA00/README.TXT", size: 3)
        for index in 0..<300 { try write("UCUS98737DATA00/F\(index).BIN", size: 1) }
        let recording = TestFileManager()
        XCTAssertThrowsError(try SaveGameImporter.validatePSPFolderContents(slot, fileManager: recording))
        XCTAssertLessThanOrEqual(recording.largestListing, SaveGameImporter.pspFolderMaxEntries)
    }

    // MARK: Crash-safe PSP replace & unreadable subfolder

    /// PSP slot replacement never leaves the slot missing or leaves .import temp folders when later moves fail.
    func testPSPReplaceNeverLeavesTheSlotMissing() throws {
        let gow = psp("God of War", "UCUS98737")
        let existing = paths.pspSavedataDirectory.appendingPathComponent("UCUS98737DATA00", isDirectory: true)
        try fm.createDirectory(at: existing, withIntermediateDirectories: true)
        try Data("OLD".utf8).write(to: existing.appendingPathComponent("PARAM.SFO"))
        try pspSave("SAVEDATA/UCUS98737DATA00")
        let batch = plan(games: [gow])

        _ = LibrarySaveImporter().commit(batch, replaceExisting: true, paths: paths, fileManager: TestFileManager(maxAllowedMoves: 1))
        XCTAssertEqual(try Data(contentsOf: existing.appendingPathComponent("PARAM.SFO")), Data("PSF".utf8))
        XCTAssertEqual(try leftovers(in: paths.pspSavedataDirectory), [])
    }

    /// Leftover .import temp folders from an interrupted import are cleaned up on the next commit.
    func testLeftoversOfAnInterruptedImportAreCleared() throws {
        let junk = paths.pspSavedataDirectory.appendingPathComponent(".import-\(UUID().uuidString)-UCUS98737DATA00", isDirectory: true)
        try fm.createDirectory(at: junk, withIntermediateDirectories: true)
        try pspSave("SAVEDATA/UCUS98737DATA00")
        let outcome = LibrarySaveImporter().commit(plan(games: [psp("God of War", "UCUS98737")]), replaceExisting: true, paths: paths, fileManager: fm)
        XCTAssertEqual(outcome.imported.count, 1)
        XCTAssertEqual(try leftovers(in: paths.pspSavedataDirectory), [])
    }

    /// A failed atomic swap leaves the old PSP slot untouched and cleans up all .import leftovers.
    func testFailedSwapLeavesTheOldSlotAndNoLeftovers() throws {
        let existing = paths.pspSavedataDirectory.appendingPathComponent("UCUS98737DATA00", isDirectory: true)
        try fm.createDirectory(at: existing, withIntermediateDirectories: true)
        try Data("OLD".utf8).write(to: existing.appendingPathComponent("PARAM.SFO"))
        let slot = try pspSave("UCUS98737DATA00")
        let item = try XCTUnwrap(plan([slot], games: [psp("God of War", "UCUS98737")]).items.first)

        XCTAssertThrowsError(try SaveGameImporter().commitImport(
            plan: item.plan, from: slot, overwrite: true, swap: { _, _ in throw SaveGameImportError.copyFailed("injected") }
        ))
        XCTAssertEqual(try Data(contentsOf: existing.appendingPathComponent("PARAM.SFO")), Data("OLD".utf8))
        XCTAssertEqual(try leftovers(in: paths.pspSavedataDirectory), [])
    }

    /// An unreadable subfolder inside a PSP slot fails commit rather than installing a partial save.
    func testUnreadablePSPSubfolderDoesNotInstallAPartialSave() throws {
        let slot = try pspSave("UCUS98737DATA00")
        let data = try write("UCUS98737DATA00/DATA/PROGRESS.BIN", size: 16)
        let batch = plan([slot], games: [psp("God of War", "UCUS98737")])
        XCTAssertEqual(batch.items.count, 1)
        let dest = paths.pspSavedataDirectory.appendingPathComponent("UCUS98737DATA00")
        try fm.createDirectory(at: dest.appendingPathComponent("DATA"), withIntermediateDirectories: true)
        try Data("OLD".utf8).write(to: dest.appendingPathComponent("PARAM.SFO"))
        let progress = dest.appendingPathComponent("DATA/PROGRESS.BIN")
        try Data("OLD PROGRESS".utf8).write(to: progress)
        try lock(data.deletingLastPathComponent())

        let outcome = LibrarySaveImporter().commit(batch, replaceExisting: true, paths: paths)
        XCTAssertTrue(outcome.imported.isEmpty)
        XCTAssertEqual(try? Data(contentsOf: progress), Data("OLD PROGRESS".utf8))
    }

    // MARK: Task cancellation

    /// A cancelled Swift Task stops scan, plan, and commit without writing any files.
    func testCancelledTaskScanPlanAndCommitWriteNothing() async throws {
        let zelda = game("Zelda.gba", .gba)
        let source = try write("Zelda.sav")
        let batch = plan([source], games: [zelda])
        XCTAssertEqual(batch.items.count, 1)
        let paths = self.paths!
        let games = [zelda]

        let (scan, replanned, outcome) = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let scan = SaveFolderScanner.scan([source.deletingLastPathComponent()])
            let replanned = LibrarySaveImporter().plan(SaveFolderScanner.scan([source]), games: games, paths: paths)
            return (scan, replanned, LibrarySaveImporter().commit(batch, replaceExisting: true, paths: paths))
        }.value

        XCTAssertTrue(scan.candidates.isEmpty)
        XCTAssertTrue(replanned.items.isEmpty)
        XCTAssertTrue(outcome.imported.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: paths.sramURL(forRelativeROMPath: zelda.relativePath).path))
    }

    // MARK: Real folder names & other-system backup trees

    /// PSP save folder names containing dashes are accepted and preserved verbatim.
    func testPSPSaveNameWithADashIsImported() throws {
        try pspSave("PSP/Gran Turismo/2026-10-30/UCUS98632-GAMEDAT")
        let batch = plan(games: [psp("Gran Turismo", "UCUS98632")])
        XCTAssertEqual(batch.items.map(\.plan.destinationURL.lastPathComponent), ["UCUS98632-GAMEDAT"], "\(batch.skipped)")
    }

    /// Mixed-case PSP slot names are installed under the exact casing written by the game.
    func testPSPFoldersAreInstalledUnderTheGamesOwnName() throws {
        try pspSave("PSP/FF4/ULUS10560System")
        try pspSave("PSP/Uncharted/UCUS98731_GameData0")
        try pspSave("PSP/Ben 10/ULUS10387Ben101")
        let games = [psp("FF4", "ULUS10560"), psp("Uncharted", "UCUS98731"), psp("Ben 10", "ULUS10387")]

        let outcome = LibrarySaveImporter().commit(plan(games: games), replaceExisting: true, paths: paths)
        XCTAssertEqual(outcome.imported.count, 3, "\(outcome.failed)")
        XCTAssertEqual(try savedataNames(), ["UCUS98731_GameData0", "ULUS10387Ben101", "ULUS10560System"])
    }

    /// An all-lowercase PSP save folder is restored to canonical uppercase on install.
    func testAllLowerCaseCopyGetsTheUpperCaseNameBack() throws {
        try pspSave("ucus98737data00")
        let outcome = LibrarySaveImporter().commit(plan(games: [psp("God of War", "UCUS98737")]), replaceExisting: true, paths: paths)
        XCTAssertEqual(outcome.imported.count, 1)
        XCTAssertEqual(try savedataNames(), ["UCUS98737DATA00"])
    }

    /// A homebrew folder containing PARAM.SFO without a valid PSP product ID is reported as skipped.
    func testFolderWithPARAMSFOThatCanNotBeUsedIsReported() throws {
        try pspSave("PSP/Homebrew/MYSAVE")
        let batch = plan(games: [psp("Gran Turismo", "UCUS98632")])
        XCTAssertTrue(batch.items.isEmpty)
        XCTAssertNotNil(skipReason("MYSAVE", in: batch))
    }

    /// Wii U and PS Vita backup trees plus oversized non-RetroPlay .sav files are counted under otherSystemSaves.
    func testSavesFromOtherSystemsAreCountedAndNotBlamedOnTheLibrary() throws {
        try write("Wii U/Breath of the Wild/2024-07-20/80000001/option.sav", size: 1_024)
        try write("Wii U/Breath of the Wild/2024-07-20/80000001/4/game_data.sav", size: 4_096)
        try write("PSVita/LittleBigPlanet Vita/2026-10-30/PCSA00017/sce_sys/param.sfo", size: 3)
        try write("PSVita/Dungeon Hunter/PCSE00383/sce_sys/param.sfo", size: 3)
        try write("PSVita/Dungeon Hunter/PCSE00383/save.sav", size: 4_096)
        try write("Random/thing.sav", size: 2 << 20)
        try pspSave("PSP/Gran Turismo/UCUS98632-GAMEDAT")

        let batch = plan(games: [game("Zelda.gba", .gba), psp("Gran Turismo", "UCUS98632")])
        XCTAssertEqual(batch.items.count, 1)
        XCTAssertEqual(batch.skipped, [])
        XCTAssertEqual(batch.otherSystemSaves, 4)
    }

    /// The library Saves picker requests folders only so iOS allows selecting directories.
    func testLibrarySavesPickerIsForFoldersOnly() {
        XCTAssertEqual(SaveImportContentTypes.folderContentTypes, [.folder])
    }
}
