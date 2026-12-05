// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Names shown in the pause menu's Saves dropdown.
public enum PlaySavesMenuContent {
    public static let title = "Saves"
    public static let resetTitle = "Reset"
    public static let importTitle = "Import Battery Save…"
    public static let emptyTitle = "No saves yet"
    /// The game's own save (battery or PSP SAVEDATA), which it loads by itself.
    public static let inGameTitle = "In-Game Save"

    public static func name(for entry: SaveStateStore.Entry) -> String {
        entry.slot == 0 ? "Latest Save" : "Previous Save \(entry.slot)"
    }
}

/// User intent from the pause menu's Saves dropdown.
public enum PlayLoadCommand: Equatable, Sendable {
    case quickLoad
    case loadEntry(SaveStateStore.Entry)
    case restartFromScratch
}

/// One execution path for every Load command (the pause menu is open, so the game is paused and
/// stays paused: closing the menu resumes it). Rejections always produce a status.
@MainActor
public enum PlayLoad {
    public struct Context {
        public var core: (any EmulatorCore)?
        public var saveBusy: Bool
        public var system: SystemID
        public var gameID: UUID
        public var paths: SavePaths
        public var fileManager: FileManager

        public init(
            core: (any EmulatorCore)?, saveBusy: Bool, system: SystemID, gameID: UUID,
            paths: SavePaths = SavePaths(), fileManager: FileManager = .default
        ) {
            self.core = core
            self.saveBusy = saveBusy
            self.system = system
            self.gameID = gameID
            self.paths = paths
            self.fileManager = fileManager
        }
    }

    public enum Effect: Equatable {
        case status(String)
        /// A save state was loaded: close the menu and show the line.
        case loaded(String)
        case alert(String)
        case refreshEntries
        case setBusy(Bool)
    }

    public enum StateLoad: Equatable, Sendable {
        case loaded
        case missing
        case failed(String)
        /// The load task was cancelled (session leave or a newer command). Not a corrupt file.
        case cancelled
    }

    public static let restartFailedMessage =
        "RetroPlay couldn't clear this game's save states. The current game is still running and was not restarted."
    public static let missingSaveMessage = "That save state is no longer available."

    /// `shouldAbandon` is true once the player left or a newer command superseded this one.
    public static func run(
        _ command: PlayLoadCommand,
        context: Context,
        apply: @escaping @MainActor (Effect) -> Void,
        bootFresh: @escaping @MainActor () async -> Void,
        shouldAbandon: @escaping @MainActor () -> Bool = { false }
    ) async {
        let entries = SaveStateStore.resolvedEntries(
            system: context.system, gameID: context.gameID, paths: context.paths, fileManager: context.fileManager
        )
        if let rejection = rejection(command, context: context, hasSaves: !entries.isEmpty) {
            apply(.status(rejection))
            NSLog("RP_LOAD rejected command=%@ status=%@", String(describing: command), rejection)
            return
        }
        guard let core = context.core, !shouldAbandon() else { return }
        NSLog("RP_LOAD accepted command=%@", String(describing: command))
        apply(.setBusy(true))
        defer { apply(.setBusy(false)) }

        let entry: SaveStateStore.Entry
        switch command {
        case .restartFromScratch:
            let ready = restart(core: core, context: context)
            guard !shouldAbandon() else { return }
            guard ready else {
                apply(.status("Restart failed"))
                apply(.alert(restartFailedMessage))
                return
            }
            apply(.status("Resetting…"))
            apply(.refreshEntries)
            await bootFresh()
            return
        case .quickLoad:
            entry = entries[0]
        case .loadEntry(let chosen):
            entry = chosen
        }

        let result = await loadState(core: core, url: entry.url, resumeAfterLoad: false, fileManager: context.fileManager)
        guard !shouldAbandon() else { return }
        switch result {
        case .loaded:
            apply(.loaded(entry.slot == 0 ? "Quick load OK" : "Loaded previous save \(entry.slot)"))
        case .missing, .failed:
            apply(.status("Save load failed"))
            // Keep the file: a load can fail for reasons other than corruption (low
            // memory, a core hiccup), and the save may still be the player's only copy.
            if case .failed(let message) = result { apply(.alert(message)) } else { apply(.alert(missingSaveMessage)) }
            apply(.refreshEntries)
        case .cancelled:
            NSLog("RP_LOAD cancelled command=%@", String(describing: command))
        }
    }

    static func rejection(_ command: PlayLoadCommand, context: Context, hasSaves: Bool) -> String? {
        if context.saveBusy { return "Wait for save/load to finish" }
        guard let core = context.core else { return "Game is not running" }
        if command == .restartFromScratch { return nil }
        guard core.supportsSaveState else { return "Save states not available" }
        return command == .quickLoad && !hasSaves ? "No save state yet" : nil
    }

    /// Pauses, deletes every save state and stops the core, so the caller boots fresh. On a failed
    /// cleanup the core stays paused: the pause menu is still open, and closing it resumes the game.
    static func restart(core: any EmulatorCore, context: Context) -> Bool {
        // Pause before touching on-disk states so the emu loop cannot race quick-save I/O.
        core.pause()
        do {
            try SaveStateStore.removeAllSaves(
                system: context.system, gameID: context.gameID, paths: context.paths, fileManager: context.fileManager
            )
            core.stop()
            return true
        } catch {
            NSLog(
                "RP_RESTART save cleanup failed system=%@ game=%@ error=%@",
                context.system.rawValue, context.gameID.uuidString, String(describing: error)
            )
            return false
        }
    }

    /// Loads a state without throwing or leaving a running game paused after a failure.
    public static func loadState(
        core: any EmulatorCore, url: URL, resumeAfterLoad: Bool, fileManager: FileManager = .default
    ) async -> StateLoad {
        guard fileManager.fileExists(atPath: url.path) else { return .missing }
        core.pause()
        do {
            try await core.loadState(from: url)
            if resumeAfterLoad { core.resume() }
            return .loaded
        } catch {
            if error is CancellationError || Task.isCancelled { return .cancelled }
            if resumeAfterLoad { core.resume() }
            NSLog("RP_LOAD_STATE failed path=%@ error=%@", url.path, String(describing: error))
            return .failed(error.localizedDescription)
        }
    }

    /// Waits (up to 2 s) for an in-flight quick-save/load to finish; false if it didn't, or the
    /// wait was cancelled. A battery-save reload and the auto-save on leaving must not race one.
    public static func waitForSaveIdle(
        isSaveBusy: @escaping @MainActor () -> Bool,
        sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
    ) async -> Bool {
        for _ in 0..<40 where isSaveBusy() {
            do { try await sleep(50_000_000) } catch { return false }
        }
        return !isSaveBusy()
    }

    public static let saveIdleTimeoutNotice =
        "Import saved, but reload timed out while a save was in progress. Stop and relaunch the game to apply it."
}

/// Runs one Load command at a time on a task it owns: not a child of the caller, so a SwiftUI menu
/// dismissal or view update can't cancel an accepted load. A newer `submit` or `cancel()` (leaving
/// the game) supersedes it: `stillCurrent` turns false and the task is cancelled.
@MainActor
public final class PlayLoadQueue {
    private var generation = 0
    private var inFlight: Task<Void, Never>?

    public init() {}

    public func submit(_ work: @escaping @MainActor (_ stillCurrent: @escaping @MainActor () -> Bool) async -> Void) {
        cancel()
        let ticket = generation
        inFlight = Task { @MainActor in
            await work { ticket == self.generation }
        }
    }

    public func cancel() {
        generation += 1
        inFlight?.cancel()
        inFlight = nil
    }
}
