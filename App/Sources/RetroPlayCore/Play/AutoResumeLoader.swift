// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Re-entering Play for a game resumes from its newest loadable save state (written on leaving).
///
/// A missing quick save is a normal first-run path, never an error. A load failure must
/// never trap navigation or crash — it only prevents resume, and play continues fresh.
public enum AutoResumeLoader: Sendable {
    public enum Status: Equatable, Sendable {
        case loaded
        case firstRun
        case failed
        /// Session was superseded (user left Play) before load could run — not a corrupt save.
        case cancelled
    }

    /// Tries each save state, newest first, and leaves the core paused (the caller resumes it).
    /// `notBefore`: saves were imported then (FreshBoot); older states hold the old save.
    @MainActor
    public static func apply(
        core: any EmulatorCore,
        system: SystemID,
        gameID: UUID,
        paths: SavePaths = SavePaths(),
        fileManager: FileManager = .default,
        notBefore: Date? = nil,
        shouldContinue: @escaping @MainActor () -> Bool = { true }
    ) async -> Status {
        let entries = SaveStateStore.resolvedEntries(
            system: system, gameID: gameID, paths: paths, fileManager: fileManager
        ).filter { entry in
            notBefore.map { (entry.modifiedAt ?? .distantPast) > $0 } ?? true
        }
        guard !entries.isEmpty, core.supportsSaveState else { return .firstRun }

        core.pause()
        for entry in entries {
            guard shouldContinue() else { return .cancelled }
            switch await PlayLoad.loadState(core: core, url: entry.url, resumeAfterLoad: false, fileManager: fileManager) {
            case .loaded:
                return .loaded
            case .missing:
                continue
            case .cancelled:
                return .cancelled
            case .failed:
                // Keep the file: a failure can be temporary or come from a core update, and
                // the slot rotates out as new saves are written. Try the next one.
                NSLog(
                    "RP_AUTORESUME skipped unloadable save system=%@ game=%@ path=%@",
                    system.rawValue, gameID.uuidString, entry.url.path
                )
            }
        }
        NSLog("RP_AUTORESUME load failed system=%@ game=%@", system.rawValue, gameID.uuidString)
        return .failed
    }
}
