// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import RetroPlayCore

/// Mocks adopt this instead of `EmulatorCore` and override only what a test records.
protocol TestEmulatorCore: EmulatorCore {}

extension TestEmulatorCore {
    var video: VideoFrameStore { VideoFrameStore() }
    func loadROM(at url: URL, saves: SavePaths) async throws {}
    func setInput(_ input: EmulatorInputState) {}
    func setAudio(enabled: Bool, respectSilentSwitch: Bool) {}
    func flushSaveData() {}
    func stopAndWait() async { stop() }
    func hadRuntimeError() async -> Bool { false }
}

/// Records what save-state code asks of a core; loads fail for files named in `failing` or with `loadError`.
final class RecordingCore: TestEmulatorCore, @unchecked Sendable {
    let systemID: SystemID
    let coreName = "RecordingCore"
    var supportsSaveState = true
    private(set) var pauseCalled = false
    private(set) var resumeCalled = false
    private(set) var stopCalled = false
    /// Every state `loadState` was asked for, in order (the failed ones too).
    private(set) var loadAttempts: [URL] = []
    var loadError: Error?
    var failing: Set<String> = []
    /// How long each load takes, so a test can cancel or supersede it meanwhile.
    var holdNanoseconds: UInt64 = 0

    var loadStateCalled: Bool { !loadAttempts.isEmpty }
    /// The state that loaded last (nil if every attempt failed).
    private(set) var loaded: URL?

    init(systemID: SystemID = .gba) { self.systemID = systemID }

    func start() {}
    func pause() { pauseCalled = true }
    func resume() { resumeCalled = true }
    func stop() { stopCalled = true }
    func saveState(to url: URL) async throws {}
    func setFastForward(_ enabled: Bool) {}
    func loadState(from url: URL) async throws {
        let hold = await MainActor.run {
            loadAttempts.append(url)
            return holdNanoseconds
        }
        if hold > 0 { try await Task.sleep(nanoseconds: hold) }
        try await MainActor.run {
            if failing.contains(url.lastPathComponent) { throw CocoaError(.fileReadCorruptFile) }
            if let loadError { throw loadError }
            loaded = url
        }
    }
}

/// Deletes nothing, so save cleanup fails.
final class RemoveFailingFileManager: FileManager, @unchecked Sendable {
    override func removeItem(at URL: URL) throws {
        throw CocoaError(.fileWriteNoPermission)
    }
}

/// A fresh Documents folder for one test, removed by the returned cleanup.
func makeSandboxPaths(_ name: String = "rp-test") throws -> (SavePaths, () -> Void) {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    return (SavePaths(fileManager: fm, documentsURL: root), { try? fm.removeItem(at: root) })
}

/// Polls `predicate` on the main actor until it holds or `timeout` passes, then asserts it.
@MainActor
func waitUntil(timeout: Duration = .seconds(2), _ predicate: @MainActor () -> Bool,
               file: StaticString = #filePath, line: UInt = #line) async {
    let deadline = ContinuousClock.now + timeout
    while !predicate(), ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(predicate(), "Timed out after \(timeout)", file: file, line: line)
}
