// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// What a play session needs from the app: the core it runs, the player's input and screen,
/// background time, and the file work that may wait on a share. The app passes the real ones
/// (PlayView); tests pass fakes and drive the session through any order of events.
public struct PlaySessionEnvironment {
    public var paths: SavePaths
    public var libraryGames: @MainActor () -> [LibraryGame]
    public var makeCore: @MainActor () -> any EmulatorCore
    /// Checks the game file before it loads (a PSP disc must be the game the row names).
    public var validateROM: @MainActor () throws -> Void
    /// Read live: a `scenePhase` captured when a long load began can be stale (f5e8328).
    public var isAppActive: @MainActor () -> Bool
    public var inputState: @MainActor () -> EmulatorInputState
    /// Sends the player's input to this core from now on (nil: to none).
    public var routeInput: @MainActor ((any EmulatorCore)?) -> Void
    /// Lets go of every held touch and button.
    public var releaseInput: @MainActor () -> Void
    /// Applies gated physical controller/keyboard state to the input model.
    public var applyPhysicalInput: @MainActor (PhysicalPadState) -> Void
    /// Reads the live physical controller/keyboard state right now (used when the pause menu
    /// closes so held buttons are masked even before the next controller event arrives).
    public var currentPhysicalInput: @MainActor () -> PhysicalPadState?
    /// Shows this core's picture on an external display (nil: none).
    public var attachVideo: @MainActor (VideoFrameStore?) -> Void
    public var audio: @MainActor () -> (enabled: Bool, respectSilentSwitch: Bool)
    /// Starts background time (iOS keeps the app running while it's held); returns its end.
    public var beginBackgroundTask: @MainActor (String) -> @MainActor () -> Void
    /// Returns once the core has drawn, it timed out, or `stop()` is true.
    public var waitForFirstFrame: @MainActor (any EmulatorCore, @escaping @MainActor () -> Bool) async -> Void
    public var sleep: @Sendable (Duration) async -> Void
    /// Reads the picked battery save and plans its import (off the main actor).
    public var planSaveImport: @Sendable (URL, LibraryGame) async throws -> SaveGameImportPlan
    /// Installs a planned battery save and marks the game to boot fresh (off the main actor).
    public var installSave: @Sendable (SaveGameImportPlan, URL, Bool, UUID) async throws -> Void
    /// Opens the picked file (and any alias it is), held until its import ends.
    public var openPick: @MainActor (URL) -> SecurityScopedAccess

    public init(
        paths: SavePaths,
        libraryGames: @escaping @MainActor () -> [LibraryGame] = { [] },
        makeCore: @escaping @MainActor () -> any EmulatorCore,
        validateROM: @escaping @MainActor () throws -> Void,
        isAppActive: @escaping @MainActor () -> Bool,
        inputState: @escaping @MainActor () -> EmulatorInputState,
        routeInput: @escaping @MainActor ((any EmulatorCore)?) -> Void,
        releaseInput: @escaping @MainActor () -> Void,
        applyPhysicalInput: @escaping @MainActor (PhysicalPadState) -> Void = { _ in },
        currentPhysicalInput: @escaping @MainActor () -> PhysicalPadState? = { nil },
        attachVideo: @escaping @MainActor (VideoFrameStore?) -> Void,
        audio: @escaping @MainActor () -> (enabled: Bool, respectSilentSwitch: Bool),
        beginBackgroundTask: @escaping @MainActor (String) -> @MainActor () -> Void,
        waitForFirstFrame: @escaping @MainActor (any EmulatorCore, @escaping @MainActor () -> Bool) async -> Void,
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        planSaveImport: @escaping @Sendable (URL, LibraryGame) async throws -> SaveGameImportPlan,
        installSave: @escaping @Sendable (SaveGameImportPlan, URL, Bool, UUID) async throws -> Void,
        openPick: @escaping @MainActor (URL) -> SecurityScopedAccess = { SecurityScopedAccess([$0]) }
    ) {
        self.paths = paths
        self.libraryGames = libraryGames
        self.makeCore = makeCore
        self.validateROM = validateROM
        self.isAppActive = isAppActive
        self.inputState = inputState
        self.routeInput = routeInput
        self.releaseInput = releaseInput
        self.applyPhysicalInput = applyPhysicalInput
        self.currentPhysicalInput = currentPhysicalInput
        self.attachVideo = attachVideo
        self.audio = audio
        self.beginBackgroundTask = beginBackgroundTask
        self.waitForFirstFrame = waitForFirstFrame
        self.sleep = sleep
        self.planSaveImport = planSaveImport
        self.installSave = installSave
        self.openPick = openPick
    }
}

