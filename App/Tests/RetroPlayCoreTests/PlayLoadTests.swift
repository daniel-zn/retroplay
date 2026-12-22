// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// The pause menu's Load commands (a save state, the latest one, Reset) through `PlayLoad` and `PlayLoadQueue`.
@MainActor
final class PlayLoadTests: XCTestCase {
    private var paths: SavePaths!
    private var cleanup: (() -> Void)!
    private let gameID = UUID()
    private let queue = PlayLoadQueue()
    private let recorder = RecordingCore()
    private var core: (any EmulatorCore)?
    private var saveBusy = false
    private var fileManager = FileManager.default
    private var statuses: [String] = []
    private var loadedLines: [String] = []
    private var alerts: [String] = []
    private var refreshes = 0
    private var bootStarted = false
    private var bootCount = 0
    private var bootDelay: Duration?

    override func setUp() async throws {
        (paths, cleanup) = try makeSandboxPaths("rp-play-load")
        core = recorder
    }

    override func tearDown() async throws {
        queue.cancel()
        cleanup()
    }

    private func submit(_ command: PlayLoadCommand) {
        queue.submit { [self] stillCurrent in
            await PlayLoad.run(
                command,
                context: .init(core: core, saveBusy: saveBusy, system: .gba, gameID: gameID, paths: paths, fileManager: fileManager),
                apply: { [self] in record($0) },
                bootFresh: { [self] in await bootFresh() },
                shouldAbandon: { !stillCurrent() }
            )
        }
    }

    private func record(_ effect: PlayLoad.Effect) {
        switch effect {
        case .status(let line): statuses.append(line)
        case .loaded(let line): loadedLines.append(line)
        case .alert(let message): alerts.append(message)
        case .refreshEntries: refreshes += 1
        case .setBusy(let busy): saveBusy = busy
        }
    }

    private func bootFresh() async {
        bootStarted = true
        if let bootDelay { try? await Task.sleep(for: bootDelay) }
        guard !Task.isCancelled else { return }
        bootCount += 1
        core = nil
    }

    /// Writes committed quick saves, oldest first; returns their URLs newest first (slot order).
    @discardableResult
    private func commit(_ count: Int) throws -> [URL] {
        for index in 0..<count {
            let staged = try SaveStateStore.stagingSaveURL(system: .gba, gameID: gameID, paths: paths)
            try Data("state \(index)".utf8).write(to: staged)
            try SaveStateStore.commitStagedQuickSave(staged, system: .gba, gameID: gameID, paths: paths)
        }
        return SaveStateStore.entries(system: .gba, gameID: gameID, paths: paths).map(\.url)
    }

    private func entry(slot: Int) -> SaveStateStore.Entry {
        SaveStateStore.entries(system: .gba, gameID: gameID, paths: paths).first { $0.slot == slot }!
    }

    /// Each refused command says why in the status line and touches neither the core nor the saves.
    func testRejectedCommandsSetAVisibleStatus() async throws {
        core = nil
        submit(.restartFromScratch)
        await waitUntil { self.statuses.last == "Game is not running" }

        core = recorder
        saveBusy = true
        submit(.restartFromScratch)
        await waitUntil { self.statuses.last == "Wait for save/load to finish" }
        submit(.quickLoad)
        await waitUntil { self.statuses.count == 3 }
        XCTAssertEqual(statuses.last, "Wait for save/load to finish")

        saveBusy = false
        submit(.quickLoad)
        await waitUntil { self.statuses.last == "No save state yet" }

        try commit(1)
        recorder.supportsSaveState = false
        submit(.quickLoad)
        await waitUntil { self.statuses.last == "Save states not available" }
        XCTAssertEqual(bootCount, 0)
        XCTAssertFalse(recorder.loadStateCalled)
        XCTAssertFalse(recorder.stopCalled)
    }

    /// Quick load picks the newest save (slot 0) over older slots and emits "Quick load OK".
    func testQuickLoadPicksNewestOfMultipleSaves() async throws {
        let urls = try commit(2)
        submit(.quickLoad)
        await waitUntil { self.loadedLines == ["Quick load OK"] }
        XCTAssertEqual(recorder.loaded, urls[0])
        XCTAssertTrue(recorder.pauseCalled)
        XCTAssertFalse(recorder.resumeCalled)
        XCTAssertFalse(saveBusy)
        XCTAssertTrue(alerts.isEmpty)
    }

