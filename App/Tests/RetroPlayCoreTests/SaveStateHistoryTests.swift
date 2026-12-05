// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

final class SaveStateHistoryTests: XCTestCase {
    func testEntriesAreNewestFirstAndLimitedToFive() throws {
        let (paths, cleanup) = try makeSandboxPaths("rp-state-history")
        defer { cleanup() }
        let gameID = UUID()

        for number in 1...6 {
            let staged = try SaveStateStore.stagingSaveURL(
                system: .gba,
                gameID: gameID,
                paths: paths
            )
            try Data("save-\(number)".utf8).write(to: staged)
            try SaveStateStore.commitStagedQuickSave(
                staged,
                system: .gba,
                gameID: gameID,
                paths: paths
            )
        }

        let entries = SaveStateStore.entries(system: .gba, gameID: gameID, paths: paths)
        XCTAssertEqual(entries.map(\.slot), [0, 1, 2, 3, 4])
        XCTAssertEqual(entries.count, SaveStateStore.maximumSaveCount)
        XCTAssertEqual(try entries.map { try String(contentsOf: $0.url, encoding: .utf8) }, [
            "save-6", "save-5", "save-4", "save-3", "save-2"
        ])
    }

    func testEntriesSkipMissingFilesDeterministically() throws {
        let (paths, cleanup) = try makeSandboxPaths("rp-state-history")
        defer { cleanup() }
        let gameID = UUID()

        for value in ["older", "newest"] {
            let staged = try SaveStateStore.stagingSaveURL(
                system: .nds,
                gameID: gameID,
                paths: paths
            )
            try Data(value.utf8).write(to: staged)
            try SaveStateStore.commitStagedQuickSave(
                staged,
                system: .nds,
                gameID: gameID,
                paths: paths
            )
        }

        let latest = try SaveStateStore.quickSaveURL(
            system: .nds,
            gameID: gameID,
            paths: paths,
            createDirectory: false
        )
        try FileManager.default.removeItem(at: latest)

        let entries = SaveStateStore.entries(system: .nds, gameID: gameID, paths: paths)
        XCTAssertEqual(entries.map(\.slot), [1])
        XCTAssertEqual(try String(contentsOf: entries[0].url, encoding: .utf8), "older")
    }

    /// A pending save left by a commit interrupted mid-rotation is listed first, with slot 0 still listed as a fallback.
    func testInterruptedCommitListsPendingFirstAndKeepsSlotZero() throws {
        let (paths, cleanup) = try makeSandboxPaths("rp-state-history")
        defer { cleanup() }
        let gameID = UUID()

        let committed = try SaveStateStore.quickSaveURL(system: .gba, gameID: gameID, paths: paths)
        try Data("committed".utf8).write(to: committed)
        let pending = committed.deletingLastPathComponent().appendingPathComponent("quick.pending.state")
        try Data("pending".utf8).write(to: pending)

        let entries = SaveStateStore.resolvedEntries(system: .gba, gameID: gameID, paths: paths)
        XCTAssertEqual(try entries.map { try String(contentsOf: $0.url, encoding: .utf8) }, ["pending", "committed"])
        XCTAssertEqual(entries.map(\.slot), [0, 0])
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
    }