/// The app's scene phase, as a play session reacts to it.
public enum PlayScenePhase: Sendable {
    case active, inactive, background
}

/// One game being played: booting (and auto-resuming) its core, quick saves and loads,
/// Restart from Scratch, Import Battery Save, the app leaving the foreground, and Quit. The
/// rules that keep saves safe live here, where tests can drive them in any order: one save
/// write at a time (T4), no auto-save over slot 0 before an N64 resume lands (T5), no save of a
/// core that hit a runtime error, background and Quit saves inside background time (T7, L4), one
/// game resident at a time (5028062), a game never left paused in the foreground (f5e8328).
@MainActor
@Observable
public final class PlaySession {
    public enum Phase: Equatable, Sendable {
        case loading
        case running
        case failed(String)
    }

    public struct Toast: Equatable, Sendable {
        public let id = UUID()
        public let text: String
    }

    /// A battery save waiting for "Replace?" confirmation (security scope still open).
    public struct PendingSaveImport {
        /// What's read (the pick, or what an alias points at).
        public let url: URL
        /// The pick's access (and any unpacked copy of it), held until the import ends.
        public let access: SecurityScopedAccess
        public let plan: SaveGameImportPlan
    }

    public let game: LibraryGame
    public let romURL: URL
    @ObservationIgnored public let environment: PlaySessionEnvironment
    /// Closes Play (set by the view).
    @ObservationIgnored public var onDismiss: @MainActor () -> Void = {}

    public private(set) var core: (any EmulatorCore)?
    public private(set) var phase: Phase = .loading
    /// Opening it pauses the game; closing it resumes the game while the app is active.
    public private(set) var menuOpen = false
    public private(set) var fastForward = false
    /// A save state is being written or loaded; claimed before the first await (invariant T4).
    public private(set) var busy = false
    /// A battery save is being planned or installed: Import, Reset and Quit wait, so no core
    /// boots with the old save and flushes it over the new one.
    public private(set) var importingSave = false
    public private(set) var saveEntries: [SaveStateStore.Entry] = []
    /// When the game itself last wrote its save (battery or PSP SAVEDATA), shown in Saves.
    public private(set) var inGameSaveDate: Date?
    public private(set) var toast: Toast?
    public var alertMessage: String?
    public var saveImportMessage: String?
    public var pendingImport: PendingSaveImport?
    /// Quit was chosen: the menu stays up, disabled, while the auto-save finishes.
    public private(set) var leaving = false
    /// Set once by `leave`; nothing boots or saves after it.
    public private(set) var didLeave = false
    /// The N64 core boots before its resume can load (after the first frame); until it lands the
    /// core is still showing the intro, so no auto-save may overwrite slot 0 with it.
    public private(set) var autoResumePending = false

    @ObservationIgnored private var sessionToken = 0
    @ObservationIgnored private let loadQueue = PlayLoadQueue()
    /// Keeps pause-menu presses (and buttons/keys still held when the menu closes) out of the game.
    @ObservationIgnored private var menuGate = MenuInputGate()

    public init(game: LibraryGame, romURL: URL, environment: PlaySessionEnvironment) {
        self.game = game
        self.romURL = romURL
        self.environment = environment
    }

    private var system: SystemID { game.systemID }
    private var paths: SavePaths { environment.paths }

    // MARK: - Small actions

    public func setFastForward(_ enabled: Bool) {
        fastForward = enabled
        core?.setFastForward(enabled)
    }

    public func applyAudioSettings() {
        let audio = environment.audio()
        core?.setAudio(enabled: audio.enabled, respectSilentSwitch: audio.respectSilentSwitch)
    }

    public func showToast(_ text: String) {
        toast = Toast(text: text)
    }

    /// Clears the toast if it is still `toast` (the view hides it after a moment).
    public func clearToast(_ shown: Toast) {
        if toast == shown { toast = nil }
    }