    /// Quick load picks the newest save, even when only an older slot or a pending quick save is left.
    func testQuickLoadUsesNewestRemainingSave() async throws {
        let dir = SaveStateStore.quickSaveDirectory(system: .gba, gameID: gameID, paths: paths)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let older = dir.appendingPathComponent("quick-1.state")
        try Data("older".utf8).write(to: older)
        submit(.quickLoad)
        await waitUntil { self.loadedLines == ["Loaded previous save 1"] }
        XCTAssertEqual(recorder.loaded, older)

        let pending = dir.appendingPathComponent("quick.pending.state")
        try Data("pending".utf8).write(to: pending)
        submit(.quickLoad)
        await waitUntil { self.loadedLines.count == 2 }
        XCTAssertEqual(recorder.loaded, pending)
        XCTAssertEqual(loadedLines.last, "Quick load OK")
    }

    /// A Saves-menu row loads exactly that save into the running core and leaves it paused for the menu to resume.
    func testLoadEntryLoadsTheChosenSlot() async throws {
        let urls = try commit(3)
        submit(.loadEntry(entry(slot: 2)))
        await waitUntil { self.loadedLines == ["Loaded previous save 2"] }
        XCTAssertEqual(recorder.loaded, urls[2])
        XCTAssertTrue(recorder.pauseCalled)
        XCTAssertFalse(recorder.resumeCalled)
        XCTAssertFalse(saveBusy)
        XCTAssertTrue(alerts.isEmpty)
    }

    /// A save gone since the menu listed it reports so, refreshes the list and never touches the core.
    func testMissingSaveIsReportedWithoutTouchingTheCore() async throws {
        let urls = try commit(2)
        let stale = entry(slot: 1)
        try FileManager.default.removeItem(at: urls[1])
        submit(.loadEntry(stale))
        await waitUntil { self.alerts == [PlayLoad.missingSaveMessage] }
        XCTAssertEqual(statuses, ["Save load failed"])
        XCTAssertEqual(refreshes, 1)
        XCTAssertFalse(recorder.loadStateCalled)
        XCTAssertFalse(recorder.pauseCalled)
    }

