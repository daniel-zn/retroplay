// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// Benchmarks for the library paths a big library (2,000 games) makes slow: loading and saving
/// library.json, the Games folder check, an import batch and the save-import scan. Each one
/// measures thread CPU time at user-interactive QoS (wall time on a shared Mac swings with load)
/// and asserts a bound the old code missed by an order of magnitude, so a regression fails here.
@MainActor
final class LibrarySpeedTests: XCTestCase {
    private let fm = FileManager.default
    private lazy var root: URL = {
        let url = fm.temporaryDirectory.appendingPathComponent("rp-library-speed-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }()
    private var documents: URL { root.appendingPathComponent("Documents", isDirectory: true) }
    private var support: URL { root.appendingPathComponent("Support", isDirectory: true) }

    /// A library.json with `count` rows and a tiny ROM file for each, as a real library has.
    @discardableResult
    private func makeLibrary(_ count: Int) throws -> [LibraryGame] {
        let games = PerfFixture.games(count)
        try PerfFixture.writeLibrary(games, paths: SavePaths(documentsURL: documents, supportURL: support), covers: false)
        return games
    }

    /// The best of `runs` runs, in milliseconds of this thread's CPU time.
    private func bestCPU(runs: Int = 5, _ body: () throws -> Void) rethrows -> Double {
        var best = Double.infinity
        for _ in 0..<runs {
            best = min(best, try PerfClock.threadCPU(body).ms)
        }
        return best
    }

    /// Opening a 2,000-game library (LibraryStore.init reads library.json) stays well under a
    /// frame budget's worth of launch time: the rows decode in one pass, not one at a time.
    func testLoadingTwoThousandGamesIsFast() throws {
        try makeLibrary(2_000)
        var store: LibraryStore?
        let ms = bestCPU {
            store = LibraryStore(documentsDirectoryURL: documents, supportDirectoryURL: support)
            _ = store
        }
        let count = store?.games.count
        XCTAssertEqual(count, 2_000)
        print("RP_BENCH library load 2000: \(String(format: "%.1f", ms)) ms CPU")
        XCTAssertLessThan(ms, 30, "loading 2,000 rows took \(ms) ms")
    }

    /// Saving a 2,000-game library (every import, delete and rename does it) stays cheap.
    func testSavingTwoThousandGamesIsFast() throws {
        try makeLibrary(2_000)
        let store = LibraryStore(documentsDirectoryURL: documents, supportDirectoryURL: support)
        let ms = try bestCPU { try store.save() }
        print("RP_BENCH library save 2000: \(String(format: "%.1f", ms)) ms CPU")
        XCTAssertLessThan(ms, 40, "saving 2,000 rows took \(ms) ms")
    }

    /// The Games folder check (every launch and foreground) on a 2,000-game library with nothing
    /// new to add: its main-thread part stays small.
    func testGamesFolderCheckOnTwoThousandGamesIsFast() throws {
        try makeLibrary(2_000)
        let store = LibraryStore(documentsDirectoryURL: documents, supportDirectoryURL: support)
        let ms = bestCPU {
            let done = expectation(description: "scan")
            Task {
                await store.reconcileWithGamesFolder()
                done.fulfill()
            }
            wait(for: [done], timeout: 30)
        }
        print("RP_BENCH games folder check 2000 (main thread): \(String(format: "%.1f", ms)) ms CPU")
        XCTAssertLessThan(ms, 30, "the folder check's main-thread work took \(ms) ms")
    }

    /// Importing 100 picked games into a 2,000-game library, start to finish (wall time: the
    /// copies run off the main thread).
    func testImportingIntoTwoThousandGamesIsFast() throws {
        try makeLibrary(2_000)
        let store = LibraryStore(documentsDirectoryURL: documents, supportDirectoryURL: support)
        let picked = root.appendingPathComponent("Picked", isDirectory: true)
        try fm.createDirectory(at: picked, withIntermediateDirectories: true)
        let urls = try (0..<100).map { index -> URL in
            let url = picked.appendingPathComponent("New Game \(index).gba")
            try Data(repeating: UInt8(index), count: 1_024 + index).write(to: url)
            return url
        }
        var added = 0
        let ms = PerfClock.threadCPU {
            let done = expectation(description: "import")
            Task {
                added = (try? await store.importInBackground(from: urls))?.added.count ?? -1
                done.fulfill()
            }
            wait(for: [done], timeout: 60)
        }.wallMS
        XCTAssertEqual(added, 100)
        print("RP_BENCH import 100 into 2000: \(String(format: "%.1f", ms)) ms wall")
        XCTAssertLessThan(ms, 3_000, "importing 100 games took \(ms) ms")
    }

    /// Planning a save import of 500 battery saves against a 2,000-game library.
    func testSaveImportPlanAgainstTwoThousandGamesIsFast() throws {
        let games = try makeLibrary(2_000)
        let picked = root.appendingPathComponent("Picked", isDirectory: true)
        try fm.createDirectory(at: picked, withIntermediateDirectories: true)
        for game in games.filter({ $0.systemID == .gba }).prefix(500) {
            try Data(count: 8_192).write(to: picked.appendingPathComponent("\(game.displayName).sav"))
        }
        let paths = SavePaths(fileManager: fm, documentsURL: documents, supportURL: support)
        var batch = SaveImportBatch()
        var scan = SaveScanResult()
        let scanMS = bestCPU(runs: 3) { scan = SaveFolderScanner.scan([picked], fileManager: fm) }
        let planMS = bestCPU(runs: 3) { batch = LibrarySaveImporter().plan(scan, games: games, paths: paths, fileManager: fm) }
        XCTAssertEqual(batch.items.count, 500)
        print("RP_BENCH save import 500 vs 2000: scan \(String(format: "%.1f", scanMS)) ms, plan \(String(format: "%.1f", planMS)) ms CPU")
        XCTAssertLessThan(planMS, 100, "planning took \(planMS) ms")
    }

    /// Computing last-played dates for 2,000 games scans States/ once and matches per-game newestEntry.
    func testLastPlayedScanAcrossTwoThousandGamesIsFast() throws {
        let games = try makeLibrary(2_000)
        let paths = SavePaths(fileManager: fm, documentsURL: documents, supportURL: support)
        for game in games.prefix(5) {
            let url = try SaveStateStore.quickSaveURL(system: game.systemID, gameID: game.id, paths: paths, fileManager: fm)
            try Data("state".utf8).write(to: url)
        }
        var dates: [UUID: Date] = [:]
        let ms = bestCPU {
            dates = SaveStateStore.newestDates(for: games, paths: paths, fileManager: fm)
        }
        var expected: [UUID: Date] = [:]
        for game in games {
            if let date = SaveStateStore.newestEntry(system: game.systemID, gameID: game.id, paths: paths, fileManager: fm)?.modifiedAt {
                expected[game.id] = date
            }
        }
        XCTAssertEqual(dates, expected)
        print("RP_BENCH last played 2000: \(String(format: "%.2f", ms)) ms CPU")
        XCTAssertLessThan(ms, 10, "last-played scan across 2,000 games took \(ms) ms")
    }

    /// TitleIndex.normalizedTitle's ASCII fast path matches the regex + Unicode folding reference on every input.
    func testTitleIndexNormalizedTitleMatchesReference() {
        func reference(_ raw: String) -> String {
            var text = raw.replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]"#, with: " ", options: .regularExpression)
            text = text.replacingOccurrences(
                of: #"^\s*([^,]+?),\s*(The|A|An)\b"#,
                with: "$2 $1",
                options: [.regularExpression, .caseInsensitive]
            )
            text = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            text = text.replacingOccurrences(of: "&", with: " and ")
            return text
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }
        let pieces = ["The ", "A ", "An ", ", The", ", A", ", An", "Legend", "Zelda", "Mario & Luigi", "Pokémon", "ＦＦ７",
                      "(USA)", "[!]", " - ", "_", ":", "0123", "   ", "a", "an", "the", "ÄÖÜ", "!", ""]
        forAll(count: 2_000) { gen in
            let s = (0..<gen.int(0...6)).map { _ in gen.pick(pieces) }.joined()
            XCTAssertEqual(TitleIndex.normalizedTitle(s), reference(s), "input \(s.debugDescription)")
        }
    }

    /// Batched coordinated reads succeed for healthy files and report per-file errors when one file is missing.
    func testCoordinatedReadBatchFallsBackPerFileOnError() throws {
        let dir = root.appendingPathComponent("BatchRead", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let good1 = dir.appendingPathComponent("a.sav")
        let missing = dir.appendingPathComponent("missing.sav")
        let good2 = dir.appendingPathComponent("b.sav")
        try Data("ABCDEFGH".utf8).write(to: good1)
        try Data("12345678".utf8).write(to: good2)
        let results = CoordinatedRead.runBatch([good1, missing, good2], batchSize: 4) {
            try LibrarySaveImporter.readHeader($0)
        }
        XCTAssertEqual(results.count, 3)
        XCTAssertEqual(try results[0].get(), Data("ABCDEFGH".utf8))
        XCTAssertThrowsError(try results[1].get())
        XCTAssertEqual(try results[2].get(), Data("12345678".utf8))
    }

    /// Legacy display-name cleanup fast path handles dotted names, numeric collision suffixes, and clean names identically.
    func testCleanedLegacyDisplayNameHandlesNumericSuffixesAndDots() {
        let suffixed = LibraryGame(displayName: "Zelda, The (USA)", systemID: .gba, relativePath: "Zelda, The (USA)-2.gba")
        XCTAssertEqual(LibraryStore.cleanedLegacyDisplayName(for: suffixed), "The Zelda")
        let dotted = LibraryGame(displayName: "Dr. Mario (USA)", systemID: .gba, relativePath: "Dr. Mario (USA).gba")
        XCTAssertEqual(LibraryStore.cleanedLegacyDisplayName(for: dotted), "Dr. Mario")
        let alreadyClean = LibraryGame(displayName: "Super Mario Bros", systemID: .gba, relativePath: "Super Mario Bros.gba")
        XCTAssertNil(LibraryStore.cleanedLegacyDisplayName(for: alreadyClean))
        let userRenamed = LibraryGame(displayName: "My Zelda (Custom)", systemID: .gba, relativePath: "Zelda (USA).gba")
        XCTAssertNil(LibraryStore.cleanedLegacyDisplayName(for: userRenamed))
    }

    /// POSIX directory scans migrate nested ROM-adjacent saves and remove stale .importing- partials while keeping ROMs.
    func testPOSIXLaunchScansMigrateAdjacentSavesAndRemovePartialCopies() throws {
        let paths = SavePaths(fileManager: fm, documentsURL: documents, supportURL: support)
        try paths.ensureDirectories(fileManager: fm)
        let sub = paths.gamesDirectory.appendingPathComponent("DiscGame", isDirectory: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        let rom = paths.gamesDirectory.appendingPathComponent("Zelda.gba")
        let sav = sub.appendingPathComponent("Game.SAV")
        let partial = paths.gamesDirectory.appendingPathComponent(".importing-aborted.gba")
        try Data("rom".utf8).write(to: rom)
        try Data("sav".utf8).write(to: sav)
        try Data("part".utf8).write(to: partial)
        _ = LibraryStore(fileManager: fm, documentsDirectoryURL: documents, supportDirectoryURL: support)
        XCTAssertTrue(fm.fileExists(atPath: rom.path))
        XCTAssertFalse(fm.fileExists(atPath: partial.path))
        XCTAssertFalse(fm.fileExists(atPath: sav.path))
        XCTAssertTrue(fm.fileExists(atPath: paths.sramURL(forRelativeROMPath: "DiscGame/Game.SAV").path))
    }
}

/// Thread CPU time for benchmarks, measured at user-interactive QoS.
enum PerfClock {
    static func threadCPU(_ body: () throws -> Void) rethrows -> (ms: Double, wallMS: Double) {
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        let wall = DispatchTime.now().uptimeNanoseconds
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        try body()
        let cpuNS = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu
        let wallNS = DispatchTime.now().uptimeNanoseconds - wall
        return (Double(cpuNS) / 1e6, Double(wallNS) / 1e6)
    }
}
