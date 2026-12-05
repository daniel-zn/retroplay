// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// Auto-resume on entering Play: the newest loadable save state, never trapping navigation.
@MainActor
final class AutoResumeLoaderTests: XCTestCase {
    private var paths: SavePaths!
    private var cleanup: (() -> Void)!
    private let gameID = UUID()

    override func setUp() async throws {
        (paths, cleanup) = try makeSandboxPaths("rp-autoresume")
    }

    override func tearDown() async throws { cleanup() }

    /// Commits quick saves holding `values`, oldest first, so the last one is slot 0.
    private func commit(_ values: [String], system: SystemID = .gba) throws {
        for value in values {
            let staged = try SaveStateStore.stagingSaveURL(system: system, gameID: gameID, paths: paths)
            try Data(value.utf8).write(to: staged)
            try SaveStateStore.commitStagedQuickSave(staged, system: system, gameID: gameID, paths: paths)
        }
    }

    private func resume(_ core: RecordingCore, shouldContinue: @escaping @MainActor () -> Bool = { true })
        async -> AutoResumeLoader.Status {
        await AutoResumeLoader.apply(
            core: core, system: core.systemID, gameID: gameID, paths: paths, shouldContinue: shouldContinue
        )
    }

    private func loadedText(_ core: RecordingCore) throws -> String {
        try String(contentsOf: XCTUnwrap(core.loaded), encoding: .utf8)
    }

    /// No save state yet is a first run: nothing is loaded.
    func testNoSaveIsFirstRun() async {
        let core = RecordingCore()
        let result = await resume(core)
        XCTAssertEqual(result, .firstRun)
        XCTAssertFalse(core.loadStateCalled)
    }

    /// A core without save states starts fresh even when a quick save exists.
    func testCoreWithoutSaveStatesIsFirstRun() async throws {
        try commit(["state"])
        let core = RecordingCore()
        core.supportsSaveState = false
        let result = await resume(core)
        XCTAssertEqual(result, .firstRun)
        XCTAssertFalse(core.loadStateCalled)
    }

    /// The quick save loads and the core is left paused: the boot resumes it after `start()`.
    func testLoadsQuickSaveAndLeavesCorePaused() async throws {
        try commit(["state"])
        let core = RecordingCore()
        let result = await resume(core)
        XCTAssertEqual(result, .loaded)
        XCTAssertEqual(try loadedText(core), "state")
        XCTAssertTrue(core.pauseCalled)
        XCTAssertFalse(core.resumeCalled)
    }

    /// Every state failing to load reports failure without trapping, and keeps the files.
    func testAllLoadsFailingReportsFailure() async throws {
        try commit(["state"])
        let core = RecordingCore()
        core.loadError = EmulatorCoreError.romLoadFailed("corrupt state")
        let result = await resume(core)
        XCTAssertEqual(result, .failed)
        XCTAssertFalse(SaveStateStore.entries(system: .gba, gameID: gameID, paths: paths).isEmpty)
    }

    /// A deleted newest slot falls through to the older one.
    func testLoadsOlderSlotWhenLatestIsMissing() async throws {
        try commit(["older", "newest"])
        let latest = try SaveStateStore.quickSaveURL(system: .gba, gameID: gameID, paths: paths, createDirectory: false)
        try FileManager.default.removeItem(at: latest)
        let core = RecordingCore()
        let result = await resume(core)
        XCTAssertEqual(result, .loaded)
        XCTAssertEqual(try loadedText(core), "older")
    }

    /// An unloadable newest slot falls back to the older one and is kept, never deleted behind the player's back.
    func testFallsBackPastCorruptLatestAndKeepsIt() async throws {
        try commit(["older", "corrupt"])
        let latest = try SaveStateStore.quickSaveURL(system: .gba, gameID: gameID, paths: paths, createDirectory: false)
        let core = RecordingCore()
        core.failing = [latest.lastPathComponent]
        let result = await resume(core)
        XCTAssertEqual(result, .loaded)
        XCTAssertEqual(try loadedText(core), "older")
        XCTAssertTrue(FileManager.default.fileExists(atPath: latest.path))
    }

    /// A pending quick save left by a crash mid-commit is newer than the committed slot, so it wins.
    func testPrefersPendingQuickSaveOverOlderCommittedSlot() async throws {
        let committed = try SaveStateStore.quickSaveURL(system: .psp, gameID: gameID, paths: paths)
        let pending = committed.deletingLastPathComponent().appendingPathComponent("quick.pending.state")
        for (url, text, time) in [(committed, "committed", 100.0), (pending, "pending", 200.0)] {
            try Data(text.utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: time)], ofItemAtPath: url.path)
        }
        let core = RecordingCore(systemID: .psp)
        let result = await resume(core)
        XCTAssertEqual(result, .loaded)
        XCTAssertEqual(try loadedText(core), "pending")
    }

    /// A session already superseded loads nothing and leaves the core paused.
    func testStaleSessionLoadsNothing() async throws {
        try commit(["state"])
        let core = RecordingCore()
        let result = await resume(core, shouldContinue: { false })
        XCTAssertEqual(result, .cancelled)
        XCTAssertFalse(core.loadStateCalled)
        XCTAssertTrue(core.pauseCalled)
        XCTAssertFalse(core.resumeCalled)
    }
}
