// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import RetroPlayCore

/// Model-based property tests driving `PlaySession` through random, interleaved sequences of
/// booting (GBA/PSP/N64), pausing/resuming, quick-saving/loading, resetting, importing battery
/// saves, scene-phase changes, runtime errors, and leaving.
@MainActor
final class PlaySessionStateMachinePropertyTests: XCTestCase {

    // MARK: - Controllable fake core and environment

    private enum FakeError: LocalizedError {
        case romLoadFailed
        case saveFailed
        case loadFailed
        case planFailed
        case installFailed

        var errorDescription: String? {
            switch self {
            case .romLoadFailed: return "Simulated ROM load failure"
            case .saveFailed: return "Simulated save failure"
            case .loadFailed: return "Simulated load failure"
            case .planFailed: return "Simulated save plan failure"
            case .installFailed: return "Simulated save install failure"
            }
        }
    }

    private struct YieldGate {
        var steps: Int
    }

    /// Cooperative yield so concurrent tasks on `@MainActor` actually interleave during awaits.
    private static func coopYield(_ times: Int = 2) async {
        for _ in 0..<max(times, 1) {
            await Task.yield()
        }
    }

    /// Waits for in-flight session work (background saves, imports, background tasks) to settle.
    /// Uses a condition-driven poll after cooperative yields so atomic disk I/O finishes reliably
    /// under load while still bounding any leaked task or busy flag.
    private static func waitUntilSettled(
        session: PlaySession,
        tracker: SessionTracker,
        initialYields: Int
    ) async {
        for _ in 0..<initialYields {
            await coopYield(2)
        }
        var isPending: Bool {
            session.busy || session.importingSave || tracker.openBackgroundTasks > 0 || tracker.activeSaveWrites > 0
        }
        for _ in 0..<10 where isPending {
            await coopYield(2)
        }
        for _ in 0..<200 where isPending {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Fake `EmulatorCore` tracking concurrency, lifecycle, pause/resume, and save writes.
    private final class ProbeCore: EmulatorCore, @unchecked Sendable {
        let id: Int
        let systemID: SystemID
        let coreName: String
        let video = VideoFrameStore()
        let supportsSaveState: Bool
        let supportsReset = true
        let supportsFastForward = true

        var romLoaded = false
        var started = false
        var paused = false
        var stopped = false
        var stopAndWaitCompleted = false
        var flushedCount = 0
        var fastForward = false
        var audioEnabled = true
        var respectSilentSwitch = false
        var runtimeError = false

        var failROMLoad = false
        var failNextSave = false
        var failNextLoad = false
        let loadROMYields = 1
        let saveYields = 2
        let loadYields = 1
        let stopYields = 1

        var stateCounter = 1
        var loadedPayloads: [String] = []
        var savedPayloads: [String] = []

        unowned let tracker: SessionTracker

        init(id: Int, systemID: SystemID, supportsSaveState: Bool, tracker: SessionTracker) {
            self.id = id
            self.systemID = systemID
            self.coreName = "Probe-\(systemID.rawValue)"
            self.supportsSaveState = supportsSaveState
            self.tracker = tracker
        }

        func loadROM(at url: URL, saves: SavePaths) async throws {
            await PlaySessionStateMachinePropertyTests.coopYield(loadROMYields)
            try await MainActor.run {
                if failROMLoad { throw FakeError.romLoadFailed }
                romLoaded = true
            }
        }

        func start() {
            started = true
            paused = false
            MainActor.assumeIsolated { tracker.noteStarted(self) }
        }

        func pause() {
            paused = true
        }

        func resume() {
            paused = false
        }

        func stop() {
            stopped = true
            paused = true
            MainActor.assumeIsolated { tracker.noteStopped(self) }
        }

        func stopAndWait() async {
            await MainActor.run { self.stop() }
            await PlaySessionStateMachinePropertyTests.coopYield(stopYields)
            await MainActor.run { self.stopAndWaitCompleted = true }
        }

        func reset() {
            stateCounter += 1
        }

        func setInput(_ input: EmulatorInputState) {}

        func setFastForward(_ enabled: Bool) {
            fastForward = enabled
        }

        func setAudio(enabled: Bool, respectSilentSwitch: Bool) {
            audioEnabled = enabled
            self.respectSilentSwitch = respectSilentSwitch
        }

        func saveState(to url: URL) async throws {
            await MainActor.run { tracker.beginSaveWrite(core: self) }
            do {
                await PlaySessionStateMachinePropertyTests.coopYield(saveYields)
                let payload: String = try await MainActor.run {
                    if failNextSave {
                        failNextSave = false
                        throw FakeError.saveFailed
                    }
                    stateCounter += 1
                    return "STATE-\(id)-\(stateCounter)"
                }
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try Data(payload.utf8).write(to: url, options: .atomic)
                await MainActor.run {
                    savedPayloads.append(payload)
                    tracker.endSaveWrite(core: self)
                }
            } catch {
                await MainActor.run { tracker.endSaveWrite(core: self) }
                throw error
            }
        }

        func loadState(from url: URL) async throws {
            await MainActor.run { tracker.beginStateLoad(core: self) }
            do {
                await PlaySessionStateMachinePropertyTests.coopYield(loadYields)
                try await MainActor.run {
                    if failNextLoad {
                        failNextLoad = false
                        throw FakeError.loadFailed
                    }
                }
                let data = try Data(contentsOf: url)
                let decoded = String(decoding: data, as: UTF8.self)
                await MainActor.run {
                    loadedPayloads.append(decoded)
                    tracker.endStateLoad(core: self)
                }
            } catch {
                await MainActor.run { tracker.endStateLoad(core: self) }
                throw error
            }
        }

        func flushSaveData() {
            flushedCount += 1
        }

        func hadRuntimeError() async -> Bool {
            await PlaySessionStateMachinePropertyTests.coopYield(1)
            return await MainActor.run { runtimeError }
        }
    }

    @MainActor
    private final class SessionTracker {
        weak var session: PlaySession?
        var cores: [ProbeCore] = []
        var liveCoreIDs: Set<Int> = []
        var routedCore: (any EmulatorCore)?
        var attachedVideo: VideoFrameStore?
        var releaseInputCount = 0
        var dismissCount = 0
        var appActive = true
        var soundEnabled = true
        var respectSilentSwitch = false

        var activeSaveWrites = 0
        var maxConcurrentSaveWrites = 0
        var activeStateLoads = 0
        var openBackgroundTasks = 0
        var backgroundTasksStarted = 0
        var backgroundTaskNames: [String] = []
        var installCallCount = 0
        var installWhileCoreLiveViolations = 0
        var saveWhileAutoResumePendingViolations = 0
        var saveWhileNotBusyViolations = 0
        var saveOnRuntimeErrorCoreViolations = 0
        var saveWithoutBackgroundTaskViolations = 0
        var requireBackgroundTaskOnSave = false
        var liveCoreOverflowViolations = 0

        func noteStarted(_ core: ProbeCore) {
            liveCoreIDs.insert(core.id)
            if liveCoreIDs.count > 1 {
                liveCoreOverflowViolations += 1
            }
        }

        func noteStopped(_ core: ProbeCore) {
            liveCoreIDs.remove(core.id)
        }

        func beginSaveWrite(core: ProbeCore) {
            activeSaveWrites += 1
            maxConcurrentSaveWrites = max(maxConcurrentSaveWrites, activeSaveWrites)
            if let session {
                if !session.busy {
                    saveWhileNotBusyViolations += 1
                }
                if session.autoResumePending {
                    saveWhileAutoResumePendingViolations += 1
                }
                if core.runtimeError {
                    saveOnRuntimeErrorCoreViolations += 1
                }
                if requireBackgroundTaskOnSave && openBackgroundTasks == 0 {
                    saveWithoutBackgroundTaskViolations += 1
                }
            }
        }

        func endSaveWrite(core: ProbeCore) {
            activeSaveWrites -= 1
        }

        func beginStateLoad(core: ProbeCore) {
            activeStateLoads += 1
        }

        func endStateLoad(core: ProbeCore) {
            activeStateLoads -= 1
        }
    }

    private enum Action {
        case openMenu
        case closeMenu
        case toggleMenuFromController
        case quickSave(fail: Bool)
        case quickLoad(fail: Bool)
        case loadPreviousSlot
        case restartFromScratch
        case scenePhase(PlayScenePhase)
        case triggerRuntimeError
        case setFastForward(Bool)
        case toggleAudio
        case importSave(replaces: Bool, planFails: Bool, installFails: Bool, confirmReplace: Bool)
        case leave(autoSave: Bool)
        case yield
    }

    // MARK: - Helpers

    private func makeFixture(
        system: SystemID,
        supportsSaveState: Bool,
        failFirstROMLoad: Bool,
        seed: UInt64
    ) throws -> (root: URL, paths: SavePaths, game: LibraryGame, session: PlaySession, tracker: SessionTracker) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("rp-playsession-prop-\(seed)-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = SavePaths(fileManager: fm, documentsURL: root)
        try paths.ensureDirectories()

        let ext = system.fileExtensions.first ?? "gba"
        let romURL = paths.gamesDirectory.appendingPathComponent("Game.\(ext)")
        try Data("ROM".utf8).write(to: romURL)

        let game = LibraryGame(
            id: UUID(),
            displayName: "Test Game",
            systemID: system,
            relativePath: "Game.\(ext)"
        )

        let tracker = SessionTracker()
        var nextCoreID = 0
        var shouldFailLoad = failFirstROMLoad
        let pendingPlanFailures = LockedBox<[String: Bool]>([:])
        let pendingInstallFailures = LockedBox<[String: Bool]>([:])
        let pendingReplaces = LockedBox<[String: Bool]>([:])

        let env = PlaySessionEnvironment(
            paths: paths,
            makeCore: {
                nextCoreID += 1
                let core = ProbeCore(
                    id: nextCoreID,
                    systemID: system,
                    supportsSaveState: supportsSaveState,
                    tracker: tracker
                )
                if shouldFailLoad {
                    shouldFailLoad = false
                    core.failROMLoad = true
                }
                tracker.cores.append(core)
                return core
            },
            validateROM: {},
            isAppActive: { tracker.appActive },
            inputState: { EmulatorInputState() },
            routeInput: { tracker.routedCore = $0 },
            releaseInput: { tracker.releaseInputCount += 1 },
            attachVideo: { tracker.attachedVideo = $0 },
            audio: { (tracker.soundEnabled, tracker.respectSilentSwitch) },
            beginBackgroundTask: { name in
                tracker.openBackgroundTasks += 1
                tracker.backgroundTasksStarted += 1
                tracker.backgroundTaskNames.append(name)
                var ended = false
                return {
                    if !ended {
                        ended = true
                        tracker.openBackgroundTasks -= 1
                    }
                }
            },
            waitForFirstFrame: { _, stop in
                // Yield several times so background/quit/save events can interleave during N64 boot.
                for _ in 0..<4 {
                    if stop() { return }
                    await PlaySessionStateMachinePropertyTests.coopYield(1)
                }
            },
            sleep: { _ in
                await PlaySessionStateMachinePropertyTests.coopYield(1)
            },
            planSaveImport: { url, game in
                await PlaySessionStateMachinePropertyTests.coopYield(2)
                let key = url.lastPathComponent
                if key.contains("planfail") || pendingPlanFailures.get(key) == true {
                    throw FakeError.planFailed
                }
                let replaces = key.contains("replace") || pendingReplaces.get(key) == true
                return SaveGameImportPlan(
                    sourceDescription: key,
                    destinationURL: paths.batterySaveURL(for: game),
                    replacesExisting: replaces,
                    warning: nil
                )
            },
            installSave: { plan, source, overwrite, gameID in
                let key = source.lastPathComponent
                let liveAtStart = await MainActor.run {
                    tracker.installCallCount += 1
                    return tracker.liveCoreIDs.count
                }
                await PlaySessionStateMachinePropertyTests.coopYield(2)
                let liveDuring = await MainActor.run { tracker.liveCoreIDs.count }
                if liveAtStart > 0 || liveDuring > 0 {
                    await MainActor.run { tracker.installWhileCoreLiveViolations += 1 }
                }
                if key.contains("installfail") || pendingInstallFailures.get(key) == true {
                    throw FakeError.installFailed
                }
                try FileManager.default.createDirectory(
                    at: plan.destinationURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try Data("IMPORTED-\(key)".utf8).write(to: plan.destinationURL, options: .atomic)
                try FreshBoot.mark(gameID, paths: paths)
            },
            openPick: { url in
                SecurityScopedAccess([url], start: { _ in false })
            }
        )

        let session = PlaySession(game: game, romURL: romURL, environment: env)
        tracker.session = session
        session.onDismiss = { tracker.dismissCount += 1 }
        return (root, paths, game, session, tracker)
    }

    private final class LockedBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T
        init(_ value: T) { self.value = value }
        func get<K: Hashable, V>(_ key: K) -> V? where T == [K: V] {
            lock.lock(); defer { lock.unlock() }
            return value[key]
        }
    }

    private func generateActions(_ g: inout PropertyGenerator, count: Int) -> [Action] {
        var actions: [Action] = []
        for _ in 0..<count {
            let pick = g.int(0...13)
            switch pick {
            case 0: actions.append(.openMenu)
            case 1: actions.append(.closeMenu)
            case 2: actions.append(.toggleMenuFromController)
            case 3: actions.append(.quickSave(fail: g.bool(0.25)))
            case 4: actions.append(.quickLoad(fail: g.bool(0.25)))
            case 5: actions.append(.loadPreviousSlot)
            case 6: actions.append(.restartFromScratch)
            case 7:
                let phases: [PlayScenePhase] = [.active, .inactive, .background]
                actions.append(.scenePhase(g.pick(phases)))
            case 8: actions.append(.triggerRuntimeError)
            case 9: actions.append(.setFastForward(g.bool()))
            case 10: actions.append(.toggleAudio)
            case 11:
                actions.append(.importSave(
                    replaces: g.bool(0.5),
                    planFails: g.bool(0.2),
                    installFails: g.bool(0.2),
                    confirmReplace: g.bool(0.7)
                ))
            case 12: actions.append(.leave(autoSave: g.bool(0.75)))
            default: actions.append(.yield)
            }
        }
        return actions
    }

    // MARK: - Properties

    /// Random interleaved sequences of PlaySession actions uphold T4, T5, T7, L4, single resident core, runtime-error safety, and clean shutdown.
    func testPlaySessionStateMachineHoldsAllInvariants() async throws {
        try await forAllAsync(count: 80) { g in
            let system: SystemID = g.pick([.gba, .n64, .psp])
            let supportsSaveState = g.bool(0.9)
            let failFirstROMLoad = g.bool(0.1)
            let preSeedSave = g.bool(0.6)
            let fixture = try self.makeFixture(
                system: system,
                supportsSaveState: supportsSaveState,
                failFirstROMLoad: failFirstROMLoad,
                seed: g.next()
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }

            let session = fixture.session
            let tracker = fixture.tracker
            let paths = fixture.paths
            let game = fixture.game

            if preSeedSave {
                let staged = try SaveStateStore.stagingSaveURL(system: system, gameID: game.id, paths: paths)
                try Data("SEED-SAVE".utf8).write(to: staged, options: .atomic)
                try SaveStateStore.commitStagedQuickSave(staged, system: system, gameID: game.id, paths: paths)
            }

            var spawned: [Task<Void, Never>] = []
            var trace: [String] = ["sys=\(system.rawValue) supportsSave=\(supportsSaveState) failFirst=\(failFirstROMLoad) preSeed=\(preSeedSave)"]

            // Boot starts asynchronously so actions can race with loading and N64 first-frame resume.
            let bootTask = Task { @MainActor in
                await session.boot()
            }
            spawned.append(bootTask)

            // Half the time let boot finish first; half the time start firing actions immediately.
            if g.bool(0.5) {
                await bootTask.value
            } else {
                await Self.coopYield(g.int(1...3))
            }

            let actions = self.generateActions(&g, count: g.int(8...20))
            var pickIndex = 0

            for action in actions {
                switch action {
                case .openMenu:
                    trace.append("openMenu")
                    session.setMenuOpen(true)

                case .closeMenu:
                    trace.append("closeMenu")
                    session.setMenuOpen(false)

                case .toggleMenuFromController:
                    trace.append("toggleMenuCtrl")
                    session.toggleMenuFromController()

                case .quickSave(let fail):
                    trace.append("quickSave(fail=\(fail))")
                    if let core = session.core as? ProbeCore {
                        core.failNextSave = fail
                    }
                    let t = Task { @MainActor in await session.quickSave() }
                    spawned.append(t)

                case .quickLoad(let fail):
                    trace.append("quickLoad(fail=\(fail))")
                    if let core = session.core as? ProbeCore {
                        core.failNextLoad = fail
                    }
                    session.submitLoadCommand(.quickLoad)

                case .loadPreviousSlot:
                    let entries = SaveStateStore.resolvedEntries(system: system, gameID: game.id, paths: paths)
                    if let entry = entries.dropFirst().first ?? entries.first {
                        trace.append("loadEntry(slot=\(entry.slot))")
                        session.submitLoadCommand(.loadEntry(entry))
                    } else {
                        trace.append("loadEntry(empty)")
                        session.submitLoadCommand(.quickLoad)
                    }

                case .restartFromScratch:
                    trace.append("restart")
                    session.submitLoadCommand(.restartFromScratch)

                case .scenePhase(let phase):
                    trace.append("scene(\(phase))")
                    tracker.appActive = (phase == .active)
                    session.scenePhaseChanged(phase)

                case .triggerRuntimeError:
                    trace.append("runtimeError")
                    // Only a running (unpaused, unstopped) core executes frames and can hit a runtime error.
                    if let core = session.core as? ProbeCore, core.started, !core.paused, !core.stopped {
                        core.runtimeError = true
                    }

                case .setFastForward(let on):
                    trace.append("ff(\(on))")
                    session.setFastForward(on)

                case .toggleAudio:
                    tracker.soundEnabled.toggle()
                    trace.append("audio(\(tracker.soundEnabled))")
                    session.applyAudioSettings()

                case .importSave(let replaces, let planFails, let installFails, let confirmReplace):
                    pickIndex += 1
                    var tag = "pick-\(pickIndex)"
                    if replaces { tag += "-replace" }
                    if planFails { tag += "-planfail" }
                    if installFails { tag += "-installfail" }
                    let pickURL = fixture.root.appendingPathComponent("\(tag).sav")
                    try? Data("BAT".utf8).write(to: pickURL)
                    trace.append("import(\(tag),confirm=\(confirmReplace))")
                    session.handleSaveImportSelection(.success([pickURL]))
                    // Give planning a chance to settle or interleave.
                    await Self.coopYield(g.int(1...4))
                    if let pending = session.pendingImport {
                        if confirmReplace {
                            session.pendingImport = nil
                            session.commitSaveImport(pending, overwrite: true)
                        } else {
                            session.cancelPendingImport()
                        }
                    }

                case .leave(let autoSave):
                    trace.append("leave(autoSave=\(autoSave))")
                    let t = Task { @MainActor in await session.leave(autoSave: autoSave) }
                    spawned.append(t)

                case .yield:
                    trace.append("yield")
                    await Self.coopYield(g.int(1...4))
                }

                // Step-level invariants (checked continuously while concurrent work runs):
                XCTAssertLessThanOrEqual(
                    tracker.maxConcurrentSaveWrites, 1,
                    "T4 violated: concurrent saveState writes. Trace: \(trace)"
                )
                XCTAssertEqual(
                    tracker.saveWhileNotBusyViolations, 0,
                    "T4 violated: saveState ran while session.busy == false. Trace: \(trace)"
                )
                XCTAssertEqual(
                    tracker.saveWhileAutoResumePendingViolations, 0,
                    "T5 violated: saveState ran while N64 autoResumePending == true. Trace: \(trace)"
                )
                XCTAssertEqual(
                    tracker.saveOnRuntimeErrorCoreViolations, 0,
                    "Saved a core that had hit a runtime error. Trace: \(trace)"
                )
                XCTAssertEqual(
                    tracker.liveCoreOverflowViolations, 0,
                    "5028062 violated: more than one core live simultaneously. Trace: \(trace)"
                )
                XCTAssertEqual(
                    tracker.installWhileCoreLiveViolations, 0,
                    "Battery save installed while a core was still running. Trace: \(trace)"
                )

                await Self.coopYield(1)
            }

            // Always end by leaving (possibly a second time — leave must be idempotent).
            let finalAutoSave = g.bool(0.7)
            trace.append("finalLeave(autoSave=\(finalAutoSave))")
            await session.leave(autoSave: finalAutoSave)
            // Calling leave a second time must be a no-op (dismiss still called once).
            await session.leave(autoSave: true)

            for task in spawned {
                await task.value
            }
            // Drain any detached/child MainActor tasks (background save, save import, load coordinator, error watcher).
            await Self.waitUntilSettled(session: session, tracker: tracker, initialYields: 25)

            // Post-shutdown invariants:
            XCTAssertTrue(session.didLeave, "didLeave must be true after leave. Trace: \(trace)")
            XCTAssertEqual(tracker.dismissCount, 1, "onDismiss must fire exactly once. Trace: \(trace)")
            XCTAssertNil(session.core, "session.core must be nil after leave. Trace: \(trace)")
            XCTAssertNil(tracker.routedCore, "routedCore must be nil after leave. Trace: \(trace)")
            XCTAssertNil(tracker.attachedVideo, "attachedVideo must be nil after leave. Trace: \(trace)")
            XCTAssertTrue(tracker.liveCoreIDs.isEmpty, "No core may remain live after leave. Trace: \(trace)")
            for core in tracker.cores where core.started {
                XCTAssertTrue(core.stopped, "Every started core must be stopped after leave. Trace: \(trace)")
            }
            XCTAssertFalse(session.busy, "session.busy must clear after all work settles. Trace: \(trace)")
            XCTAssertFalse(session.importingSave, "session.importingSave must clear after all work settles. Trace: \(trace)")
            XCTAssertNil(session.pendingImport, "pendingImport must be cleared on leave (no leaked SecurityScopedAccess). Trace: \(trace)")
            XCTAssertEqual(tracker.openBackgroundTasks, 0, "Leaked background task (L4/T7). Trace: \(trace)")
            XCTAssertEqual(tracker.activeSaveWrites, 0, "Dangling save write. Trace: \(trace)")

            // A save import initiated after leaving must be ignored cleanly (no install, no leaked access).
            let installsAfterLeave = tracker.installCallCount
            let postLeavePick = fixture.root.appendingPathComponent("post-leave.sav")
            try Data("LATE".utf8).write(to: postLeavePick)
            session.handleSaveImportSelection(.success([postLeavePick]))
            await Self.coopYield(4)
            XCTAssertEqual(tracker.installCallCount, installsAfterLeave, "Save import initiated after leave must not install")
            XCTAssertNil(session.pendingImport)
            XCTAssertFalse(session.importingSave)
            // No orphan staging temp files left behind when idle.
            let saveDir = SaveStateStore.quickSaveDirectory(system: system, gameID: game.id, paths: paths)
            let files = (try? FileManager.default.contentsOfDirectory(atPath: saveDir.path)) ?? []
            XCTAssertFalse(
                files.contains { $0.contains(".staging") },
                "Stale staging file left on disk: \(files). Trace: \(trace)"
            )
        }
    }

    /// Foreground pause/resume invariant (f5e8328): after any sequence of scene phases and menu toggles, an active foreground session with menu closed is running, and with menu open or inactive is paused.
    func testForegroundActiveSessionNeverStaysPaused() async throws {
        try await forAllAsync(count: 60) { g in
            let system: SystemID = g.pick([.gba, .n64, .psp])
            let fixture = try self.makeFixture(
                system: system,
                supportsSaveState: true,
                failFirstROMLoad: false,
                seed: g.next()
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }

            let session = fixture.session
            let tracker = fixture.tracker
            var trace: [String] = ["sys=\(system.rawValue)"]

            // Initial appActive can be false during a slow load (f5e8328!).
            tracker.appActive = g.bool(0.7)
            trace.append("initActive=\(tracker.appActive)")
            let bootTask = Task { @MainActor in await session.boot() }

            // Optionally flip appActive mid-boot (exact f5e8328 scenario).
            if g.bool(0.5) {
                await Self.coopYield(g.int(1...3))
                tracker.appActive = g.bool()
                let phase: PlayScenePhase = tracker.appActive ? .active : g.pick([.inactive, .background])
                trace.append("midBootScene(\(phase))")
                session.scenePhaseChanged(phase)
            }
            await bootTask.value

            for _ in 0..<g.int(4...12) {
                let op = g.int(0...4)
                switch op {
                case 0:
                    let phase: PlayScenePhase = g.pick([.active, .inactive, .background])
                    tracker.appActive = (phase == .active)
                    trace.append("scene(\(phase))")
                    session.scenePhaseChanged(phase)
                case 1:
                    trace.append("openMenu")
                    session.setMenuOpen(true)
                case 2:
                    trace.append("closeMenu")
                    session.setMenuOpen(false)
                case 3:
                    trace.append("toggleCtrl")
                    session.toggleMenuFromController()
                default:
                    trace.append("quickSave")
                    await session.quickSave()
                }
                // Wait for any background save to settle.
                await Self.waitUntilSettled(session: session, tracker: tracker, initialYields: 0)

                if let core = session.core as? ProbeCore, session.phase == .running, !session.didLeave {
                    if tracker.appActive && !session.menuOpen {
                        XCTAssertFalse(core.paused, "f5e8328 violated: active foreground game stuck paused. Trace: \(trace)")
                    } else {
                        XCTAssertTrue(core.paused, "Game should be paused while inactive or menuOpen. Trace: \(trace)")
                    }
                }
            }

            await session.leave(autoSave: true)
            await Self.waitUntilSettled(session: session, tracker: tracker, initialYields: 10)
            XCTAssertEqual(tracker.openBackgroundTasks, 0)
        }
    }

    /// N64 first-frame resume (T5): backgrounding or quitting before the first frame never overwrites the existing slot 0 save with the intro.
    func testN64NeverOverwritesSlotZeroBeforeAutoResumeLands() async throws {
        try await forAllAsync(count: 40) { g in
            let fixture = try self.makeFixture(
                system: .n64,
                supportsSaveState: true,
                failFirstROMLoad: false,
                seed: g.next()
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }

            let session = fixture.session
            let tracker = fixture.tracker
            let paths = fixture.paths
            let game = fixture.game

            // Seed a known good slot-0 save from the previous session.
            let staged = try SaveStateStore.stagingSaveURL(system: .n64, gameID: game.id, paths: paths)
            let originalPayload = Data("GOOD-N64-PROGRESS-\(g.int(1...9999))".utf8)
            try originalPayload.write(to: staged, options: .atomic)
            try SaveStateStore.commitStagedQuickSave(staged, system: .n64, gameID: game.id, paths: paths)

            let bootTask = Task { @MainActor in await session.boot() }

            // Wait until boot reaches the N64 waitForFirstFrame window (autoResumePending == true).
            for _ in 0..<15 where !session.autoResumePending {
                await Self.coopYield(1)
            }
            if session.autoResumePending {
                let trigger = g.int(0...2)
                switch trigger {
                case 0:
                    tracker.appActive = false
                    session.scenePhaseChanged(.background)
                case 1:
                    await session.quickSave()
                default:
                    await session.leave(autoSave: true)
                }
            }

            await bootTask.value
            if !session.didLeave {
                await session.leave(autoSave: false)
            }
            await Self.waitUntilSettled(session: session, tracker: tracker, initialYields: 15)

            let entries = SaveStateStore.resolvedEntries(system: .n64, gameID: game.id, paths: paths)
            let slot0Data = try entries.first.map { try Data(contentsOf: $0.url) }
            XCTAssertEqual(slot0Data, originalPayload, "T5 violated: N64 slot 0 overwritten before auto-resume landed")
            XCTAssertEqual(tracker.saveWhileAutoResumePendingViolations, 0)
        }
    }

    /// Background and Quit auto-saves (T7, L4) always run inside a balanced `beginBackgroundTask` and never leak background time even when the save fails.
    func testBackgroundAndQuitSavesAlwaysHoldBackgroundTask() async throws {
        try await forAllAsync(count: 60) { g in
            let system: SystemID = g.pick([.gba, .n64, .psp])
            let fixture = try self.makeFixture(
                system: system,
                supportsSaveState: true,
                failFirstROMLoad: false,
                seed: g.next()
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }

            let session = fixture.session
            let tracker = fixture.tracker
            await session.boot()

            tracker.requireBackgroundTaskOnSave = true
            let failSave = g.bool(0.35)
            if let core = session.core as? ProbeCore {
                core.failNextSave = failSave
            }

            if g.bool() {
                tracker.appActive = false
                session.scenePhaseChanged(.background)
                await Self.waitUntilSettled(session: session, tracker: tracker, initialYields: 10)
                XCTAssertTrue(
                    tracker.backgroundTaskNames.contains("RetroPlay.BackgroundSave"),
                    "Background save must claim RetroPlay.BackgroundSave"
                )
            } else {
                await session.leave(autoSave: true)
                XCTAssertTrue(
                    tracker.backgroundTaskNames.contains("RetroPlay.QuitSave"),
                    "Quit auto-save must claim RetroPlay.QuitSave (L4)"
                )
            }

            if !session.didLeave {
                await session.leave(autoSave: g.bool())
            }
            await Self.waitUntilSettled(session: session, tracker: tracker, initialYields: 15)

            XCTAssertEqual(tracker.saveWithoutBackgroundTaskViolations, 0, "Background/Quit save ran outside beginBackgroundTask")
            XCTAssertEqual(tracker.openBackgroundTasks, 0, "Background task leaked (T7)")
        }
    }

    /// Closing the pause menu while Quit auto-save is running leaves the menu open on “Saving…” and never resumes the core.
    func testSetMenuOpenIgnoredWhileLeaving() async throws {
        let fixture = try makeFixture(system: .gba, supportsSaveState: true, failFirstROMLoad: false, seed: 1)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let session = fixture.session
        await session.boot()
        let core = try XCTUnwrap(session.core as? ProbeCore)

        session.setMenuOpen(true)
        XCTAssertTrue(session.menuOpen)
        XCTAssertTrue(core.paused)

        let leaveTask = Task { @MainActor in
            await session.leave(autoSave: true)
        }
        await Self.coopYield(1)
        XCTAssertTrue(session.leaving)

        session.setMenuOpen(false)
        XCTAssertTrue(session.menuOpen, "setMenuOpen(false) must not hide the pause menu while leaving")
        XCTAssertTrue(core.paused, "core must remain paused while leaving")

        await leaveTask.value
        XCTAssertTrue(session.menuOpen)
        XCTAssertTrue(core.stopped)
    }
}
