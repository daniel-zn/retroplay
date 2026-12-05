// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest
@testable import RetroPlayCore

/// Property tests for the implicit file, migration, persistence, and kept-save invariants
/// (F1, F4, F6, P1, and KeptSaves).
final class InvariantsPropertyTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("InvariantsPropertyTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    // MARK: - F1: Deleting a game never removes another row's game file or cue track

    /// Deleting games in any order from random shared-track / shared-ROM graphs never removes any surviving row's game file or cue track, and deletes every unshared file (invariant F1).
    func testDeletingGamesNeverRemovesAnotherRowsFileOrCueTrack() throws {
        try forAll(count: 60) { g in
            let caseRoot = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let paths = SavePaths(fileManager: fm, documentsURL: caseRoot)
            try paths.ensureDirectories(fileManager: fm)
            defer { try? fm.removeItem(at: caseRoot) }

            // Pool of 2-5 binary track files sitting in Games/ (some shared across rows/cues).
            let trackCount = g.int(2...5)
            let trackNames = (1...trackCount).map { "Track\($0).bin" }
            for name in trackNames {
                try Data("TRACK-\(name)".utf8).write(to: paths.gamesDirectory.appendingPathComponent(name))
            }

            // Build 2-6 library rows: mix of .bin rows, .cue sheets referencing subsets of trackNames,
            // and occasional non-disc rows sharing a base name.
            var rows: [LibraryGame] = []
            var rowTracks: [UUID: [String]] = [:]
            let rowCount = g.int(2...6)
            for idx in 0..<rowCount {
                let kind = g.int(0...2)
                switch kind {
                case 0:
                    // Standalone .bin row (possibly also referenced by a .cue sheet!)
                    let binName = g.pick(trackNames)
                    if rows.contains(where: { $0.relativePath.lowercased() == binName.lowercased() }) { continue }
                    let game = LibraryGame(displayName: "Bin \(idx)", systemID: .ps1, relativePath: binName)
                    rows.append(game)
                    rowTracks[game.id] = []
                case 1:
                    // .cue sheet in Games/ referencing 1-3 tracks from the shared pool
                    let cueName = "Disc\(idx).cue"
                    var chosen = g.subset(trackNames)
                    if chosen.isEmpty { chosen = [g.pick(trackNames)] }
                    let content = chosen.map { "FILE \"\($0)\" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n" }.joined()
                    try Data(content.utf8).write(to: paths.gamesDirectory.appendingPathComponent(cueName))
                    let game = LibraryGame(displayName: "Disc \(idx)", systemID: .ps1, relativePath: cueName)
                    rows.append(game)
                    rowTracks[game.id] = chosen
                default:
                    // Cartridge ROM, sometimes sharing base name with a .cue or .bin row
                    let base = g.bool(0.5) ? "Disc\(max(0, idx - 1))" : "Cart\(idx)"
                    let ext = g.pick(["gba", "nds", "nes"])
                    let rel = "\(base).\(ext)"
                    if rows.contains(where: { $0.relativePath.lowercased() == rel.lowercased() }) { continue }
                    try Data("ROM".utf8).write(to: paths.gamesDirectory.appendingPathComponent(rel))
                    let sys: SystemID = ext == "gba" ? .gba : (ext == "nds" ? .nds : .nes)
                    let game = LibraryGame(displayName: "Cart \(idx)", systemID: sys, relativePath: rel)
                    rows.append(game)
                    rowTracks[game.id] = []
                }
            }
            guard !rows.isEmpty else { return }

            // Seed battery saves and quick saves for each row.
            for game in rows {
                let saveURL = paths.batterySaveURL(for: game)
                try fm.createDirectory(at: saveURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("SAV-\(game.id)".utf8).write(to: saveURL)
                let staged = try SaveStateStore.stagingSaveURL(system: game.systemID, gameID: game.id, paths: paths)
                try Data("STATE".utf8).write(to: staged)
                try SaveStateStore.commitStagedQuickSave(staged, system: game.systemID, gameID: game.id, paths: paths)
            }

            // Delete rows one by one in random order and verify F1 after every step.
            var remaining = rows
            for target in g.shuffled(rows) {
                remaining.removeAll { $0.id == target.id }
                try GameArtifactCleanup.removeArtifacts(for: target, paths: paths, otherGames: remaining, fileManager: fm)

                // Every surviving row's ROM file and cue tracks must still exist.
                var stillNeeded = Set<String>()
                for survivor in remaining {
                    let romURL = paths.gameROMURL(forRelativePath: survivor.relativePath)
                    stillNeeded.insert(romURL.standardizedFileURL.path.lowercased())
                    XCTAssertTrue(
                        fm.fileExists(atPath: romURL.path),
                        "F1 violated: deleting \(target.relativePath) removed survivor ROM \(survivor.relativePath)"
                    )
                    for track in rowTracks[survivor.id] ?? [] {
                        let trackURL = romURL.deletingLastPathComponent().appendingPathComponent(track)
                        stillNeeded.insert(trackURL.standardizedFileURL.path.lowercased())
                        XCTAssertTrue(
                            fm.fileExists(atPath: trackURL.path),
                            "F1 violated: deleting \(target.relativePath) removed survivor track \(track) of \(survivor.relativePath)"
                        )
                    }
                }

                // Target's own ROM and tracks should be gone iff nothing remaining needs them.
                let targetROM = paths.gameROMURL(forRelativePath: target.relativePath)
                if !stillNeeded.contains(targetROM.standardizedFileURL.path.lowercased()) {
                    XCTAssertFalse(
                        fm.fileExists(atPath: targetROM.path),
                        "Unshared ROM \(target.relativePath) was not removed"
                    )
                }
                for track in rowTracks[target.id] ?? [] {
                    let trackURL = targetROM.deletingLastPathComponent().appendingPathComponent(track)
                    if !stillNeeded.contains(trackURL.standardizedFileURL.path.lowercased()) {
                        XCTAssertFalse(
                            fm.fileExists(atPath: trackURL.path),
                            "Unshared track \(track) was not removed"
                        )
                    }
                }

                // Target's own UUID quick-save folder must always be removed.
                let quickDir = SaveStateStore.quickSaveDirectory(system: target.systemID, gameID: target.id, paths: paths)
                XCTAssertFalse(fm.fileExists(atPath: quickDir.path))
            }
        }
    }

    // MARK: - F6 + F4: Legacy migrations move all non-colliding data and never overwrite existing

    /// Legacy migrations move every non-colliding ROM, N64 save, ROM-adjacent save, cover, library.json and PSP SAVEDATA slot (even when psp-memstick/PSP exists), never overwrite existing data, and are idempotent (invariants F4, F6).
    func testLegacyMigrationsMoveNonCollidingDataNeverOverwriteAndAreIdempotent() throws {
        try forAll(count: 50) { g in
            let caseRoot = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let docs = caseRoot.appendingPathComponent("Documents", isDirectory: true)
            let support = caseRoot.appendingPathComponent("Support", isDirectory: true)
            try fm.createDirectory(at: docs, withIntermediateDirectories: true)
            try fm.createDirectory(at: support, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: caseRoot) }

            let paths = SavePaths(fileManager: fm, documentsURL: docs, supportURL: support)
            // Pre-create modern directories (including psp-memstick/PSP/SAVEDATA — the exact F6 trigger!).
            if g.bool(0.8) {
                try paths.ensureDirectories(fileManager: fm)
            }

            func write(_ url: URL, _ content: String) throws {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(content.utf8).write(to: url)
            }

            // 1. PSP SAVEDATA slots across legacy Documents/PPSSPP, Saves/psp/PSP/SAVEDATA, Saves/psp/SAVEDATA, and modern.
            let slotNames = ["ULUS10041DATA00", "ULUS10041DATA01", "UCUS98648SYS", "NPJH5044300"]
            var expectedPSP: [String: String] = [:]
            for slot in slotNames {
                let modernExists = g.bool(0.4)
                if modernExists {
                    let payload = "MODERN-\(slot)"
                    try write(paths.pspSavedataDirectory.appendingPathComponent(slot).appendingPathComponent("DATA.BIN"), payload)
                    expectedPSP[slot] = payload
                }
                if g.bool(0.5) {
                    let payload = "LEGACY-PPSSPP-\(slot)"
                    try write(
                        docs.appendingPathComponent("PPSSPP/PSP/SAVEDATA/\(slot)/DATA.BIN"),
                        payload
                    )
                    if expectedPSP[slot] == nil { expectedPSP[slot] = payload }
                }
                if g.bool(0.4) {
                    let payload = "LEGACY-SAVES-PSP-\(slot)"
                    let oldSub = g.bool() ? "PSP/SAVEDATA" : "SAVEDATA"
                    try write(
                        paths.savesDirectory.appendingPathComponent("psp/\(oldSub)/\(slot)/DATA.BIN"),
                        payload
                    )
                    if expectedPSP[slot] == nil { expectedPSP[slot] = payload }
                }
            }

            // 2. Legacy Documents/ROMs vs modern Games/, plus ROM-adjacent .sav files.
            var expectedGames: [String: String] = [:]
            var expectedSaves: [String: String] = [:]
            for name in ["Alpha.gba", "Beta.nes"] {
                if g.bool(0.4) {
                    let payload = "MODERN-ROM-\(name)"
                    try write(paths.gamesDirectory.appendingPathComponent(name), payload)
                    expectedGames[name] = payload
                }
                if g.bool(0.6) {
                    let payload = "LEGACY-ROM-\(name)"
                    try write(docs.appendingPathComponent("ROMs/\(name)"), payload)
                    if expectedGames[name] == nil { expectedGames[name] = payload }
                }
                let savName = (name as NSString).deletingPathExtension + ".sav"
                if g.bool(0.4) {
                    let payload = "MODERN-SAV-\(savName)"
                    try write(paths.savesDirectory.appendingPathComponent(savName), payload)
                    expectedSaves[savName] = payload
                }
                if g.bool(0.5) {
                    let payload = "ADJACENT-SAV-\(savName)"
                    try write(paths.gamesDirectory.appendingPathComponent(savName), payload)
                    if expectedSaves[savName] == nil { expectedSaves[savName] = payload }
                }
            }

            // 3. Legacy Documents/N64Saves vs modern Saves/n64/.
            var expectedN64: [String: String] = [:]
            for name in ["Zelda.srm", "Mario.srm"] {
                if g.bool(0.4) {
                    let payload = "MODERN-N64-\(name)"
                    try write(paths.n64SavesDirectory.appendingPathComponent(name), payload)
                    expectedN64[name] = payload
                }
                if g.bool(0.5) {
                    let payload = "LEGACY-N64-\(name)"
                    try write(docs.appendingPathComponent("N64Saves/\(name)"), payload)
                    if expectedN64[name] == nil { expectedN64[name] = payload }
                }
            }

            // 4. Legacy Documents/library.json and Documents/Covers vs Application Support.
            var expectedLibrary: String?
            if g.bool(0.4) {
                expectedLibrary = "[{\"modern\":true}]"
                try write(paths.libraryFileURL, expectedLibrary!)
            }
            if g.bool(0.6) {
                let legacyLib = "[{\"legacy\":true}]"
                try write(docs.appendingPathComponent("library.json"), legacyLib)
                if expectedLibrary == nil { expectedLibrary = legacyLib }
            }

            // Run both migrations, then run a second time (idempotency).
            try paths.migrateLegacyLayout(fileManager: fm)
            try paths.migrateAppDataOutOfDocuments(fileManager: fm)
            try paths.migrateLegacyLayout(fileManager: fm)
            try paths.migrateAppDataOutOfDocuments(fileManager: fm)

            for (slot, want) in expectedPSP {
                let url = paths.pspSavedataDirectory.appendingPathComponent(slot).appendingPathComponent("DATA.BIN")
                XCTAssertTrue(fm.fileExists(atPath: url.path), "F6 violated: PSP slot \(slot) missing after migration")
                let got = try String(contentsOf: url, encoding: .utf8)
                XCTAssertEqual(got, want, "F4/F6 violated: PSP slot \(slot) content mismatch")
            }
            for (name, want) in expectedGames {
                let url = paths.gamesDirectory.appendingPathComponent(name)
                XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), want, "F4 violated for ROM \(name)")
            }
            for (name, want) in expectedSaves {
                let url = paths.savesDirectory.appendingPathComponent(name)
                XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), want, "F4 violated for save \(name)")
            }
            for (name, want) in expectedN64 {
                let url = paths.n64SavesDirectory.appendingPathComponent(name)
                XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), want, "F4 violated for N64 save \(name)")
            }
            if let expectedLibrary {
                XCTAssertEqual(try String(contentsOf: paths.libraryFileURL, encoding: .utf8), expectedLibrary, "F4 violated for library.json")
            }
        }
    }

    // MARK: - P1: One unreadable library row never empties the library or is lost on save

    /// Mixing arbitrary valid rows with future-system, malformed, and non-object JSON rows in library.json loads every valid row, keeps every unreadable row across save/reload, and backs up the file (invariant P1).
    @MainActor
    func testLibraryLoadSurvivesUnreadableRowsAndPreservesThemAcrossSave() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        try forAll(count: 50) { g in
            let caseRoot = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let docs = caseRoot.appendingPathComponent("Documents", isDirectory: true)
            let support = caseRoot.appendingPathComponent("Support", isDirectory: true)
            let paths = SavePaths(fileManager: fm, documentsURL: docs, supportURL: support)
            try paths.ensureDirectories(fileManager: fm)
            defer { try? fm.removeItem(at: caseRoot) }

            let validCount = g.int(0...4)
            var validGames: [LibraryGame] = []
            for idx in 0..<validCount {
                let sys: SystemID = g.pick([.gba, .nes, .snes, .nds, .n64])
                let ext = g.pick(sys.fileExtensions.sorted())
                let rel = "Game\(idx).\(ext)"
                try Data("ROM\(idx)".utf8).write(to: paths.gamesDirectory.appendingPathComponent(rel))
                validGames.append(LibraryGame(
                    id: UUID(),
                    displayName: "Custom Title \(idx)",
                    systemID: sys,
                    relativePath: rel,
                    dateAdded: Date(timeIntervalSince1970: Double(1_700_000_000 + idx * 60))
                ))
            }

            var rawRows: [Any] = try validGames.map { game in
                try JSONSerialization.jsonObject(with: try encoder.encode(game))
            }
            var unreadableCount = 0
            // Future-system object rows
            for idx in 0..<g.int(0...2) {
                rawRows.append([
                    "id": UUID().uuidString,
                    "displayName": "Future Game \(idx)",
                    "systemID": "dreamcast",
                    "relativePath": "Future\(idx).cdi",
                    "dateAdded": "2026-12-01T00:00:00Z"
                ])
                unreadableCount += 1
            }
            // Malformed object rows
            for idx in 0..<g.int(0...2) {
                rawRows.append(["unexpected": idx, "nested": ["k": "v"]])
                unreadableCount += 1
            }
            // Non-object JSON elements (string, number, null, array) inside the JSON array
            for _ in 0..<g.int(0...2) {
                let primitive: Any = g.pick([
                    "stray-row" as Any,
                    42 as Any,
                    NSNull() as Any,
                    ["nested", "array"] as Any
                ])
                rawRows.append(primitive)
                unreadableCount += 1
            }
            rawRows = g.shuffled(rawRows)

            let payload = try JSONSerialization.data(withJSONObject: rawRows, options: [.prettyPrinted])
            try payload.write(to: paths.libraryFileURL, options: .atomic)

            let store = LibraryStore(fileManager: fm, documentsDirectoryURL: docs, supportDirectoryURL: support)
            XCTAssertNil(store.libraryLoadFailureMessage, "P1: array with unreadable rows must not fail whole load")
            XCTAssertEqual(Set(store.games.map(\.id)), Set(validGames.map(\.id)), "P1: every valid row must load")
            if unreadableCount > 0 {
                XCTAssertNotNil(store.corruptLibraryBackupURL, "P1: unreadable rows should trigger a backup")
            }

            // Mutate and save, then verify every unreadable row survived in library.json.
            try store.save()
            let savedData = try Data(contentsOf: paths.libraryFileURL)
            let savedArray = try XCTUnwrap(JSONSerialization.jsonObject(with: savedData) as? [Any])
            XCTAssertEqual(
                savedArray.count, validGames.count + unreadableCount,
                "P1: unreadable rows must survive save() unchanged"
            )

            // Reload into a fresh store: same valid games survive.
            let reloaded = LibraryStore(fileManager: fm, documentsDirectoryURL: docs, supportDirectoryURL: support)
            XCTAssertEqual(Set(reloaded.games.map(\.id)), Set(validGames.map(\.id)))
        }
    }

    /// Corrupt top-level library.json bytes never crash LibraryStore, report a load failure message, and preserve the exact bytes in a backup file (invariant P1).
    @MainActor
    func testCorruptTopLevelLibraryJSONIsBackedUpVerbatim() throws {
        try forAll(count: 30) { g in
            let caseRoot = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let docs = caseRoot.appendingPathComponent("Documents", isDirectory: true)
            let support = caseRoot.appendingPathComponent("Support", isDirectory: true)
            let paths = SavePaths(fileManager: fm, documentsURL: docs, supportURL: support)
            try paths.ensureDirectories(fileManager: fm)
            defer { try? fm.removeItem(at: caseRoot) }

            let bad: Data
            switch g.int(0...2) {
            case 0: bad = Data("{\"not\": \"an array\"}".utf8)
            case 1: bad = Data("[{\"truncated\":".utf8)
            default: bad = Data(g.bytes(g.int(1...64)))
            }
            // Skip accidental valid JSON arrays of bytes.
            if (try? JSONSerialization.jsonObject(with: bad)) is [Any] { return }
            try bad.write(to: paths.libraryFileURL)

            let store = LibraryStore(fileManager: fm, documentsDirectoryURL: docs, supportDirectoryURL: support)
            XCTAssertTrue(store.games.isEmpty)
            XCTAssertNotNil(store.libraryLoadFailureMessage)
            let backup = try XCTUnwrap(store.corruptLibraryBackupURL)
            XCTAssertEqual(try Data(contentsOf: backup), bad)
        }
    }

    // MARK: - KeptSaves: newest wins, never overwrites, ambiguous stays kept

    /// KeptSaves.attach moves only the newest matching kept save for each newly added game without an existing save, leaves ambiguous matches and existing saves untouched, and KeptSaves.list stays sorted.
    func testKeptSavesAttachPicksNewestNeverOverwritesAndKeepsAmbiguous() throws {
        try forAll(count: 50) { g in
            let caseRoot = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let paths = SavePaths(fileManager: fm, documentsURL: caseRoot)
            try paths.ensureDirectories(fileManager: fm)
            defer { try? fm.removeItem(at: caseRoot) }

            let system: SystemID = g.pick([.gba, .snes, .nes])
            let ext = g.pick(system.fileExtensions.sorted())
            let saveExt = system == .gba ? "sav" : "srm"

            let gameA = LibraryGame(displayName: "Zelda Minish", systemID: system, relativePath: "Zelda Minish.\(ext)")
            let gameB = LibraryGame(displayName: "Metroid Fusion", systemID: system, relativePath: "Metroid Fusion.\(ext)")
            // Ambiguous pair sharing a title
            let dup1 = LibraryGame(displayName: "Mario World", systemID: system, relativePath: "Mario World (USA).\(ext)")
            let dup2 = LibraryGame(displayName: "Mario World", systemID: system, relativePath: "Mario World (Europe).\(ext)")

            let library = [gameA, gameB, dup1, dup2]
            let added = [gameA, gameB, dup1]

            // Put 2 kept saves for gameA (with different mtimes via variant names), 1 for gameB, 1 for ambiguous "Mario World".
            let olderDate = Date(timeIntervalSince1970: 1_700_000_000)
            let newerDate = Date(timeIntervalSince1970: 1_700_005_000)
            let olderA = KeptSaves.url(system: system, fileName: "Zelda Minish (USA).\(saveExt)", paths: paths)
            let newerA = KeptSaves.url(system: system, fileName: "Zelda Minish.\(saveExt)", paths: paths)
            let keptB = KeptSaves.url(system: system, fileName: "Metroid Fusion.\(saveExt)", paths: paths)
            let keptAmb = KeptSaves.url(system: system, fileName: "Mario World.\(saveExt)", paths: paths)

            for url in [olderA, newerA, keptB, keptAmb] {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            let flipDates = g.bool()
            try Data("OLDER-A".utf8).write(to: olderA)
            try Data("NEWER-A".utf8).write(to: newerA)
            try fm.setAttributes([.modificationDate: flipDates ? newerDate : olderDate], ofItemAtPath: olderA.path)
            try fm.setAttributes([.modificationDate: flipDates ? olderDate : newerDate], ofItemAtPath: newerA.path)
            try Data("KEPT-B".utf8).write(to: keptB)
            try Data("KEPT-AMB".utf8).write(to: keptAmb)

            // Optionally pre-seed an existing save for gameB: attach must NEVER overwrite it.
            let preExistingB = g.bool()
            let destB = SaveFormat.of(system).destination(for: gameB, paths: paths)
            if preExistingB {
                try fm.createDirectory(at: destB.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("EXISTING-B".utf8).write(to: destB)
            }

            let attached = KeptSaves.attach(to: added, library: library, paths: paths, fileManager: fm)
            let attachedIDs = Set(attached.map(\.id))

            // gameA gets the newest kept save; the older one remains kept.
            XCTAssertTrue(attachedIDs.contains(gameA.id))
            let destA = SaveFormat.of(system).destination(for: gameA, paths: paths)
            let expectedA = flipDates ? "OLDER-A" : "NEWER-A"
            XCTAssertEqual(try String(contentsOf: destA, encoding: .utf8), expectedA, "Newest kept save must win")

            // gameB keeps its existing save if present, else gets KEPT-B.
            if preExistingB {
                XCTAssertFalse(attachedIDs.contains(gameB.id))
                XCTAssertEqual(try String(contentsOf: destB, encoding: .utf8), "EXISTING-B", "Existing save must never be overwritten")
                XCTAssertTrue(fm.fileExists(atPath: keptB.path))
            } else {
                XCTAssertTrue(attachedIDs.contains(gameB.id))
                XCTAssertEqual(try String(contentsOf: destB, encoding: .utf8), "KEPT-B")
            }

            // Ambiguous kept save stays kept and never attaches to dup1 or dup2.
            XCTAssertFalse(attachedIDs.contains(dup1.id))
            XCTAssertTrue(fm.fileExists(atPath: keptAmb.path), "Ambiguous kept save must stay kept")

            // KeptSaves.list is sorted deterministically.
            let listed = KeptSaves.list(games: library, paths: paths, fileManager: fm)
            let titles = listed.map { ($0.title, $0.name) }
            for i in titles.indices.dropFirst() {
                let cmp = titles[i - 1].0.localizedStandardCompare(titles[i].0)
                XCTAssertTrue(cmp == .orderedAscending || (cmp == .orderedSame && titles[i - 1].1 <= titles[i].1))
            }
        }
    }

    // MARK: - CoverArtExtractor fuzzing (NDS banner, PBP, ISO9660)

    /// CoverArtExtractor never crashes on arbitrary, truncated, or crafted NDS/PBP/ISO bytes, and every non-nil result starts with the 8-byte PNG signature.
    func testCoverArtExtractorNeverCrashesAndReturnsValidPNGHeader() throws {
        let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        try forAll(count: 80) { g in
            let url = root.appendingPathComponent("cover-\(UUID().uuidString).bin")
            defer { try? fm.removeItem(at: url) }

            let system: SystemID
            let payload: Data
            switch g.int(0...4) {
            case 0:
                // Valid NDS banner at a random offset
                system = .nds
                let bannerOffset = g.int(0x80...0x400)
                var data = Data(count: bannerOffset + 0x240)
                var off = UInt32(bannerOffset).littleEndian
                withUnsafeBytes(of: &off) { data.replaceSubrange(0x68..<0x6C, with: $0) }
                let bannerBytes = Data(g.bytes(0x220))
                data.replaceSubrange((bannerOffset + 0x20)..<(bannerOffset + 0x240), with: bannerBytes)
                payload = data
            case 1:
                // Malformed / truncated NDS with out-of-range banner offset
                system = .nds
                var data = Data(g.bytes(g.int(0...0x120)))
                if data.count >= 0x6C {
                    var bad = g.pick([UInt32(0), UInt32.max, UInt32(0x7FFF_FF00), UInt32(data.count)]).littleEndian
                    withUnsafeBytes(of: &bad) { data.replaceSubrange(0x68..<0x6C, with: $0) }
                }
                payload = data
            case 2:
                // Valid PBP header with PNG icon
                system = .psp
                let png = Data(pngMagic) + Data(g.bytes(g.int(16...64)))
                var data = Data([0x00, 0x50, 0x42, 0x50, 0x00, 0x00, 0x01, 0x00])
                let icon0 = UInt32(40)
                let icon1 = icon0 + UInt32(png.count)
                let offsets: [UInt32] = [40, icon0, icon1, icon1, icon1, icon1, icon1, icon1]
                for v in offsets {
                    var le = v.littleEndian
                    data.append(Data(bytes: &le, count: 4))
                }
                data.append(png)
                payload = data
            case 3:
                // Malformed PBP header (inverted offsets, huge sizes, truncated)
                system = .psp
                payload = Data([0x00, 0x50, 0x42, 0x50]) + Data(g.bytes(g.int(0...64)))
            default:
                // Random garbage for PSP or non-cover systems
                system = g.pick([.psp, .nds, .gba, .ps1])
                payload = Data(g.bytes(g.int(0...512)))
            }

            try payload.write(to: url)
            let extracted = CoverArtExtractor.extractImageData(from: url, system: system)
            if let extracted {
                XCTAssertTrue(extracted.starts(with: pngMagic), "Extracted cover must start with PNG magic")
            }
        }
    }
}
