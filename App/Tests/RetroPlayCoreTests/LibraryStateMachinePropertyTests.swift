// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// The library as a state machine: random runs of imports (clashing names in any case, copies
/// of games already in, PS1 discs with or without their tracks, unsupported and unplayable
/// files, picks straight from Games/), two imports at once, cancels, deletes, playing (battery
/// and quick saves), files added or removed in Files followed by a scan, relaunches over a
/// half-copied import, and a library.json row from a newer build, all on the real
/// `LibraryStore` in a temporary Documents folder. After every step it is checked against what
/// the player sees.
///
/// Bugs it pins: a bad file cancelling its batch, the same game added twice from one pick or two
/// overlapping picks, picks inside Games/ copied next to themselves (0e72422); partial copies
/// left behind or shown (68e6f64, d87edb8); base names reused so games share saves (5c66579);
/// delete removing another game's files or failing on a file already gone (5c66579, F3, D3); a
/// tap's check marking the wrong games missing (8fd5c59); kept saves (2d3edcf); one unreadable
/// row emptying the library (P1); a PS1 disc in a numbered folder sharing its base name with
/// another game (F11).
@MainActor
final class LibraryStateMachinePropertyTests: XCTestCase {
    /// Any run of imports, cancels, deletes, play, Files changes and relaunches keeps: unique
    /// IDs, paths and base names; every row saved; no partial copy; every pick accounted for
    /// once, added exactly when no copy of it is in the library; a deleted game's files and saves
    /// gone and everyone else's intact; a new game starting without a save; the missing marks
    /// true; and every visible file in Games/ belonging to a game.
    func testLibraryKeepsItsInvariantsOverAnyRunOfActions() async throws {
        try await forAllAsync(count: 60) { g in
            let world = try LibraryWorld()
            defer { world.tearDown() }
            for _ in 0..<g.int(6...24) {
                try await world.step(&g)
                if world.failed { return }
            }
        }
    }
}

@MainActor
private final class LibraryWorld {
    let root: URL
    let picks: URL
    var store: LibraryStore
    /// Model: rows from a newer build appended to library.json (kept as written, P1).
    var foreignRows = 0
    /// Model: what "playing" wrote for each game: its battery save and a quick save.
    var played: [UUID: (battery: URL, quick: URL)] = [:]
    var log: [String] = []
    var failed = false
    private var pickCount = 0

    static let titles = ["Crash", "crash", "Mario", "Zelda (USA)", "Crash-1"]
    static let cartridgeExtensions = ["gba", "nds", "nes", "sfc"]

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rp-library-machine-\(UUID().uuidString)", isDirectory: true)
        picks = root.appendingPathComponent("Picks", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: picks, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        store = LibraryStore(documentsDirectoryURL: documents)
    }

    func tearDown() { try? FileManager.default.removeItem(at: root) }

    var documents: URL { root.appendingPathComponent("Documents", isDirectory: true) }
    var paths: SavePaths { SavePaths(documentsURL: documents) }
    var games: URL { store.gamesDirectoryURL }

    func step(_ g: inout PropertyGenerator) async throws {
        switch g.int(0..<100) {
        case 0..<30: try await importBatches(&g, count: 1, cancel: false)
        case 30..<38: try await importBatches(&g, count: 2, cancel: false)
        case 38..<46: try await importBatches(&g, count: 1, cancel: true)
        case 46..<54: try await importFromGamesFolder(&g)
        case 54..<64: try remove(&g)
        case 64..<72: try play(&g)
        case 72..<78: try await dropIntoGames(&g)
        case 78..<84: try await removeInFiles(&g)
        case 84..<88: tapCheck(&g)
        case 88..<95: try await relaunch(&g)
        default: try await addForeignRowAndRelaunch()
        }
        check()
    }

    // MARK: Picked files

    /// A picked file of its own (in its own folder, as the picker hands them out).
    struct Pick {
        enum Kind { case cartridge(Int), disc(Int, withTrack: Bool), loneTrack, unsupported }
        let url: URL
        let kind: Kind
        /// The disc's track file, picked with its sheet.
        var track: URL?
    }

    /// Distinct cartridge IDs share sizes so same-name/same-size different-byte ROMs exercise
    /// content-based duplicate detection (invariant F12).
    static func cartridge(_ id: Int) -> Data {
        let size = id < 3 ? 256 : 512
        return Data((0..<size).map { UInt8(truncatingIfNeeded: ($0 &* (id + 3)) ^ (id * 37)) })
    }

