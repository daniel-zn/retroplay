// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Sandbox save-state paths. Never ship states or ROMs in git.
public enum SaveStateStore: Sendable {
    public static let maximumSaveCount = 5

    public struct Entry: Identifiable, Equatable, Sendable {
        /// Zero is the current quick save; higher slots are progressively older.
        public let slot: Int
        public let url: URL
        public let modifiedAt: Date?

        /// The file, not the slot: a pending save and slot 0 can both be listed as slot 0.
        public var id: URL { url }

        public init(slot: Int, url: URL, modifiedAt: Date?) {
            self.slot = slot
            self.url = url
            self.modifiedAt = modifiedAt
        }
    }

    /// `Documents/States/<system>/<gameUUID>/quick.state`
    public static func quickSaveDirectory(
        system: SystemID,
        gameID: UUID,
        paths: SavePaths = SavePaths()
    ) -> URL {
        paths.statesDirectory
            .appendingPathComponent(system.rawValue, isDirectory: true)
            .appendingPathComponent(gameID.uuidString, isDirectory: true)
    }

    public static func quickSaveURL(
        system: SystemID,
        gameID: UUID,
        paths: SavePaths = SavePaths(),
        fileManager: FileManager = .default,
        createDirectory: Bool = true
    ) throws -> URL {
        let dir = quickSaveDirectory(system: system, gameID: gameID, paths: paths)
        if createDirectory {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return saveURL(slot: 0, directory: dir)
    }

    /// The core writes here, in place, so this file may be partial and is never loaded.
    /// Only a finished write is renamed to `quick.pending.state` (`commitStagedQuickSave`), so a
    /// pending file is always complete. A pending file left by a crash is promoted here first.
    /// Crash-point model: `Scripts/invariants/save_state_rotation.py` (docs/invariants.md S1).
    public static func stagingSaveURL(
        system: SystemID,
        gameID: UUID,
        paths: SavePaths = SavePaths(),
        fileManager: FileManager = .default
    ) throws -> URL {
        let dir = quickSaveDirectory(system: system, gameID: gameID, paths: paths)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: pendingSaveURL(directory: dir).path) {
            try rotateInPending(directory: dir, fileManager: fileManager)
        }
        let url = writingSaveURL(directory: dir)
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
        return url
    }

    /// Promotes a completed staged save and keeps the current save plus four older saves.
    public static func commitStagedQuickSave(
        _ stagedURL: URL,
        system: SystemID,
        gameID: UUID,
        paths: SavePaths = SavePaths(),
        fileManager: FileManager = .default
    ) throws {
        guard fileManager.fileExists(atPath: stagedURL.path) else {
            throw CocoaError(.fileNoSuchFile)
        }

        let dir = quickSaveDirectory(system: system, gameID: gameID, paths: paths)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        // `stagingSaveURL` already promoted any earlier pending file, so this cannot replace one.
        try fileManager.moveItem(at: stagedURL, to: pendingSaveURL(directory: dir))
        try rotateInPending(directory: dir, fileManager: fileManager)
    }

    /// Shifts slots down into the first empty slot (or drops slot 4 when all slots are full) and
    /// renames the pending file to slot 0. Starting at the first empty slot makes recovery from a
    /// crash mid-rotation resume where it left off instead of shifting older slots a second time.
    private static func rotateInPending(directory dir: URL, fileManager: FileManager) throws {
        let startSlot = (0..<maximumSaveCount).first { slot in
            !fileManager.fileExists(atPath: saveURL(slot: slot, directory: dir).path)
        } ?? (maximumSaveCount - 1)
        if startSlot > 0 {
            for destinationSlot in stride(from: startSlot, through: 1, by: -1) {
                let source = saveURL(slot: destinationSlot - 1, directory: dir)
                let destination = saveURL(slot: destinationSlot, directory: dir)
                if fileManager.fileExists(atPath: destination.path) {
                    try fileManager.removeItem(at: destination)
                }
                if fileManager.fileExists(atPath: source.path) {
                    try fileManager.moveItem(at: source, to: destination)
                }
            }
        }
        try fileManager.moveItem(at: pendingSaveURL(directory: dir), to: saveURL(slot: 0, directory: dir))
    }

    /// Existing saves in deterministic newest-to-oldest slot order. Missing slots are skipped.
    public static func entries(
        system: SystemID,
        gameID: UUID,
        paths: SavePaths = SavePaths(),
        fileManager: FileManager = .default
    ) -> [Entry] {
        let dir = quickSaveDirectory(system: system, gameID: gameID, paths: paths)
        return (0..<maximumSaveCount).compactMap { slot in
            entryIfPresent(slot: slot, directory: dir, fileManager: fileManager)
        }
    }

