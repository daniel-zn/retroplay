// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

final class SaveStateHistoryTests: XCTestCase {
    private var paths: SavePaths!
    private var cleanup: (() -> Void)!
    private var gameID: UUID!

    override func setUpWithError() throws {
        (paths, cleanup) = try makeSandboxPaths("rp-state-history")
        gameID = UUID()
    }

    override func tearDownWithError() throws {
        cleanup?()
    }

    private func commit(_ text: String, system: SystemID = .gba) throws {
        let staged = try SaveStateStore.stagingSaveURL(system: system, gameID: gameID, paths: paths)
        try Data(text.utf8).write(to: staged)
        try SaveStateStore.commitStagedQuickSave(staged, system: system, gameID: gameID, paths: paths)
    }

    /// Quick-save history keeps at most five slots ordered newest-first.
    func testEntriesAreNewestFirstAndLimitedToFive() throws {
        for number in 1...6 { try commit("save-\(number)") }

        let entries = SaveStateStore.entries(system: .gba, gameID: gameID, paths: paths)
        XCTAssertEqual(entries.map(\.slot), [0, 1, 2, 3, 4])
        XCTAssertEqual(entries.count, SaveStateStore.maximumSaveCount)
        XCTAssertEqual(try entries.map { try String(contentsOf: $0.url, encoding: .utf8) }, [
            "save-6", "save-5", "save-4", "save-3", "save-2"
        ])
    }

    /// Quick-save listing skips deleted slot files deterministically.
    func testEntriesSkipMissingFilesDeterministically() throws {
        for value in ["older", "newest"] { try commit(value, system: .nds) }
        try FileManager.default.removeItem(at: try SaveStateStore.quickSaveURL(system: .nds, gameID: gameID, paths: paths, createDirectory: false))

        let entries = SaveStateStore.entries(system: .nds, gameID: gameID, paths: paths)
        XCTAssertEqual(entries.map(\.slot), [1])
        XCTAssertEqual(try String(contentsOf: entries[0].url, encoding: .utf8), "older")
    }

    /// A pending save left by a commit interrupted mid-rotation is listed first, with slot 0 still listed as a fallback.
    func testInterruptedCommitListsPendingFirstAndKeepsSlotZero() throws {
        let committed = try SaveStateStore.quickSaveURL(system: .gba, gameID: gameID, paths: paths)
        try Data("committed".utf8).write(to: committed)
        try Data("pending".utf8).write(to: committed.deletingLastPathComponent().appendingPathComponent("quick.pending.state"))

        let entries = SaveStateStore.resolvedEntries(system: .gba, gameID: gameID, paths: paths)
        XCTAssertEqual(try entries.map { try String(contentsOf: $0.url, encoding: .utf8) }, ["pending", "committed"])
        XCTAssertEqual(entries.map(\.slot), [0, 0])
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
    }

    /// The core's in-progress file is never listed, so a crash mid-write cannot hide or replace slot 0 (invariant S1).
    func testPartialWriteNeverShadowsCommittedSave() throws {
        let committed = try SaveStateStore.quickSaveURL(system: .gba, gameID: gameID, paths: paths)
        try Data("good".utf8).write(to: committed)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: committed.path)
        let staged = try SaveStateStore.stagingSaveURL(system: .gba, gameID: gameID, paths: paths)
        try Data("partial".utf8).write(to: staged)

        let entries = SaveStateStore.resolvedEntries(system: .gba, gameID: gameID, paths: paths)
        XCTAssertEqual(entries.map(\.url), [committed])
        XCTAssertNotEqual(staged.lastPathComponent, "quick.pending.state")
    }

    /// The next save first finishes a commit a crash interrupted mid-rotation, so no save is lost (model counterexample at ea4f143).
    func testNextSavePromotesPendingLeftByInterruptedCommit() throws {
        let dir = SaveStateStore.quickSaveDirectory(system: .gba, gameID: gameID, paths: paths)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, value) in ["quick.state": "v4", "quick-1.state": "v3", "quick-3.state": "v2", "quick-4.state": "v1", "quick.pending.state": "v5"] {
            try Data(value.utf8).write(to: dir.appendingPathComponent(name))
        }
        try commit("v6")

        let entries = SaveStateStore.resolvedEntries(system: .gba, gameID: gameID, paths: paths)
        XCTAssertEqual(try entries.map { try String(contentsOf: $0.url, encoding: .utf8) }, ["v6", "v5", "v4", "v3", "v2"])
    }

    /// A failed save drops only the core's partial file and keeps every committed slot.
    func testDiscardAfterFailedSaveKeepsCommittedSlots() throws {
        let committed = try SaveStateStore.quickSaveURL(system: .gba, gameID: gameID, paths: paths)
        try Data("good".utf8).write(to: committed)
        let staged = try SaveStateStore.stagingSaveURL(system: .gba, gameID: gameID, paths: paths)
        try Data("partial".utf8).write(to: staged)

        SaveStateStore.discardPendingQuickSave(system: .gba, gameID: gameID, paths: paths)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
        XCTAssertEqual(SaveStateStore.resolvedEntries(system: .gba, gameID: gameID, paths: paths).map(\.url), [committed])
        XCTAssertEqual(try String(contentsOf: committed, encoding: .utf8), "good")
    }

    /// Newest entry falls back to the next surviving slot when slot 0 is missing.
    func testNewestEntryFallsBackToOldestSlotWhenLatestMissing() throws {
        for value in ["older", "newest"] { try commit(value) }
        try FileManager.default.removeItem(at: try SaveStateStore.quickSaveURL(system: .gba, gameID: gameID, paths: paths, createDirectory: false))

        let entry = SaveStateStore.newestEntry(system: .gba, gameID: gameID, paths: paths)
        XCTAssertEqual(entry?.slot, 1)
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(entry?.url), encoding: .utf8), "older")
    }

    /// Committing a missing staged file throws without removing the existing slot 0 save.
    func testCommitRejectsMissingStagedFileWithoutDeletingCurrentSave() throws {
        let current = try SaveStateStore.quickSaveURL(system: .n64, gameID: gameID, paths: paths)
        try Data("current".utf8).write(to: current)
        let missing = current.deletingLastPathComponent().appendingPathComponent("missing.state")

        XCTAssertThrowsError(try SaveStateStore.commitStagedQuickSave(missing, system: .n64, gameID: gameID, paths: paths))
        XCTAssertEqual(try String(contentsOf: current, encoding: .utf8), "current")
    }
}
