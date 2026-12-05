// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// One game's quick saves as a state machine: random runs of quick saves (finished, failed in
/// the core, or cut short by the app ending at any file operation), save imports, Restart from
/// Scratch, saves a core update can no longer load, and relaunches that auto-resume, all on the
/// real `SaveStateStore`, `FreshBoot` and `AutoResumeLoader` over a file manager that can stop
/// ("crash") at its n-th change. After every step the store is checked against a simple model:
/// the list of saves that were finished (renamed to `quick.pending.state`), oldest first.
///
/// Bugs it pins: a partial write hiding the newest save (5406d95, S1), a crash mid-commit losing
/// or re-shifting saves (5406d95, ef4b0c4, S2), duplicate list IDs (S3), a failed write removing
/// a committed slot (S4), auto-resume deleting a save it couldn't load (b96006d), resuming a state
/// from before a save import (f61b7f9, 557e43d).
@MainActor
final class SaveStateMachinePropertyTests: XCTestCase {
    /// Every crash point of every save, in any order with imports, resets and relaunches: the
    /// menu lists only finished saves, newest first, the newest one first; a save is lost only by
    /// rotating out past the five newest; and a launch resumes the newest loadable save made
    /// after the last import (or boots fresh when there is none), deleting nothing.
    func testQuickSavesSurviveAnyCrashImportAndRelaunch() async throws {
        try await forAllAsync(count: 150) { g in
            let world = try SaveWorld()
            defer { world.tearDown() }
            for _ in 0..<g.int(8...40) {
                try await world.step(&g)
                if world.failed { return }
            }
        }
    }
}

/// The app ends ("crashes") at a chosen change: that change and every later one throw until the
/// next launch. Moves, removals and folder creation count as changes; reads never do.
private final class CrashingFileManager: FileManager, @unchecked Sendable {
    struct Crash: Error {}
    /// Changes left before the crash; nil: no crash planned.
    var changesLeft: Int?
    private(set) var moves: [(from: String, to: String)] = []

    private func change() throws {
        guard let left = changesLeft else { return }
        if left <= 0 { throw Crash() }
        changesLeft = left - 1
    }

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        try change()
        try super.moveItem(at: srcURL, to: dstURL)
        moves.append((srcURL.lastPathComponent, dstURL.lastPathComponent))
    }

    override func removeItem(at URL: URL) throws {
        try change()
        try super.removeItem(at: URL)
    }

    override func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool,
                                  attributes: [FileAttributeKey: Any]? = nil) throws {
        try change()
        try super.createDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
    }
}

/// Loads a state by its contents: "save-N" loads unless N was marked unloadable; anything else
/// (a partial write) fails.
private final class ContentCore: TestEmulatorCore, @unchecked Sendable {
    let systemID: SystemID = .gba
    let coreName = "ContentCore"
    let supportsSaveState = true
    let supportsFastForward = false
    var unloadable: Set<Int> = []
    private(set) var loaded: Int?

    struct Unloadable: Error {}

    func start() {}
    func pause() {}
    func resume() {}
    func stop() {}
    func setFastForward(_ enabled: Bool) {}
    func saveState(to url: URL) async throws {}
    func loadState(from url: URL) async throws {
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        guard text.hasPrefix("save-"), let number = Int(text.dropFirst(5)), !unloadable.contains(number) else {
            throw Unloadable()
        }
        loaded = number
    }
}

@MainActor
private final class SaveWorld {
    let root: URL
    let paths: SavePaths
    let files = CrashingFileManager()
    let gameID = UUID()
    let system = SystemID.gba
    let core = ContentCore()