    /// A load the core refuses shows its error and keeps the file: it may be the player's only copy.
    func testFailedLoadShowsTheErrorAndKeepsTheFile() async throws {
        let urls = try commit(1)
        recorder.loadError = EmulatorCoreError.romLoadFailed("corrupt state")
        submit(.quickLoad)
        await waitUntil { self.alerts == ["corrupt state"] }
        XCTAssertEqual(statuses, ["Save load failed"])
        XCTAssertFalse(recorder.resumeCalled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: urls[0].path))
    }

    /// Reset pauses, deletes every save state, stops the core and boots fresh, with or without saves.
    func testResetClearsSavesAndBootsFresh() async throws {
        submit(.restartFromScratch)
        await waitUntil { self.bootCount == 1 }
        XCTAssertEqual(statuses, ["Resetting…"])

        core = recorder
        try commit(2)
        submit(.restartFromScratch)
        await waitUntil { self.bootCount == 2 }
        XCTAssertTrue(recorder.pauseCalled)
        XCTAssertTrue(recorder.stopCalled)
        XCTAssertTrue(SaveStateStore.entries(system: .gba, gameID: gameID, paths: paths).isEmpty)
    }

    /// Reset that can't delete the saves keeps the game paused and running and boots nothing.
    func testResetCleanupFailureKeepsTheGame() async throws {
        let urls = try commit(1)
        fileManager = RemoveFailingFileManager()
        submit(.restartFromScratch)
        await waitUntil { self.alerts == [PlayLoad.restartFailedMessage] }
        XCTAssertEqual(statuses, ["Restart failed"])
        XCTAssertEqual(bootCount, 0)
        XCTAssertTrue(recorder.pauseCalled)
        XCTAssertFalse(recorder.stopCalled)
        XCTAssertFalse(recorder.resumeCalled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: urls[0].path))
    }

    /// Cancelling the caller's task (a menu closing) doesn't drop an accepted command.
    func testCallerCancellationDoesNotDropReset() async {
        let parent = Task { @MainActor in self.submit(.restartFromScratch) }
        await parent.value
        parent.cancel()
        await waitUntil { self.bootCount == 1 }
    }

    /// Leaving the game abandons an in-flight load silently: no status, no alert, the file kept.
    func testCancelAbandonsInFlightLoad() async throws {
        let urls = try commit(1)
        recorder.holdNanoseconds = 800_000_000
        submit(.quickLoad)
        await waitUntil { self.recorder.loadStateCalled }
        queue.cancel()
        await waitUntil { !self.saveBusy }
        XCTAssertTrue(loadedLines.isEmpty)
        XCTAssertTrue(statuses.isEmpty)
        XCTAssertTrue(alerts.isEmpty)
        XCTAssertFalse(recorder.resumeCalled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: urls[0].path))
    }

    /// A newer command supersedes the one in flight: the old one is cancelled and no longer current.
    func testNewerCommandSupersedesTheOneInFlight() async {
        var first: (current: Bool, cancelled: Bool)?
        var secondRan = false
        queue.submit { stillCurrent in
            try? await Task.sleep(for: .seconds(5))
            first = (stillCurrent(), Task.isCancelled)
        }
        queue.submit { stillCurrent in secondRan = stillCurrent() }
        await waitUntil { first != nil && secondRan }
        XCTAssertEqual(first?.current, false)
        XCTAssertEqual(first?.cancelled, true)
    }

    /// Leaving during Reset's boot abandons that boot.
    func testCancelAbandonsResetBoot() async {
        bootDelay = .milliseconds(400)
        submit(.restartFromScratch)
        await waitUntil { self.bootStarted }
        queue.cancel()
        await waitUntil { !self.saveBusy }
        XCTAssertEqual(bootCount, 0)
        XCTAssertTrue(recorder.stopCalled)
    }

    /// A cancelled state load is reported as cancelled, not corrupt, and doesn't resume the core.
    func testCancelledStateLoadIsNotCorrupt() async throws {
        let url = try commit(1)[0]
        recorder.holdNanoseconds = 400_000_000
        let task = Task { @MainActor in
            await PlayLoad.loadState(core: self.recorder, url: url, resumeAfterLoad: true)
        }
        await waitUntil { self.recorder.loadStateCalled }
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result, .cancelled)
        XCTAssertFalse(recorder.resumeCalled)
    }

    /// A failed state load asked to resume leaves a running game running.
    func testFailedStateLoadResumesWhenAsked() async throws {
        let url = try commit(1)[0]
        recorder.loadError = EmulatorCoreError.romLoadFailed("corrupt state")
        let result = await PlayLoad.loadState(core: recorder, url: url, resumeAfterLoad: true)
        XCTAssertEqual(result, .failed("corrupt state"))
        XCTAssertTrue(recorder.resumeCalled)
    }

    /// The battery-save reload and the auto-save on leaving wait for a save in flight, and give up after 2 s.
    func testWaitForSaveIdle() async {
        var polls = 0
        let ready = await PlayLoad.waitForSaveIdle(isSaveBusy: { polls += 1; return polls < 3 }, sleep: { _ in })
        XCTAssertTrue(ready)
        let timedOut = await PlayLoad.waitForSaveIdle(isSaveBusy: { true }, sleep: { _ in })
        XCTAssertFalse(timedOut)
        XCTAssertTrue(PlayLoad.saveIdleTimeoutNotice.contains("Stop and relaunch"))
    }

    /// The Saves menu names slot 0 "Latest Save" and older slots by number.
    func testSaveRowNames() {
        let url = URL(fileURLWithPath: "/tmp/quick.state")
        XCTAssertEqual(PlaySavesMenuContent.name(for: .init(slot: 0, url: url, modifiedAt: nil)), "Latest Save")
        XCTAssertEqual(PlaySavesMenuContent.name(for: .init(slot: 3, url: url, modifiedAt: nil)), "Previous Save 3")
    }
}