    /// A `quick.pending.state` left by an interrupted commit (always complete, and newer than
    /// every slot), then the committed slots. Slot 0 stays listed after it as a fallback.
    public static func resolvedEntries(
        system: SystemID,
        gameID: UUID,
        paths: SavePaths = SavePaths(),
        fileManager: FileManager = .default
    ) -> [Entry] {
        let dir = quickSaveDirectory(system: system, gameID: gameID, paths: paths)
        let committed = entries(system: system, gameID: gameID, paths: paths, fileManager: fileManager)
        guard let pending = pendingEntry(directory: dir, fileManager: fileManager) else {
            return committed
        }
        return [pending] + committed
    }

    /// Newest available quick-save entry (pending when present, then slot 0, then older slots).
    public static func newestEntry(
        system: SystemID,
        gameID: UUID,
        paths: SavePaths = SavePaths(),
        fileManager: FileManager = .default
    ) -> Entry? {
        let dir = quickSaveDirectory(system: system, gameID: gameID, paths: paths)
        if let pending = pendingEntry(directory: dir, fileManager: fileManager) {
            return pending
        }
        for slot in 0..<maximumSaveCount {
            if let entry = entryIfPresent(slot: slot, directory: dir, fileManager: fileManager) {
                return entry
            }
        }
        return nil
    }

    /// Modification date of the newest save state for each game in `games` that has one.
    /// Lists only the state folders that exist under `States/<system>/` rather than probing
    /// every slot of every library game (which did 6 `stat` calls per game across 2,000 games).
    public static func newestDates(
        for games: [LibraryGame],
        paths: SavePaths = SavePaths(),
        fileManager: FileManager = .default
    ) -> [UUID: Date] {
        guard !games.isEmpty else { return [:] }
        var systemsByID: [UUID: SystemID] = Dictionary(minimumCapacity: games.count)
        var systems = Set<SystemID>()
        for game in games {
            systemsByID[game.id] = game.systemID
            systems.insert(game.systemID)
        }
        var result: [UUID: Date] = [:]
        for system in systems {
            let systemDir = paths.statesDirectory.appendingPathComponent(system.rawValue, isDirectory: true)
            guard let names = try? fileManager.contentsOfDirectory(atPath: systemDir.path) else {
                continue
            }
            for name in names {
                guard let id = UUID(uuidString: name), systemsByID[id] == system else { continue }
                if let date = newestEntry(system: system, gameID: id, paths: paths, fileManager: fileManager)?.modifiedAt {
                    result[id] = date
                }
            }
        }
        return result
    }

    public static func removeAllSaves(
        system: SystemID,
        gameID: UUID,
        paths: SavePaths = SavePaths(),
        fileManager: FileManager = .default
    ) throws {
        let dir = quickSaveDirectory(system: system, gameID: gameID, paths: paths)
        guard fileManager.fileExists(atPath: dir.path) else { return }
        try fileManager.removeItem(at: dir)
    }

    /// Drops the core's in-progress file after a failed quick-save. A complete
    /// `quick.pending.state` is kept: it is promoted on the next save.
    public static func discardPendingQuickSave(
        system: SystemID,
        gameID: UUID,
        paths: SavePaths = SavePaths(),
        fileManager: FileManager = .default
    ) {
        let dir = quickSaveDirectory(system: system, gameID: gameID, paths: paths)
        try? fileManager.removeItem(at: writingSaveURL(directory: dir))
    }

    private static func saveURL(slot: Int, directory: URL) -> URL {
        precondition((0..<maximumSaveCount).contains(slot))
        let filename = slot == 0 ? "quick.state" : "quick-\(slot).state"
        return directory.appendingPathComponent(filename, isDirectory: false)
    }

    private static func pendingSaveURL(directory: URL) -> URL {
        directory.appendingPathComponent("quick.pending.state", isDirectory: false)
    }

    private static func writingSaveURL(directory: URL) -> URL {
        directory.appendingPathComponent("quick.writing.state", isDirectory: false)
    }

    private static func entryIfPresent(
        slot: Int,
        directory: URL,
        fileManager: FileManager
    ) -> Entry? {
        let url = saveURL(slot: slot, directory: directory)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else { return nil }
        let modifiedAt = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        return Entry(slot: slot, url: url, modifiedAt: modifiedAt)
    }

    private static func pendingEntry(
        directory: URL,
        fileManager: FileManager
    ) -> Entry? {
        let pendingURL = pendingSaveURL(directory: directory)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: pendingURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else { return nil }
        let modifiedAt = try? pendingURL.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        return Entry(slot: 0, url: pendingURL, modifiedAt: modifiedAt)
    }
}
