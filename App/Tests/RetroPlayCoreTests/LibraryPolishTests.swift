// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// Library import / delete / storage fixes: base-name collisions, missing-ROM delete, PSP
/// SAVEDATA ownership, malformed ISO sizes, app-data migration, duplicates, corrupt library.
@MainActor
final class LibraryPolishTests: XCTestCase {
    private let fm = FileManager.default
    private lazy var root: URL = {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("rp-polish-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }()

    private func inboxFile(_ name: String, _ contents: String = "not-a-copyrighted-rom") throws -> URL {
        let dir = root.appendingPathComponent("inbox-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    // MARK: - Base names across systems (2)

    /// Importing a ROM whose base name matches another system's game suffixes the file so saves do not collide.
    func testImportAvoidsBaseNameUsedByAnotherSystem() throws {
        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        let gba = try XCTUnwrap(store.importFiles(from: [inboxFile("Game.gba", "gba")]).first)
        let nds = try XCTUnwrap(store.importFiles(from: [inboxFile("Game.nds", "nds")]).first)

        XCTAssertEqual(gba.relativePath, "Game.gba")
        XCTAssertEqual(nds.relativePath, "Game-1.nds")
        XCTAssertEqual(nds.displayName, "Game")

        let paths = SavePaths(fileManager: fm, documentsURL: root)
        XCTAssertNotEqual(
            paths.sramURL(forRelativeROMPath: gba.relativePath),
            paths.sramURL(forRelativeROMPath: nds.relativePath)
        )
        XCTAssertNotEqual(
            paths.stateURL(forRelativeROMPath: gba.relativePath, slot: 0),
            paths.stateURL(forRelativeROMPath: nds.relativePath, slot: 0)
        )
    }

    /// Importing a single ROM preserves its original filename when no base-name collision exists.
    func testSingleGameKeepsItsOriginalFileName() throws {
        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        let game = try XCTUnwrap(store.importFiles(from: [inboxFile("Zelda.gba")]).first)
        XCTAssertEqual(game.relativePath, "Zelda.gba")
    }

    /// Removing a game preserves SRAM and states if another library row still shares its base name.
    func testCleanupKeepsSavesSharedWithAnotherRowsBaseName() throws {
        // Rows imported by older builds can already share a base name.
        let paths = SavePaths(fileManager: fm, documentsURL: root)
        try paths.ensureDirectories(fileManager: fm)
        let gba = LibraryGame(displayName: "Game", systemID: .gba, relativePath: "Game.gba")
        let nds = LibraryGame(displayName: "Game", systemID: .nds, relativePath: "Game.nds")
        for game in [gba, nds] {
            try Data("rom".utf8).write(to: paths.gameROMURL(forRelativePath: game.relativePath))
        }
        let sram = paths.sramURL(forRelativeROMPath: gba.relativePath)
        try Data([0xAA]).write(to: sram)
        let state = paths.stateURL(forRelativeROMPath: gba.relativePath, slot: 1)
        try Data([0xBB]).write(to: state)

        try GameArtifactCleanup.removeArtifacts(for: gba, paths: paths, otherGames: [nds], fileManager: fm)

        XCTAssertFalse(fm.fileExists(atPath: paths.gameROMURL(forRelativePath: gba.relativePath).path))
        XCTAssertTrue(fm.fileExists(atPath: paths.gameROMURL(forRelativePath: nds.relativePath).path))
        XCTAssertTrue(fm.fileExists(atPath: sram.path))
        XCTAssertTrue(fm.fileExists(atPath: state.path))
    }

    // MARK: - Missing ROM delete (3)

    /// Removing a library row whose ROM file is already missing still cleans up its SRAM and quick saves.
    func testRemoveWithMissingROMStillCleansArtifacts() throws {
        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        let game = try XCTUnwrap(store.importFiles(from: [inboxFile("Gone.gba")]).first)
        let paths = SavePaths(fileManager: fm, documentsURL: root)
        let sram = paths.sramURL(forRelativeROMPath: game.relativePath)
        try Data([0xAA]).write(to: sram)
        let quick = try SaveStateStore.quickSaveURL(system: game.systemID, gameID: game.id, paths: paths)
        try Data([0xCC]).write(to: quick)
        try fm.removeItem(at: store.absoluteURL(for: game))

        XCTAssertNoThrow(try store.remove(game))

        XCTAssertTrue(store.games.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: sram.path))
        XCTAssertFalse(fm.fileExists(atPath: quick.path))
    }

    /// Reconciling flags rows whose ROM disappeared without deleting their saves.
    func testScanFlagsRowWhoseROMIsGoneWithoutDeletingSaves() async throws {
        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        let game = try XCTUnwrap(store.importFiles(from: [inboxFile("Gone.gba")]).first)
        let sram = SavePaths(fileManager: fm, documentsURL: root).sramURL(forRelativeROMPath: game.relativePath)
        try Data([0xAA]).write(to: sram)
        try fm.removeItem(at: store.absoluteURL(for: game))

        await store.reconcileWithGamesFolder()

        XCTAssertEqual(store.missingGameIDs, [game.id])
        XCTAssertEqual(store.games.map(\.id), [game.id])
        XCTAssertTrue(fm.fileExists(atPath: sram.path))
    }

    /// Reconciling adds ROMs dropped directly into Games, renaming on base-name collisions and ignoring non-ROMs.
    func testScanAddsROMDroppedIntoGamesFolder() async throws {
        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        _ = try store.importFiles(from: [inboxFile("Game.gba")])
        try Data("nds".utf8).write(to: store.gamesDirectoryURL.appendingPathComponent("Game.nds"))
        try Data("txt".utf8).write(to: store.gamesDirectoryURL.appendingPathComponent("notes.txt"))

        await store.reconcileWithGamesFolder()

        XCTAssertEqual(store.games.count, 2)
        let nds = try XCTUnwrap(store.games.first { $0.systemID == .nds })
        // Renamed so it does not share Game.gba's saves.
        XCTAssertEqual(nds.relativePath, "Game-1.nds")
        XCTAssertTrue(fm.fileExists(atPath: store.absoluteURL(for: nds).path))

        let reloaded = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        XCTAssertEqual(reloaded.games.count, 2)
    }

    // MARK: - PSP SAVEDATA ownership (4)

    /// PSP cleanup deletes exact and suffixed SAVEDATA folders for the removed title only.
    func testPSPCleanupRemovesSuffixedSaveFoldersOnly() throws {
        let paths = SavePaths(fileManager: fm, documentsURL: root)
        try paths.ensureDirectories(fileManager: fm)
        let mine = ["ULUS10041", "ULUS10041DATA00", "ULUS10041SYSDATA"]
        let others = ["ULUS10042DATA00", "ULES10041DATA00"]
        for name in mine + others {
            try fm.createDirectory(
                at: paths.pspSavedataDirectory.appendingPathComponent(name, isDirectory: true),
                withIntermediateDirectories: true
            )
        }
        let game = LibraryGame(displayName: "G", systemID: .psp, relativePath: "G.iso", pspProductID: "ULUS10041")
        try Data("iso".utf8).write(to: paths.gameROMURL(forRelativePath: game.relativePath))

        let result = try GameArtifactCleanup.removeArtifacts(for: game, paths: paths, fileManager: fm)

        XCTAssertEqual(result, .complete)
        for name in mine {
            XCTAssertFalse(fm.fileExists(atPath: paths.pspSavedataDirectory.appendingPathComponent(name).path), name)
        }
        for name in others {
            XCTAssertTrue(fm.fileExists(atPath: paths.pspSavedataDirectory.appendingPathComponent(name).path), name)
        }
    }

    /// PSP cleanup retains SAVEDATA when another library row shares the same product ID.
    func testPSPCleanupKeepsSavedataWhenAnotherRowSharesProductID() throws {
        let paths = SavePaths(fileManager: fm, documentsURL: root)
        try paths.ensureDirectories(fileManager: fm)
        let folder = paths.pspSavedataDirectory.appendingPathComponent("ULUS10041DATA00", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let iso = LibraryGame(displayName: "G", systemID: .psp, relativePath: "G.iso", pspProductID: "ULUS10041")
        let pbp = LibraryGame(displayName: "G2", systemID: .psp, relativePath: "G2.pbp", pspProductID: "ULUS10041")
        try Data("iso".utf8).write(to: paths.gameROMURL(forRelativePath: iso.relativePath))

        let result = try GameArtifactCleanup.removeArtifacts(for: iso, paths: paths, otherGames: [pbp], fileManager: fm)

        XCTAssertTrue(result.retainedPSPSavedata)
        XCTAssertTrue(fm.fileExists(atPath: folder.path))
    }

    /// PSP save folder validator accepts suffixed and hyphenated IDs and rejects spaces or unrelated prefixes.
    func testPSPSaveFolderOwnership() {
        XCTAssertTrue(SaveGameImporter.isValidPSPSaveFolderName("ULUS10041DATA00"))
        XCTAssertTrue(SaveGameImporter.isValidPSPSaveFolderName("UCUS98648PROFILE00"))
        XCTAssertTrue(SaveGameImporter.isValidPSPSaveFolderName("ULUS10041"))
        XCTAssertFalse(SaveGameImporter.isValidPSPSaveFolderName("SAVEDATA"))
        // Real save names use '-' (Gran Turismo: UCUS98632-GAMEDAT), not spaces.
        XCTAssertTrue(SaveGameImporter.isValidPSPSaveFolderName("UCUS98632-GAMEDAT"))
        XCTAssertFalse(SaveGameImporter.isValidPSPSaveFolderName("ULUS10041DATA 00"))
        XCTAssertTrue(SaveGameImporter.pspSaveFolder("ULUS10041DATA00", belongsTo: "ULUS10041"))
        XCTAssertFalse(SaveGameImporter.pspSaveFolder("ULUS10042DATA00", belongsTo: "ULUS10041"))
    }

    /// PSP save import accepts a suffixed folder for the matching game and rejects it for another product ID.
    func testPSPImportAcceptsSuffixedSaveFolderForMatchingGame() throws {
        let paths = SavePaths(fileManager: fm, documentsURL: root)
        try paths.ensureDirectories(fileManager: fm)
        let folder = root.appendingPathComponent("ULUS10041DATA00", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("SFO".utf8).write(to: folder.appendingPathComponent("PARAM.SFO"))
        let game = LibraryGame(displayName: "G", systemID: .psp, relativePath: "G.iso", pspProductID: "ULUS10041")

        let plan = try SaveGameImporter().planImport(from: folder, for: game, paths: paths, fileManager: fm)
        XCTAssertTrue(plan.destinationURL.path.hasSuffix("/SAVEDATA/ULUS10041DATA00"))

        let other = LibraryGame(displayName: "O", systemID: .psp, relativePath: "O.iso", pspProductID: "ULUS10042")
        XCTAssertThrowsError(try SaveGameImporter().planImport(from: folder, for: other, paths: paths, fileManager: fm)) { error in
            XCTAssertEqual(error as? SaveGameImportError, .pspTitleMismatch(expected: "ULUS10042", imported: "ULUS10041DATA00"))
        }
    }

    // MARK: - Malformed ISO directory sizes (5)

    /// Oversized ISO 9660 directory records are safely rejected by both ID and cover extractors.
    func testISOWithOversizedDirectoryIsRejected() throws {
        let sfo = DiscImageFixtures.makeParamSFO(discID: "ULUS-10041")
        let good = root.appendingPathComponent("good.iso")
        try DiscImageFixtures.makeISO(sfo: sfo, pspGameDirectorySize: 2048, sectors: 24).write(to: good)
        let bad = root.appendingPathComponent("bad.iso")
        try DiscImageFixtures.makeISO(sfo: sfo, pspGameDirectorySize: 0xFFFF_0000, sectors: 24).write(to: bad)

        XCTAssertEqual(PSPProductIDExtractor.extract(from: good), .found("ULUS10041"))
        XCTAssertEqual(PSPProductIDExtractor.extract(from: bad), .notFound)
        XCTAssertNil(CoverArtExtractor.extractImageData(from: bad, system: .psp))
    }

    // MARK: - App data leaves Documents (9)

    /// Legacy library.json, Covers, and Cache migrate out of Documents into Application Support while leaving Games and Saves in place.
    func testLegacyLibraryCoversAndCacheMoveOutOfDocuments() throws {
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let support = root.appendingPathComponent("Support", isDirectory: true)
        try fm.createDirectory(at: documents.appendingPathComponent("Games"), withIntermediateDirectories: true)
        try Data("rom".utf8).write(to: documents.appendingPathComponent("Games/Zelda.gba"))
        let game = LibraryGame(displayName: "Zelda", systemID: .gba, relativePath: "Zelda.gba")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([game]).write(to: documents.appendingPathComponent("library.json"))
        try fm.createDirectory(at: documents.appendingPathComponent("Covers"), withIntermediateDirectories: true)
        try Data([0xDD]).write(to: documents.appendingPathComponent("Covers/\(game.id.uuidString).jpg"))
        try fm.createDirectory(at: documents.appendingPathComponent("Cache/psp"), withIntermediateDirectories: true)
        try Data([0xEE]).write(to: documents.appendingPathComponent("Cache/psp/shader.bin"))

        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: documents, supportDirectoryURL: support)

        XCTAssertEqual(store.games.map(\.id), [game.id])
        XCTAssertNil(store.libraryLoadFailureMessage)
        XCTAssertEqual(store.libraryFileURL.deletingLastPathComponent().standardizedFileURL, support.standardizedFileURL)
        XCTAssertFalse(fm.fileExists(atPath: documents.appendingPathComponent("library.json").path))
        XCTAssertFalse(fm.fileExists(atPath: documents.appendingPathComponent("Covers").path))
        XCTAssertFalse(fm.fileExists(atPath: documents.appendingPathComponent("Cache").path))
        XCTAssertTrue(fm.fileExists(atPath: support.appendingPathComponent("Covers/\(game.id.uuidString).jpg").path))
        XCTAssertTrue(fm.fileExists(atPath: support.appendingPathComponent("Cache/psp/shader.bin").path))
        XCTAssertTrue(fm.fileExists(atPath: documents.appendingPathComponent("Games/Zelda.gba").path))
        XCTAssertTrue(fm.fileExists(atPath: documents.appendingPathComponent("Saves").path))

        let covers = CoverArtStore(fileManager: fm, documentsDirectoryURL: documents, supportDirectoryURL: support)
        XCTAssertTrue(covers.hasCover(forGameID: game.id))
    }

    /// Migration leaves an existing Application Support library.json untouched.
    func testMigrationDoesNotOverwriteExistingSupportLibrary() throws {
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let support = root.appendingPathComponent("Support", isDirectory: true)
        try fm.createDirectory(at: documents, withIntermediateDirectories: true)
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: documents.appendingPathComponent("library.json"))
        try Data("[]".utf8).write(to: support.appendingPathComponent("library.json"))

        let paths = SavePaths(fileManager: fm, documentsURL: documents, supportURL: support)
        try paths.migrateAppDataOutOfDocuments(fileManager: fm)

        XCTAssertEqual(try Data(contentsOf: support.appendingPathComponent("library.json")), Data("[]".utf8))
        XCTAssertTrue(fm.fileExists(atPath: documents.appendingPathComponent("library.json").path))
    }

    // MARK: - Duplicates and corrupt library (10)

    /// Re-importing an identical ROM (same path or renamed copy) is skipped as a duplicate.
    func testReimportingSameFileIsSkippedAsDuplicate() throws {
        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        let source = try inboxFile("Zelda.gba", "same-bytes")
        XCTAssertEqual(try store.importFiles(from: [source]).count, 1)

        let again = try store.importSummary(from: [source])
        XCTAssertTrue(again.added.isEmpty)
        XCTAssertEqual(again.duplicates, ["Zelda.gba"])

        // Same bytes under another name: caught by the head/tail fingerprint.
        let renamed = try store.importSummary(from: [inboxFile("Zelda (copy).gba", "same-bytes")])
        XCTAssertTrue(renamed.added.isEmpty)
        XCTAssertEqual(renamed.duplicates, ["Zelda (copy).gba"])

        XCTAssertEqual(store.games.count, 1)
        let files = try fm.contentsOfDirectory(atPath: store.gamesDirectoryURL.path).filter { !$0.hasPrefix(".") }
        XCTAssertEqual(files, ["Zelda.gba"])
    }

    /// Importing a different ROM with the same filename adds it under a unique suffix.
    func testSameNameDifferentContentIsNotADuplicate() throws {
        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        _ = try store.importFiles(from: [inboxFile("Zelda.gba", "version-one")])
        let second = try store.importSummary(from: [inboxFile("Zelda.gba", "version-two!")])
        XCTAssertEqual(second.added.map(\.relativePath), ["Zelda-1.gba"])
        XCTAssertTrue(second.duplicates.isEmpty)
    }

    /// A corrupt library.json surfaces a load failure and is backed up before the next write overwrites it.
    func testCorruptLibraryIsBackedUpBeforeNextSave() throws {
        let paths = SavePaths(fileManager: fm, documentsURL: root)
        try fm.createDirectory(at: paths.supportURL, withIntermediateDirectories: true)
        let corrupt = Data("{ not valid json".utf8)
        try corrupt.write(to: paths.libraryFileURL)

        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        XCTAssertNotNil(store.libraryLoadFailureMessage)
        let backup = try XCTUnwrap(store.corruptLibraryBackupURL)
        XCTAssertTrue(backup.lastPathComponent.hasPrefix("library.json.corrupt-"))

        _ = try store.importFiles(from: [inboxFile("Zelda.gba")])

        XCTAssertEqual(try Data(contentsOf: backup), corrupt)
        XCTAssertNotEqual(try Data(contentsOf: paths.libraryFileURL), corrupt)
    }
}