    /// The core's in-progress file is never listed, so a crash mid-write cannot hide or replace slot 0 (invariant S1).
    func testPartialWriteNeverShadowsCommittedSave() throws {
        let (paths, cleanup) = try makeSandboxPaths("rp-state-history")
        defer { cleanup() }
        let gameID = UUID()

        let committed = try SaveStateStore.quickSaveURL(system: .gba, gameID: gameID, paths: paths)
        try Data("good".utf8).write(to: committed)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 100)],
            ofItemAtPath: committed.path
        )
        let staged = try SaveStateStore.stagingSaveURL(system: .gba, gameID: gameID, paths: paths)
        try Data("partial".utf8).write(to: staged)

        let entries = SaveStateStore.resolvedEntries(system: .gba, gameID: gameID, paths: paths)
        XCTAssertEqual(entries.map(\.url), [committed])
        XCTAssertNotEqual(staged.lastPathComponent, "quick.pending.state")
    }

    /// The next save first finishes a commit a crash interrupted mid-rotation, so no save is lost (model counterexample at ea4f143).
    func testNextSavePromotesPendingLeftByInterruptedCommit() throws {
        let (paths, cleanup) = try makeSandboxPaths("rp-state-history")
        defer { cleanup() }
        let gameID = UUID()
        let dir = SaveStateStore.quickSaveDirectory(system: .gba, gameID: gameID, paths: paths)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Crash after quick-2 moved to quick-3 and before quick-1 moved to quick-2.
        let crashed = [
            "quick.state": "v4", "quick-1.state": "v3", "quick-3.state": "v2",
            "quick-4.state": "v1", "quick.pending.state": "v5",
        ]
        for (name, value) in crashed {
            try Data(value.utf8).write(to: dir.appendingPathComponent(name))
        }

        let staged = try SaveStateStore.stagingSaveURL(system: .gba, gameID: gameID, paths: paths)
        try Data("v6".utf8).write(to: staged)
        try SaveStateStore.commitStagedQuickSave(staged, system: .gba, gameID: gameID, paths: paths)

        let entries = SaveStateStore.resolvedEntries(system: .gba, gameID: gameID, paths: paths)
        XCTAssertEqual(
            try entries.map { try String(contentsOf: $0.url, encoding: .utf8) },
            ["v6", "v5", "v4", "v3", "v2"]
        )
    }

    /// A failed save drops only the core's partial file and keeps every committed slot.
    func testDiscardAfterFailedSaveKeepsCommittedSlots() throws {
        let (paths, cleanup) = try makeSandboxPaths("rp-state-history")
        defer { cleanup() }
        let gameID = UUID()

        let committed = try SaveStateStore.quickSaveURL(system: .gba, gameID: gameID, paths: paths)
        try Data("good".utf8).write(to: committed)
        let staged = try SaveStateStore.stagingSaveURL(system: .gba, gameID: gameID, paths: paths)
        try Data("partial".utf8).write(to: staged)

        SaveStateStore.discardPendingQuickSave(system: .gba, gameID: gameID, paths: paths)

        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
        XCTAssertEqual(SaveStateStore.resolvedEntries(system: .gba, gameID: gameID, paths: paths).map(\.url), [committed])
        XCTAssertEqual(try String(contentsOf: committed, encoding: .utf8), "good")
    }

    func testNewestEntryFallsBackToOldestSlotWhenLatestMissing() throws {
        let (paths, cleanup) = try makeSandboxPaths("rp-state-history")
        defer { cleanup() }
        let gameID = UUID()

        for value in ["older", "newest"] {
            let staged = try SaveStateStore.stagingSaveURL(
                system: .gba,
                gameID: gameID,
                paths: paths
            )
            try Data(value.utf8).write(to: staged)
            try SaveStateStore.commitStagedQuickSave(
                staged,
                system: .gba,
                gameID: gameID,
                paths: paths
            )
        }

        let latest = try SaveStateStore.quickSaveURL(
            system: .gba,
            gameID: gameID,
            paths: paths,
            createDirectory: false
        )
        try FileManager.default.removeItem(at: latest)

        let entry = SaveStateStore.newestEntry(system: .gba, gameID: gameID, paths: paths)
        XCTAssertEqual(entry?.slot, 1)
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(entry?.url), encoding: .utf8), "older")
    }

    func testCommitRejectsMissingStagedFileWithoutDeletingCurrentSave() throws {
        let (paths, cleanup) = try makeSandboxPaths("rp-state-history")
        defer { cleanup() }
        let gameID = UUID()
        let current = try SaveStateStore.quickSaveURL(system: .n64, gameID: gameID, paths: paths)
        try Data("current".utf8).write(to: current)
        let missing = current.deletingLastPathComponent().appendingPathComponent("missing.state")

        XCTAssertThrowsError(
            try SaveStateStore.commitStagedQuickSave(
                missing,
                system: .n64,
                gameID: gameID,
                paths: paths
            )
        )
        XCTAssertEqual(try String(contentsOf: current, encoding: .utf8), "current")
    }

}