    static func trackName(_ title: String) -> String { "\(title) (Track 1).bin" }

    static func cueSheet(_ title: String, version: Int) -> Data {
        Data("FILE \"\(trackName(title))\" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\nREM \(String(repeating: "v", count: version * 13))\n".utf8)
    }

    func newFolder() throws -> URL {
        pickCount += 1
        let folder = picks.appendingPathComponent("pick-\(pickCount)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func makePick(_ g: inout PropertyGenerator) throws -> Pick {
        let folder = try newFolder()
        let title = g.pick(Self.titles)
        switch g.int(0..<100) {
        case 0..<62:
            let id = g.int(0...5)
            let url = folder.appendingPathComponent("\(title).\(g.pick(Self.cartridgeExtensions))")
            try Self.cartridge(id).write(to: url)
            return Pick(url: url, kind: .cartridge(id))
        case 62..<86:
            let version = g.int(0...2)
            let withTrack = g.bool(0.85)
            let url = folder.appendingPathComponent("\(title).cue")
            try Self.cueSheet(title, version: version).write(to: url)
            var pick = Pick(url: url, kind: .disc(version, withTrack: withTrack))
            if withTrack {
                let track = folder.appendingPathComponent(Self.trackName(title))
                try Data(repeating: 7, count: 300 + version).write(to: track)
                pick.track = track
            }
            return pick
        case 86..<93:
            // A .bin that is neither a Genesis game nor a PS1 disc: copied, then refused.
            let url = folder.appendingPathComponent("\(title).bin")
            try Data(repeating: 1, count: 400).write(to: url)
            return Pick(url: url, kind: .loneTrack)
        default:
            let url = folder.appendingPathComponent("\(title).txt")
            try Data("notes".utf8).write(to: url)
            return Pick(url: url, kind: .unsupported)
        }
    }

    // MARK: Actions

    /// One import, or two started together; with `cancel`, the player cancels some of the
    /// copies as soon as they are listed (each copy may already have finished).
    func importBatches(_ g: inout PropertyGenerator, count: Int, cancel: Bool) async throws {
        var batches: [[Pick]] = []
        for _ in 0..<count {
            var batch: [Pick] = []
            for _ in 0..<g.int(1...4) {
                let pick = try makePick(&g)
                // One pick never holds two discs whose tracks share a name: the picker hands
                // out one folder's files, which can't hold two files of one name.
                if pick.track != nil, batch.contains(where: { $0.track?.lastPathComponent == pick.track?.lastPathComponent }) {
                    continue
                }
                batch.append(pick)
            }
            batches.append(batch)
        }
        let cancelChance = cancel ? g.double(0.3...1) : 0
        log.append("import \(batches.map { $0.map(\.url.lastPathComponent) })\(cancel ? " cancelling" : "")")

        var contentsBefore = libraryContents()
        let store = self.store
        let tasks = batches.map { batch in
            Task { @MainActor in
                try await store.importInBackground(from: batch.flatMap { [$0.url] + ($0.track.map { [$0] } ?? []) })
            }
        }
        var cancelled = Set<String>()
        if cancel {
            for _ in 0..<500 where store.imports.items.filter(\.isRunning).isEmpty { await Task.yield() }
            for item in store.imports.items where item.isRunning && g.double(0...1) < cancelChance {
                store.imports.cancel(item.id)
                cancelled.insert(item.name)
            }
        }
        var summaries: [LibraryImportSummary] = []
        for task in tasks {
            do {
                summaries.append(try await task.value)
            } catch {
                expect(false, "an import threw: \(error)")
                return
            }
        }
        expect(store.importsInProgress == 0, "imports still counted in progress: \(store.importsInProgress)")
        expect(!store.imports.isRunning, "an import still shows as running")

        // Concurrent batches read cue sheets off-main before entering the serial queue, so
        // either batch may enter first; linearizability requires one serial order to match.
        let pairs = Array(zip(batches, summaries))
        let orderedPairs: [([Pick], LibraryImportSummary)]
        if pairs.count == 2 && cancelled.isEmpty && !matchesSerialOrder(pairs, contentsBefore: contentsBefore)
            && matchesSerialOrder([pairs[1], pairs[0]], contentsBefore: contentsBefore) {
            orderedPairs = [pairs[1], pairs[0]]
        } else {
            orderedPairs = pairs
        }
        for (batch, summary) in orderedPairs {
            checkSummary(summary, of: batch, contentsBefore: contentsBefore, cancelled: cancelled)
            for game in summary.added {
                contentsBefore.insert(fileContents(game) ?? Data())
                expect(!FileManager.default.fileExists(atPath: paths.batterySaveURL(for: game).path),
                       "new game \(game.relativePath) starts with another game's save")
            }
        }
    }

    private func matchesSerialOrder(_ pairs: [([Pick], LibraryImportSummary)], contentsBefore: Set<Data>) -> Bool {
        var seen = contentsBefore
        for (batch, summary) in pairs {
            var outcomes: [String: [String]] = [:]
            for game in summary.added {
                let name = batch.first { fileContents(game) == (try? Data(contentsOf: $0.url)) }?.url.lastPathComponent ?? "?"
                outcomes[name, default: []].append("added")
            }
            for name in summary.duplicates { outcomes[name, default: []].append("duplicate") }
            for name in summary.unsupported { outcomes[name, default: []].append("unsupported") }
            for failure in summary.failed { outcomes[failure.fileName, default: []].append("failed") }
            for name in summary.cancelled { outcomes[name, default: []].append("cancelled") }

            var expected: [String: [String]] = [:]
            for pick in batch {
                let name = pick.url.lastPathComponent
                let data = (try? Data(contentsOf: pick.url)) ?? Data()
                let outcome: String
                switch pick.kind {
                case .unsupported: outcome = "unsupported"
                case .loneTrack: outcome = seen.contains(data) ? "duplicate" : "failed"
                case .cartridge: outcome = seen.contains(data) ? "duplicate" : "added"
                case .disc(_, let withTrack): outcome = seen.contains(data) ? "duplicate" : (withTrack ? "added" : "failed")
                }
                if outcome == "added" { seen.insert(data) }
                expected[name, default: []].append(outcome)
            }
            for (name, names) in expected where (outcomes[name] ?? []).sorted() != names.sorted() {
                return false
            }
        }
        return true
    }

    /// Every pick ends up once: added, a duplicate, unsupported, failed or cancelled. A game is
    /// added exactly when no copy of it was in the library or earlier in the pick (5c66579,
    /// 0e72422), unless its copy was cancelled.
    func checkSummary(_ summary: LibraryImportSummary, of batch: [Pick], contentsBefore: Set<Data>, cancelled: Set<String>) {
        let addedContents = summary.added.map { fileContents($0) ?? Data() }
        expect(Set(addedContents).count == addedContents.count && contentsBefore.isDisjoint(with: addedContents),
               "a game already in the library (or picked twice) was added again: \(summary.added.map(\.relativePath))")
        let accounted = summary.added.count + summary.duplicates.count + summary.unsupported.count
            + summary.failed.count + summary.cancelled.count
        expect(accounted == batch.count, "\(batch.count) picks but \(accounted) outcomes: \(summary)")
        expect(Set(summary.cancelled).isSubset(of: cancelled), "a pick nobody cancelled was cancelled: \(summary.cancelled)")
        let unsupported = batch.filter { if case .unsupported = $0.kind { true } else { false } }
        expect(summary.unsupported.sorted() == unsupported.map(\.url.lastPathComponent).sorted(), "unsupported: \(summary.unsupported)")
        guard cancelled.isEmpty else { return }

        // Without cancels, each pick's outcome follows from the library and the picks before it.
        // The first pick with a game's contents is the one added.
        var outcomes: [String: [String]] = [:]
        for game in summary.added {
            let name = batch.first { fileContents(game) == (try? Data(contentsOf: $0.url)) }?.url.lastPathComponent ?? "?"
            outcomes[name, default: []].append("added")
        }
        for name in summary.duplicates { outcomes[name, default: []].append("duplicate") }
        for name in summary.unsupported { outcomes[name, default: []].append("unsupported") }
        for failure in summary.failed { outcomes[failure.fileName, default: []].append("failed") }
        for name in summary.cancelled { outcomes[name, default: []].append("cancelled") }

        var seen = contentsBefore
        var expected: [String: [String]] = [:]
        for pick in batch {
            let name = pick.url.lastPathComponent
            let data = (try? Data(contentsOf: pick.url)) ?? Data()
            var outcome: String
            switch pick.kind {
            case .unsupported: outcome = "unsupported"
            case .loneTrack: outcome = seen.contains(data) ? "duplicate" : "failed"
            case .cartridge: outcome = seen.contains(data) ? "duplicate" : "added"
            case .disc(_, let withTrack): outcome = seen.contains(data) ? "duplicate" : (withTrack ? "added" : "failed")
            }
            if outcome == "added" { seen.insert(data) }
            expected[name, default: []].append(outcome)
        }
        for (name, names) in expected {
            expect((outcomes[name] ?? []).sorted() == names.sorted(), "pick \(name): got \(outcomes[name] ?? []), expected \(names)")
        }
        expect(Set(outcomes.keys).isSubset(of: Set(expected.keys)), "summary names a file not picked: \(outcomes.keys.sorted())")
        for game in summary.added {
            expect(store.games.contains { $0.id == game.id }, "added \(game.relativePath) has no row")
            if game.relativePath.hasSuffix(".cue") {
                let tracks = CueSheet.referencedFiles(at: store.absoluteURL(for: game))
                let folder = store.absoluteURL(for: game).deletingLastPathComponent()
                expect(tracks.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) },
                       "disc \(game.relativePath) came in without its track")
            }
        }
    }

    /// Picks that already are files in Games/ (Files → RetroPlay → Games) are never copied.
    func importFromGamesFolder(_ g: inout PropertyGenerator) async throws {
        let topLevel = store.games.filter { !$0.relativePath.contains("/") && fileExists($0) }
        guard !topLevel.isEmpty else { return try await importBatches(&g, count: 1, cancel: false) }
        let subset = g.subset(topLevel)
        let picked = subset.isEmpty ? [g.pick(topLevel)] : subset
        log.append("import from Games \(picked.map(\.relativePath))")
        let before = store.games
        let summary = try await store.importInBackground(from: picked.map { store.absoluteURL(for: $0) })
        expect(summary.added.isEmpty && Set(summary.duplicates) == Set(picked.map(\.relativePath)),
               "picks from Games/ were not skipped: \(summary)")
        expect(store.games.map(\.id) == before.map(\.id), "picking from Games/ changed the library")
    }

    func remove(_ g: inout PropertyGenerator) throws {
        guard !store.games.isEmpty else { return }
        let game = g.pick(store.games)
        log.append("delete \(game.relativePath)")
        let others = store.games.filter { $0.id != game.id }
        let othersBefore = Dictionary(uniqueKeysWithValues: others.map { ($0.id, ownedFiles($0)) })
        do {
            try store.remove(game)
        } catch {
            expect(false, "delete \(game.relativePath) failed: \(error)")
        }
        expect(!store.games.contains { $0.id == game.id }, "deleted row still listed")
        expect(!fileExists(game), "deleted game's file \(game.relativePath) is still there")
        if game.relativePath.contains("/") {
            let folder = store.absoluteURL(for: game).deletingLastPathComponent()
            expect(!FileManager.default.fileExists(atPath: folder.path), "deleted disc's folder is still there")
        }
        if let saves = played.removeValue(forKey: game.id) {
            expect(!FileManager.default.fileExists(atPath: saves.battery.path),
                   "deleted game's battery save \(saves.battery.lastPathComponent) is still there")
            expect(!FileManager.default.fileExists(atPath: saves.quick.path), "deleted game's quick save is still there")
        }
        for other in others {
            expect(ownedFiles(other) == othersBefore[other.id], "deleting \(game.relativePath) changed \(other.relativePath)'s files")
        }
    }

    /// Playing writes the game's battery save and a quick save.
    func play(_ g: inout PropertyGenerator) throws {
        guard let game = store.games.filter({ fileExists($0) }).randomElement(using: &g) else { return }
        log.append("play \(game.relativePath)")
        let battery = paths.batterySaveURL(for: game)
        try FileManager.default.createDirectory(at: battery.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("battery-\(game.id)".utf8).write(to: battery)
        let quick = SaveStateStore.quickSaveDirectory(system: game.systemID, gameID: game.id, paths: paths)
        try FileManager.default.createDirectory(at: quick, withIntermediateDirectories: true)
        try Data("quick-\(game.id)".utf8).write(to: quick.appendingPathComponent("quick.state"))
        played[game.id] = (battery, quick)
    }

    /// The player copies a game (cartridge or `.cue` disc folder) into Games/ in Files; the next
    /// scan gives it a row (invariant F7).
    func dropIntoGames(_ g: inout PropertyGenerator) async throws {
        if g.bool(0.35) {
            let title = g.pick(Self.titles)
            let folderURL = games.appendingPathComponent(title, isDirectory: true)
            guard !FileManager.default.fileExists(atPath: folderURL.path) else { return }
            guard !store.games.contains(where: { $0.relativePath.lowercased().hasPrefix("\(title.lowercased())/") }) else { return }
            let version = g.int(0...2)
            let cueData = Self.cueSheet(title, version: version)
            try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
            try cueData.write(to: folderURL.appendingPathComponent("\(title).cue"))
            try Data(repeating: 9, count: 300 + version).write(to: folderURL.appendingPathComponent(Self.trackName(title)))
            log.append("Files: add disc folder \(title)/")
            let before = store.games.count
            await store.reconcileWithGamesFolder()
            expect(store.games.count == before + 1, "a disc folder added in Files got \(store.games.count - before) rows")
            expect(store.games.contains { fileContents($0) == cueData && fileExists($0) }, "a disc folder added in Files has no row")
            checkMissingMarks()
            return
        }
        let name = "\(g.pick(Self.titles)).\(g.pick(Self.cartridgeExtensions))"
        let url = games.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        let data = Self.cartridge(g.int(0...5))
        try data.write(to: url)
        log.append("Files: add \(name)")
        let before = store.games.count
        // A file put back where a missing game's file was is that game again.
        let returning = store.games.contains { $0.relativePath.lowercased() == name.lowercased() }
        await store.reconcileWithGamesFolder()
        expect(store.games.count == before + (returning ? 0 : 1), "a game added in Files got \(store.games.count - before) rows")
        expect(store.games.contains { fileContents($0) == data && fileExists($0) }, "a game added in Files has no row")
        checkMissingMarks()
    }

    /// The player deletes a game's file (or disc folder) in Files; the next scan marks it missing.
    func removeInFiles(_ g: inout PropertyGenerator) async throws {
        guard let game = store.games.filter({ fileExists($0) }).randomElement(using: &g) else { return }
        log.append("Files: delete \(game.relativePath)")
        let url = store.absoluteURL(for: game)
        try FileManager.default.removeItem(at: game.relativePath.contains("/") ? url.deletingLastPathComponent() : url)
        await store.reconcileWithGamesFolder()
        checkMissingMarks()
    }

    /// A tap checks that one game's file (8fd5c59); the other marks stay as they were.
    func tapCheck(_ g: inout PropertyGenerator) {
        guard !store.games.isEmpty else { return }
        let game = g.pick(store.games)
        log.append("tap \(game.relativePath)")
        let othersBefore = store.missingGameIDs.subtracting([game.id])
        let missing = store.refreshMissing(game)
        expect(missing == !fileExists(game), "tap: \(game.relativePath) marked missing=\(missing)")
        expect(store.missingGameIDs.subtracting([game.id]) == othersBefore, "a tap changed other games' marks")
    }

    /// The app ends during an import (its hidden partial copies stay) and launches again.
    func relaunch(_ g: inout PropertyGenerator) async throws {
        log.append("relaunch")
        if g.bool() {
            try Data("half".utf8).write(to: games.appendingPathComponent(".importing-\(UUID().uuidString)-Crash.gba"))
            let disc = games.appendingPathComponent(".importing-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: disc, withIntermediateDirectories: true)
            try Data("half".utf8).write(to: disc.appendingPathComponent("Crash.cue"))
        }
        let before = Set(store.games.map { "\($0.id) \($0.relativePath)" })
        store = LibraryStore(documentsDirectoryURL: documents)
        await store.reconcileWithGamesFolder()
        expect(Set(store.games.map { "\($0.id) \($0.relativePath)" }) == before, "a relaunch changed the library")
        checkMissingMarks()
    }

    /// A row a newer build wrote (a system this one doesn't know) survives loads and saves (P1).
    func addForeignRowAndRelaunch() async throws {
        log.append("library.json gets a row from a newer build; relaunch")
        let url = store.libraryFileURL
        var rows = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [Any]) ?? []
        rows.append(["id": UUID().uuidString, "displayName": "Future", "systemID": "future-system",
                     "relativePath": "Future.fut", "dateAdded": "2030-01-01T00:00:00Z"])
        try JSONSerialization.data(withJSONObject: rows).write(to: url)
        foreignRows += 1
        let before = Set(store.games.map(\.id))
        store = LibraryStore(documentsDirectoryURL: documents)
        await store.reconcileWithGamesFolder()
        expect(Set(store.games.map(\.id)) == before, "a row from a newer build changed the readable rows")
    }

    // MARK: Checks

    func check() {
        let rows = store.games
        expect(Set(rows.map(\.id)).count == rows.count, "two rows share an ID")
        expect(Set(rows.map { $0.relativePath.lowercased() }).count == rows.count, "two rows share a file: \(rows.map(\.relativePath))")
        let bases = rows.map { GameArtifactCleanup.baseName(of: $0.relativePath) }
        expect(Set(bases).count == bases.count, "two games share a base name (and so saves): \(rows.map(\.relativePath))")

        // Every row is saved, and rows from a newer build are kept as written.
        let saved = (try? JSONSerialization.jsonObject(with: Data(contentsOf: store.libraryFileURL)) as? [[String: Any]]) ?? []
        let savedIDs = Set(saved.compactMap { $0["id"] as? String })
        expect(Set(rows.map(\.id.uuidString)).isSubset(of: savedIDs), "a row is not saved")
        expect(saved.count == rows.count + foreignRows, "library.json holds \(saved.count) rows, expected \(rows.count) + \(foreignRows)")

        let names = (try? FileManager.default.contentsOfDirectory(atPath: games.path)) ?? []
        expect(!names.contains { $0.hasPrefix(".importing-") }, "a partial copy is left in Games/: \(names)")
        // Every visible entry in Games/ is a game's file or a disc's folder.
        let owned = Set(rows.map { String($0.relativePath.split(separator: "/").first ?? "").lowercased() })
        let stray = names.filter { !$0.hasPrefix(".") && !owned.contains($0.lowercased()) }
        expect(stray.isEmpty, "files in Games/ that no game owns: \(stray)")

        expect(store.missingGameIDs.isSubset(of: Set(rows.map(\.id))), "a deleted game is still marked missing")
        for game in rows where store.missingGameIDs.contains(game.id) {
            expect(!fileExists(game), "\(game.relativePath) is marked missing but its file is there")
        }
    }

    func checkMissingMarks() {
        let truth = Set(store.games.filter { !fileExists($0) }.map(\.id))
        expect(store.missingGameIDs == truth, "after a scan the missing marks are \(store.missingGameIDs.count), expected \(truth.count)")
    }

    // MARK: Helpers

    func fileExists(_ game: LibraryGame) -> Bool {
        FileManager.default.fileExists(atPath: store.absoluteURL(for: game).path)
    }

    func fileContents(_ game: LibraryGame) -> Data? {
        try? Data(contentsOf: store.absoluteURL(for: game))
    }

    /// The contents of every game file in the library now (a missing file holds none).
    func libraryContents() -> Set<Data> {
        Set(store.games.compactMap(fileContents))
    }

    /// A game's file, a disc's tracks, and what playing it wrote, with their contents.
    func ownedFiles(_ game: LibraryGame) -> [String: Data] {
        var urls = [store.absoluteURL(for: game)]
        if game.relativePath.hasSuffix(".cue") {
            let folder = urls[0].deletingLastPathComponent()
            urls += CueSheet.referencedFiles(at: urls[0]).map { folder.appendingPathComponent($0) }
        }
        if let saves = played[game.id] {
            urls += [saves.battery, saves.quick.appendingPathComponent("quick.state")]
        }
        var files: [String: Data] = [:]
        for url in urls { files[url.path] = try? Data(contentsOf: url) }
        return files
    }

    func expect(_ condition: @autoclosure () -> Bool, _ message: String,
                file: StaticString = #filePath, line: UInt = #line) {
        guard !failed, !condition() else { return }
        failed = true
        XCTFail("\(message)\nsteps:\n" + log.joined(separator: "\n"), file: file, line: line)
    }
}