    public func refreshSaveEntries() {
        saveEntries = SaveStateStore.resolvedEntries(system: system, gameID: game.id, paths: paths)
        inGameSaveDate = InGameSave.lastSaved(for: game, in: environment.libraryGames(), paths: paths)
    }

    private func resumeIfActive() {
        guard !busy, !importingSave, !menuOpen, !didLeave, !leaving, environment.isAppActive() else { return }
        core?.resume()
    }

    /// Routes physical controller/keyboard input through the pause-menu gate so buttons held
    /// while the menu is open (or still held when it closes) stay out of the game until released.
    public func applyPhysicalInput(_ pad: PhysicalPadState) {
        environment.applyPhysicalInput(menuGate.filter(pad))
    }

    public func setMenuOpen(_ open: Bool) {
        guard !leaving, open != menuOpen else { return }
        menuOpen = open
        if open {
            _ = menuGate.setMenuOpen(true)
            environment.releaseInput()
            core?.pause()
            inGameSaveDate = InGameSave.lastSaved(for: game, in: environment.libraryGames(), paths: paths)
        } else {
            // Snapshot live hardware input before lifting the gate so a button or key held when
            // the menu closes (e.g. pad A on Resume or keyboard Return) is masked even if the
            // menu-close action ran ahead of the controller's valueChangedHandler.
            if let live = environment.currentPhysicalInput() {
                _ = menuGate.filter(live)
            }
            environment.applyPhysicalInput(menuGate.setMenuOpen(false))
            resumeIfActive()
        }
    }

    // MARK: - Saves

    /// Writes to a staging file, then rotates it in as the newest of five saves.
    private func writeQuickSave(_ core: any EmulatorCore) async throws {
        // One writer at a time: every caller claims `busy` before its first await.
        assert(busy, "writeQuickSave runs only while busy is held")
        let staged = try SaveStateStore.stagingSaveURL(system: system, gameID: game.id, paths: paths)
        do {
            try await core.saveState(to: staged)
            try SaveStateStore.commitStagedQuickSave(staged, system: system, gameID: game.id, paths: paths)
        } catch {
            SaveStateStore.discardPendingQuickSave(system: system, gameID: game.id, paths: paths)
            throw error
        }
        refreshSaveEntries()
    }

    public func quickSave() async {
        guard let core, core.supportsSaveState, !busy, !importingSave, !leaving, !didLeave, !autoResumePending else { return }
        busy = true
        // Pause before checking runtime error so no frame runs between the check and the save.
        core.pause()
        defer {
            busy = false
            resumeIfActive()
        }
        // A core stopped on a runtime error would save (and later resume) the broken state.
        guard await !core.hadRuntimeError(), self.core === core, !didLeave else { return }
        do {
            try await writeQuickSave(core)
            if !didLeave, !leaving {
                setMenuOpen(false)
            }
            showToast("State saved")
        } catch {
            showToast("Save failed: \(error.localizedDescription)")
        }
    }

    public func submitLoadCommand(_ command: PlayLoadCommand) {
        loadQueue.submit { [self] stillCurrent in
            await PlayLoad.run(
                command,
                context: PlayLoad.Context(
                    core: core,
                    saveBusy: busy || importingSave,
                    system: system,
                    gameID: game.id,
                    paths: paths
                ),
                apply: { self.applyLoadEffect($0) },
                bootFresh: { await self.restartFromScratch() },
                shouldAbandon: { !stillCurrent() || self.didLeave }
            )
        }
    }

    private func applyLoadEffect(_ effect: PlayLoad.Effect) {
        switch effect {
        case .status(let line):
            showToast(line)
        case .loaded(let line):
            setMenuOpen(false)
            showToast(line)
        case .alert(let message):
            alertMessage = message
        case .refreshEntries:
            refreshSaveEntries()
        case .setBusy(let value):
            busy = value
            if !value { resumeIfActive() }
        }
    }

    /// Reset (Saves menu): states are already deleted; boot again without auto-resume.
    private func restartFromScratch() async {
        guard !importingSave else { return }
        setMenuOpen(false)
        await reboot(autoResume: false)
    }

    private func reboot(autoResume: Bool) async {
        sessionToken += 1
        environment.attachVideo(nil)
        let oldCore = core
        core = nil
        await oldCore?.stopAndWait()
        autoResumePending = false
        environment.releaseInput()
        fastForward = false
        refreshSaveEntries()
        guard !didLeave else { return }
        await boot(autoResume: autoResume)
    }

