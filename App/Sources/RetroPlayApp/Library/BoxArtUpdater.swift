// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import RetroPlayCore

/// Fills in box art for library games from the libretro thumbnail server, one pass at a time.
/// Each game is looked up once (found or not) and again only after `BoxArtIndexCache.maxAge`,
/// so a library without matches doesn't go back to the network on every launch.
@MainActor
final class BoxArtUpdater {
    /// Settings → Library → Download Box Art.
    nonisolated static let enabledKey = "retroplay.downloadBoxArt"

    private let paths: SavePaths
    private let downloader: BoxArtDownloader
    private var running = false
    /// The newest game list; a call while a pass runs only updates it and asks for one more pass.
    private var latest: [LibraryGame] = []
    private var again = false

    init(paths: SavePaths = SavePaths(), downloader: BoxArtDownloader = BoxArtDownloader()) {
        self.paths = paths
        self.downloader = downloader
    }

    nonisolated static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// Looks up every game that has no box art yet. `changed` runs for each cover written.
    func update(_ games: [LibraryGame], changed: @escaping (UUID) -> Void) async {
        guard Self.isEnabled else { return }
        latest = games
        guard !running else {
            again = true
            return
        }
        running = true
        defer { running = false }
        repeat {
            again = false
            await pass(latest, changed: changed)
        } while again && Self.isEnabled
    }

    /// Settings turned box art back on: try every game again.
    func forgetLookups() {
        BoxArtIndexCache(paths: paths).forgetLookups()
    }

    /// Every file this reads (a cover marker per game, the cached lists) and every cover it
    /// writes is handled off the main thread; only `changed` runs on it.
    private func pass(_ games: [LibraryGame], changed: @escaping (UUID) -> Void) async {
        let paths = paths
        let pending = await Task.detached(priority: .utility) { Self.pending(games, paths: paths) }.value
        for (system, systemGames) in Dictionary(grouping: pending, by: \.systemID) {
            guard Self.isEnabled, let names = await names(for: system) else { continue }
            let serials = systemGames.contains { $0.pspProductID != nil } ? await serials(for: system) : [:]
            // Matching reads the whole folder list: off the main thread, the list grouped once.
            let matches = await Task.detached(priority: .utility) {
                Self.match(systemGames, names: names, serials: serials)
            }.value
            var done: [UUID] = []
            var downloads: [(id: UUID, name: String)] = []
            for (game, match) in zip(systemGames, matches) {
                if let match { downloads.append((game.id, match)) } else { done.append(game.id) }
            }
            done += await downloader.installBoxArt(
                downloads, system: system, paths: paths, keepGoing: { Self.isEnabled }, installed: changed
            )
            let finished = done
            await Task.detached(priority: .utility) { BoxArtIndexCache(paths: paths).markLookedUp(finished) }.value
        }
    }

    /// Games without box art or the player's own picture, not looked up within `maxAge`.
    nonisolated private static func pending(_ games: [LibraryGame], paths: SavePaths) -> [LibraryGame] {
        let covers = CoverArtStore(paths: paths)
        let now = Date()
        let lookedUp = BoxArtIndexCache(paths: paths).lookedUp()
        return games.filter { game in
            ![.boxArt, .custom].contains(covers.origin(forGameID: game.id))
                && (lookedUp[game.id].map { now.timeIntervalSince($0) > BoxArtIndexCache.maxAge } ?? true)
        }
    }

    nonisolated private static func match(_ games: [LibraryGame], names: [String],
                                          serials: [String: [String]]) -> [String?] {
        let index = BoxArt.Index(names)
        return games.map { game in
            let fileName = (game.relativePath as NSString).lastPathComponent
            // The disc's own code names the exact release, whatever the file is called.
            return game.pspProductID.flatMap { BoxArt.match(serial: $0, serials: serials, in: index) }
                ?? BoxArt.bestMatch(title: game.displayName, fileName: fileName, in: index)
        }
    }

    private func serials(for system: SystemID) async -> [String: [String]] {
        let paths = paths
        if let cached = await Task.detached(priority: .utility, operation: {
            BoxArtIndexCache(paths: paths).serials(for: system)
        }).value { return cached }
        guard let serials = try? await downloader.serials(for: system), !serials.isEmpty else { return [:] }
        await Task.detached(priority: .utility) { BoxArtIndexCache(paths: paths).store(serials: serials, for: system) }.value
        return serials
    }

    /// The system's box art list: thousands of names, so read and written off the main thread.
    private func names(for system: SystemID) async -> [String]? {
        let paths = paths
        if let cached = await Task.detached(priority: .utility, operation: {
            BoxArtIndexCache(paths: paths).names(for: system)
        }).value { return cached }
        guard let names = try? await downloader.index(for: system), !names.isEmpty else { return nil }
        await Task.detached(priority: .utility) { BoxArtIndexCache(paths: paths).store(names, for: system) }.value
        return names
    }
}