    /// Model: every finished save since the last reset, oldest first, with the time it was made.
    var finished: [(number: Int, time: Date)] = []
    /// Model: when saves were last imported (FreshBoot), if ever.
    var importedAt: Date?
    var nextNumber = 1
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    var log: [String] = []
    var failed = false

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rp-save-machine-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        paths = SavePaths(fileManager: FileManager.default, documentsURL: root)
    }

    func tearDown() { try? FileManager.default.removeItem(at: root) }

    var directory: URL { SaveStateStore.quickSaveDirectory(system: system, gameID: gameID, paths: paths) }

    func tick() -> Date {
        clock = clock.addingTimeInterval(10)
        return clock
    }

    func step(_ g: inout PropertyGenerator) async throws {
        switch g.int(0..<100) {
        case 0..<55: try quickSave(&g)
        case 55..<63: relaunchWithoutResume()
        case 63..<70: try importSave()
        case 70..<74: try restartFromScratch()
        case 74..<80: markUnloadable(&g)
        default: await relaunchAndResume()
        }
        check()
    }

    // MARK: Actions

    /// The app's quick save: staging (which finishes a commit a crash left), the core's write,
    /// the commit, or on a core error the discard; the app may end at any change.
    func quickSave(_ g: inout PropertyGenerator) throws {
        let number = nextNumber
        nextNumber += 1
        files.changesLeft = g.bool(0.55) ? nil : g.int(0...7)
        let outcome = g.int(0..<10)  // 0: the core fails, 1: the app ends mid-write, else it finishes
        let movesBefore = files.moves.count
        log.append("save \(number) crashAfter=\(files.changesLeft.map(String.init) ?? "-") outcome=\(outcome)")
        defer {
            // Finished once the written file became quick.pending.state.
            if files.moves[movesBefore...].contains(where: { $0.from == "quick.writing.state" && $0.to == "quick.pending.state" }) {
                finished.append((number, clock))
            }
        }
        let staged: URL
        do {
            staged = try SaveStateStore.stagingSaveURL(system: system, gameID: gameID, paths: paths, fileManager: files)
        } catch is CrashingFileManager.Crash {
            return
        }
        switch outcome {
        case 0:
            try Data("partial-\(number)".utf8).write(to: staged)
            SaveStateStore.discardPendingQuickSave(system: system, gameID: gameID, paths: paths, fileManager: files)
            return
        case 1:
            try Data("partial-\(number)".utf8).write(to: staged)
            files.changesLeft = 0
            return
        default:
            try Data("save-\(number)".utf8).write(to: staged)
            try FileManager.default.setAttributes([.modificationDate: tick()], ofItemAtPath: staged.path)
        }
        do {
            try SaveStateStore.commitStagedQuickSave(staged, system: system, gameID: gameID, paths: paths, fileManager: files)
        } catch is CrashingFileManager.Crash {
            return
        }
    }

    func relaunchWithoutResume() {
        files.changesLeft = nil
        log.append("relaunch")
    }

    /// A save imported from the library: the game boots fresh until a newer quick save exists.
    func importSave() throws {
        files.changesLeft = nil
        let when = tick()
        try FreshBoot.mark(gameID, at: when, paths: paths)
        importedAt = when
        _ = tick()
        log.append("import at \(when.timeIntervalSince1970)")
    }

    func restartFromScratch() throws {
        files.changesLeft = nil
        try SaveStateStore.removeAllSaves(system: system, gameID: gameID, paths: paths, fileManager: files)
        finished = []
        log.append("restart from scratch")
    }

    func markUnloadable(_ g: inout PropertyGenerator) {
        guard let pick = finished.isEmpty ? nil : g.pick(finished) else { return }
        core.unloadable.insert(pick.number)
        log.append("save \(pick.number) can no longer load")
    }

    /// A launch as PlayView boots: fresh while an import is pending, else auto-resume.
    func relaunchAndResume() async {
        files.changesLeft = nil
        let filesBefore = stateFiles()
        let fresh = FreshBoot.isPending(gameID, system: system, paths: paths, fileManager: files)
        var status = AutoResumeLoader.Status.firstRun
        if !fresh {
            status = await AutoResumeLoader.apply(
                core: core, system: system, gameID: gameID, paths: paths, fileManager: files,
                resumeAfterLoad: false, notBefore: FreshBoot.importDate(gameID, paths: paths)
            )
        }
        let loaded = status == .loaded ? core.loaded : nil
        log.append("launch fresh=\(fresh) status=\(status) loaded=\(loaded.map(String.init) ?? "-")")

        // The newest finished save made after the last import, among the five newest (older
        // ones may already have rotated out), that the core can load.
        let afterImport = finished.filter { save in importedAt.map { save.time > $0 } ?? true }
        let newest = Set(finished.suffix(SaveStateStore.maximumSaveCount).map(\.number))
        let expected = afterImport.reversed().first { newest.contains($0.number) && !core.unloadable.contains($0.number) }
        if let expected {
            expect(loaded == expected.number,
                   "resumed \(loaded.map(String.init) ?? "nothing") (fresh=\(fresh), \(status)), expected save \(expected.number)")
        } else {
            // Nothing to expect among the five newest; an older save still on disk may load.
            let allowed = Set(afterImport.map(\.number)).subtracting(newest).subtracting(core.unloadable)
            expect(loaded == nil || allowed.contains(loaded!),
                   "resumed save \(loaded.map(String.init) ?? "-") though no newer loadable save was expected")
        }
        expect(stateFiles() == filesBefore, "the launch changed the saves on disk")
    }

    // MARK: Checks

    func check() {
        let listed = SaveStateStore.resolvedEntries(system: system, gameID: gameID, paths: paths, fileManager: files)
        let contents = listed.map { (try? String(contentsOf: $0.url, encoding: .utf8)) ?? "?" }
        let numbers = contents.compactMap { $0.hasPrefix("save-") ? Int($0.dropFirst(5)) : nil }
        let finishedNumbers = finished.map(\.number)

        expect(numbers.count == contents.count, "a partial or unknown file is listed: \(contents)")
        expect(Set(listed.map(\.id)).count == listed.count, "two entries share an ID")
        expect(numbers == numbers.sorted(by: >) && Set(numbers).count == numbers.count,
               "saves are not listed newest first once each: \(numbers)")
        expect(Set(numbers).isSubset(of: finishedNumbers), "an unfinished save is listed: \(numbers) of \(finishedNumbers)")
        expect(numbers.first == finishedNumbers.last, "the newest finished save \(finishedNumbers.last.map(String.init) ?? "-") is not first: \(numbers)")
        let mustKeep = finishedNumbers.suffix(SaveStateStore.maximumSaveCount)
        expect(Set(mustKeep).isSubset(of: numbers), "a save among the five newest was lost: kept \(numbers), finished \(finishedNumbers)")
        expect(listed.count <= SaveStateStore.maximumSaveCount + 1, "more than six saves listed")
    }

    func stateFiles() -> [String: Data] {
        var result: [String: Data] = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] {
            result[name] = try? Data(contentsOf: directory.appendingPathComponent(name))
        }
        return result
    }

    func expect(_ condition: @autoclosure () -> Bool, _ message: String,
                file: StaticString = #filePath, line: UInt = #line) {
        guard !failed, !condition() else { return }
        failed = true
        XCTFail("\(message)\nsteps:\n" + log.joined(separator: "\n"), file: file, line: line)
    }
}