    // MARK: - Battery save import

    /// The file picked in Import Battery Save: planned off the main actor, then imported, or
    /// held for "Replace?" when it would replace the game's save.
    public func handleSaveImportSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            saveImportMessage = error.localizedDescription
        case .success(let urls):
            guard let picked = urls.first, !importingSave, !didLeave, !leaving else { return }
            core?.pause()
            // Logged (access, alias, readable); an alias is read where it points. The access
            // stays until the import has finished or failed.
            let access = environment.openPick(picked)
            let url = access.readURLs[0]
            let game = game
            let plan = environment.planSaveImport
            // Planning reads the file (and walks a PSP folder in coordinated reads), so it runs
            // off the main actor; Import, Reset and Quit wait meanwhile.
            importingSave = true
            Task {
                let planned: Result<SaveGameImportPlan, Error>
                do {
                    planned = .success(try await plan(url, game))
                } catch {
                    planned = .failure(error)
                }
                importingSave = false
                guard !didLeave, !leaving else {
                    access.stop()
                    return
                }
                switch planned {
                case .success(let plan):
                    let pending = PendingSaveImport(url: url, access: access, plan: plan)
                    if plan.replacesExisting {
                        cancelPendingImport()
                        pendingImport = pending
                    } else {
                        commitSaveImport(pending, overwrite: false)
                    }
                case .failure(let error):
                    access.stop()
                    // Said when Files didn't grant access, so the alert tells the whole story.
                    saveImportMessage = error.localizedDescription
                        + (access.refused.isEmpty ? "" : " Files didn't give RetroPlay access to it.")
                }
            }
        }
    }

    public func cancelPendingImport() {
        pendingImport?.access.stop()
        pendingImport = nil
    }

    /// "Replace" on the confirmation, or a plan that replaces nothing.
    public func commitSaveImport(_ pending: PendingSaveImport, overwrite: Bool) {
        Task { await performSaveImport(pending, overwrite: overwrite) }
    }

    private func performSaveImport(_ pending: PendingSaveImport, overwrite: Bool) async {
        defer { pending.access.stop() }
        guard !importingSave, !didLeave, !leaving else { return }
        importingSave = true
        defer {
            importingSave = false
            resumeIfActive()
        }
        // Cancel any pending load/restart command so it cannot race the battery-save install.
        loadQueue.cancel()
        guard await PlayLoad.waitForSaveIdle(isSaveBusy: { self.busy }, sleep: sleepNanoseconds) else {
            saveImportMessage = PlayLoad.saveIdleTimeoutNotice
            return
        }
        guard !didLeave, !leaving else { return }
        let endBackgroundTime = environment.beginBackgroundTask("RetroPlay.SaveImport")
        defer { endBackgroundTime() }
        // Stop the game first: its teardown flush would otherwise overwrite the imported file.
        if let running = core {
            // Keep the session: if the save cannot be written, change nothing.
            if running.supportsSaveState, !autoResumePending {
                // Held across the await below too: a background save must not start a second
                // write of the same staging file meanwhile (invariant T4).
                busy = true
                // Pause before checking runtime error so no frame runs between the check and the save.
                running.pause()
                // A core stopped on a runtime error would save (and later resume) the broken state.
                if await !running.hadRuntimeError(), self.core === running, !didLeave {
                    do {
                        try await writeQuickSave(running)
                    } catch {
                        busy = false
                        saveImportMessage = "Couldn't save your progress before importing, so nothing was changed. \(error.localizedDescription)"
                        return
                    }
                }
                busy = false
            }
            guard !didLeave, !leaving, core === running else { return }
            sessionToken += 1
            environment.attachVideo(nil)
            core = nil
            await running.stopAndWait()
        } else {
            // Even with no running core yet, bump the token so an in-flight boot() loading a ROM
            // cannot start a core while installSave writes the battery save.
            sessionToken += 1
        }
        guard !didLeave, !leaving else { return }
        var imported = false
        do {
            // Off the main actor: a coordinated read of a file in iCloud Drive or on a share
            // can wait. The source's security scope stays open until this function returns
            // (the defer above), and the game is already stopped.
            // Marked to boot fresh as part of the install, as the library import does: if the
            // app ends before a new quick save, the next launch mustn't resume the old one.
            try await environment.installSave(pending.plan, pending.url, overwrite, game.id)
            imported = true
            // A warning (a save RetroPlay couldn't check is this game's) stays until it's read.
            if let warning = pending.plan.warning {
                saveImportMessage = warning
            } else {
                showToast("Imported \(pending.plan.sourceDescription)")
            }
        } catch {
            saveImportMessage = error.localizedDescription
        }
        // Rechecked: the player may have left while the save was written.
        if !didLeave {
            setMenuOpen(false)
            // Imported: boot fresh so the new battery save is what the game reads (a save
            // state would carry the old one). Failed: pick up from the save just written.
            await reboot(autoResume: !imported)
        }
    }

    private var sleepNanoseconds: @Sendable (UInt64) async throws -> Void {
        let sleep = environment.sleep
        return { await sleep(.nanoseconds(Int64($0))) }
    }

    // MARK: - Leaving

    /// Auto-saves (when asked and possible), then stops the core and dismisses. Runs once.
    /// The save runs inside background time, so going home right after Quit still finishes it
    /// (invariant L4).
    public func leave(autoSave: Bool) async {
        guard !didLeave else { return }
        didLeave = true
        leaving = true
        core?.pause()
        loadQueue.cancel()
        let endBackgroundTime = environment.beginBackgroundTask("RetroPlay.QuitSave")
        defer { endBackgroundTime() }
        let idle = await PlayLoad.waitForSaveIdle(isSaveBusy: { self.busy }, sleep: sleepNanoseconds)
        if autoSave, idle,
           // Before the N64 resume lands the core shows the intro; saving would replace slot 0.
           !autoResumePending,
           let core, core.supportsSaveState {
            // Claimed before the await below, so no other writer starts meanwhile (invariant T4).
            busy = true
            defer { busy = false }
            // Pause before checking runtime error so no frame runs between the check and the save.
            core.pause()
            // A core stopped on a runtime error would save (and later resume) the broken state.
            if await !core.hadRuntimeError() {
                do {
                    try await writeQuickSave(core)
                } catch {
                    NSLog("RP auto-save failed system=%@ error=%@", system.rawValue, String(describing: error))
                }
            }
        }
        sessionToken += 1
        await shutdown()
        onDismiss()
    }

    private func shutdown() async {
        cancelPendingImport()
        environment.routeInput(nil)
        environment.releaseInput()
        environment.attachVideo(nil)
        let running = core
        core = nil
        await running?.stopAndWait()
    }

    public func scenePhaseChanged(_ newPhase: PlayScenePhase) {
        guard let core else { return }
        switch newPhase {
        case .active:
            resumeIfActive()
        case .inactive:
            // Control Center, a call banner: pause only; the player is usually coming back.
            environment.releaseInput()
            core.pause()
            core.flushSaveData()
        case .background:
            environment.releaseInput()
            core.pause()
            core.flushSaveData()
            saveForBackground(core)
        }
    }

    /// iOS may end a backgrounded app without warning; keep a save state of where the
    /// player was. Runs inside a background task so the write can finish.
    private func saveForBackground(_ core: any EmulatorCore) {
        guard core.supportsSaveState, phase == .running, !busy, !importingSave, !leaving, !didLeave,
              !autoResumePending
        else { return }
        busy = true
        let endBackgroundTime = environment.beginBackgroundTask("RetroPlay.BackgroundSave")
        Task { @MainActor in
            defer {
                busy = false
                resumeIfActive()
                endBackgroundTime()
            }
            // A core stopped on a runtime error would save (and later resume) the broken state.
            guard await !core.hadRuntimeError(), self.core === core else { return }
            do {
                try await writeQuickSave(core)
            } catch {
                NSLog("RP background save failed system=%@ error=%@", system.rawValue, String(describing: error))
            }
        }
    }

    // MARK: - Boot

    /// Opening a menu from a controller: nothing to pause while loading, failed, or quitting.
    public func toggleMenuFromController() {
        guard phase == .running, !leaving else { return }
        setMenuOpen(!menuOpen)
    }

    public func boot(autoResume: Bool = true) async {
        guard core == nil, !didLeave else { return }
        let token = sessionToken
        phase = .loading
        let started = Perf.Span("GameStart")
        let instance = environment.makeCore()
        environment.routeInput(instance)

        do {
            try environment.validateROM()
            let loading = Perf.Span("RomLoad")
            try await instance.loadROM(at: romURL, saves: paths)
            loading.end()
        } catch {
            guard token == sessionToken else { return }
            phase = .failed(error.localizedDescription)
            return
        }
        // The view may have been closed (or restarted) while the ROM was loading.
        guard !Task.isCancelled, token == sessionToken, !didLeave else {
            instance.stop()
            return
        }

        // Saves imported from the library since the last session: boot fresh, as an in-game
        // import does, since the quick save would bring the old save back.
        let freshAfterImport = autoResume && FreshBoot.isPending(game.id, system: system, paths: paths)
        let autoResume = autoResume && !freshAfterImport
        let importedAt = FreshBoot.importDate(game.id, paths: paths)

        // Re-entering a game continues from the save written when it was last left.
        // mupen64plus-next rejects retro_unserialize until its first retro_run, so N64
        // resumes after the first frame instead of before start().
        let resumeBeforeStart = system != .n64
        var resumeStatus = AutoResumeLoader.Status.firstRun
        if autoResume, resumeBeforeStart {
            resumeStatus = await AutoResumeLoader.apply(
                core: instance,
                system: system,
                gameID: game.id,
                paths: paths,
                notBefore: importedAt,
                shouldContinue: { token == self.sessionToken && !self.didLeave }
            )
            refreshSaveEntries()
        }
        guard token == sessionToken, !didLeave else {
            instance.stop()
            return
        }

        autoResumePending = autoResume && !resumeBeforeStart
        core = instance
        environment.attachVideo(instance.video)
        instance.setInput(environment.inputState())
        let audio = environment.audio()
        instance.setAudio(enabled: audio.enabled, respectSilentSwitch: audio.respectSilentSwitch)
        instance.start()
        #if DEBUG
        // Game start to first frame, for the speed tests (`library.work`).
        Task {
            await environment.waitForFirstFrame(instance) { self.didLeave }
            if instance.video.frameCount > 0 { started.end() }
        }
        #endif
        if autoResume, !resumeBeforeStart {
            await environment.waitForFirstFrame(instance) { token != self.sessionToken || self.didLeave }
            guard token == sessionToken, !didLeave else { return }
            resumeStatus = await AutoResumeLoader.apply(
                core: instance,
                system: system,
                gameID: game.id,
                paths: paths,
                notBefore: importedAt,
                shouldContinue: { token == self.sessionToken && !self.didLeave }
            )
            // A newer boot owns the flag once the token moved on.
            guard token == sessionToken else { return }
            autoResumePending = false
            refreshSaveEntries()
            guard !didLeave else { return }
            if environment.isAppActive() && !menuOpen {
                instance.resume()
            }
        }
        if !environment.isAppActive() || menuOpen {
            instance.pause()
        }
        phase = .running
        #if DEBUG
        NSLog("RP_SMOKE resume %@", String(describing: resumeStatus))
        #endif
        switch resumeStatus {
        case .loaded:
            showToast("Resumed from quick save")
        case .failed:
            showToast("Auto-load failed — starting fresh")
        case .firstRun, .cancelled:
            if freshAfterImport { showToast("Started fresh with the imported save") }
        }
        if system == .psp {
            watchForRuntimeError(instance)
        }
    }

    /// PPSSPP can stop on an unrecoverable error (e.g. inside a SAVEDATA dialog) without
    /// crashing. Say so instead of leaving a silently frozen screen.
    private func watchForRuntimeError(_ instance: any EmulatorCore) {
        Task { @MainActor in
            var alerted = false
            while core === instance, !didLeave {
                await environment.sleep(.milliseconds(500))
                guard core === instance else { return }
                let errored = await instance.hadRuntimeError()
                if errored {
                    if !alerted {
                        alerted = true
                        alertMessage = "PPSSPP hit an unrecoverable error. Load a save state, or quit and reopen the game."
                        NSLog("RP_PPSSPP runtime error game=%@", game.id.uuidString)
                    }
                } else {
                    alerted = false
                }
            }
        }
    }
}
