// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

@MainActor
final class LibraryStoreLoadTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var documents: URL!
    private var support: URL!

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("rp-load-\(UUID().uuidString)", isDirectory: true)
        documents = root.appendingPathComponent("Documents", isDirectory: true)
        support = root.appendingPathComponent("Support", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    private func writeLibrary(_ games: [LibraryGame]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try encoder.encode(games).write(to: support.appendingPathComponent("library.json"))
    }

    /// Corrupt library.json leaves the game list empty and surfaces a load failure message.
    func testCorruptLibraryJSONSurfacesLoadFailure() throws {
        try Data("{ not valid json".utf8).write(to: root.appendingPathComponent("library.json"))
        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        XCTAssertTrue(store.games.isEmpty)
        XCTAssertNotNil(store.libraryLoadFailureMessage)
    }

    /// One row this build can't decode (a system from a newer build) loads the other rows and is written back unchanged (invariant P1).
    func testUnreadableRowKeepsOtherRowsAndSurvivesSave() throws {
        let goodID = UUID(), futureID = UUID()
        let json = """
        [
          {"id":"\(goodID.uuidString)","displayName":"Good","systemID":"gba","relativePath":"Good.gba","dateAdded":"2026-01-01T00:00:00Z"},
          {"id":"\(futureID.uuidString)","displayName":"Future","systemID":"gb","relativePath":"Future.gb","dateAdded":"2026-01-02T00:00:00Z"}
        ]
        """
        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        try Data(json.utf8).write(to: store.libraryFileURL)
        store.load()

        XCTAssertEqual(store.games.map(\.id), [goodID])
        XCTAssertNil(store.libraryLoadFailureMessage)

        try store.save()
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.libraryFileURL)) as? [[String: Any]])
        XCTAssertEqual(Set(saved.compactMap { $0["id"] as? String }), [goodID.uuidString, futureID.uuidString])
        XCTAssertEqual(saved.first { $0["id"] as? String == futureID.uuidString }?["systemID"] as? String, "gb")
    }

    /// Missing library.json initializes an empty store with no load failure message.
    func testMissingLibraryClearsLoadFailure() {
        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        XCTAssertTrue(store.games.isEmpty)
        XCTAssertNil(store.libraryLoadFailureMessage)
    }

    /// Imported games persist cleanly and reload without load failures.
    func testValidLibraryLoadsWithoutFailure() throws {
        let inbox = root.appendingPathComponent("inbox.gba")
        try Data("not-a-copyrighted-rom".utf8).write(to: inbox)

        let importer = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        _ = try importer.importFiles(from: [inbox])
        XCTAssertEqual(importer.games.count, 1)
        XCTAssertNil(importer.libraryLoadFailureMessage)

        let reloaded = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        XCTAssertEqual(reloaded.games.count, 1)
        XCTAssertNil(reloaded.libraryLoadFailureMessage)
    }

    /// A failed library save during import rolls back the staged ROM file.
    func testPartialImportRollbackRemovesStagedROM() throws {
        let inbox = root.appendingPathComponent("rollback.gba")
        try Data("not-a-copyrighted-rom".utf8).write(to: inbox)
        try fm.createDirectory(at: root.appendingPathComponent("library.json"), withIntermediateDirectories: true)

        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        XCTAssertThrowsError(try store.importFiles(from: [inbox]))
        XCTAssertTrue(store.games.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: store.gamesDirectoryURL.appendingPathComponent("rollback.gba").path))
    }

    /// A PSP game added from a .cso before RetroPlay could read a CSO's ID gets it on the next load and persists it.
    func testLoadReadsMissingIDsOfCSOGames() throws {
        let gamesDir = documents.appendingPathComponent("Games", isDirectory: true)
        try fm.createDirectory(at: gamesDir, withIntermediateDirectories: true)
        let iso = DiscImageFixtures.makeISO(sfo: DiscImageFixtures.makeParamSFO(discID: "UCUS-98744"))
        try DiscImageFixtures.makeCSO(iso, align: 0, storedBlocks: []).write(to: gamesDir.appendingPathComponent("Test Game.cso"))
        try writeLibrary([LibraryGame(displayName: "Test Game", systemID: .psp, relativePath: "Test Game.cso")])

        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: documents, supportDirectoryURL: support)
        XCTAssertEqual(store.games.first?.pspProductID, "UCUS98744")
        let reloaded = LibraryStore(fileManager: fm, documentsDirectoryURL: documents, supportDirectoryURL: support)
        XCTAssertEqual(reloaded.games.first?.pspProductID, "UCUS98744")
    }

    /// Loading cleans raw file-derived display names and persists them while leaving custom names intact.
    func testLoadCleansRawFileDerivedNamesAndKeepsCustomNames() throws {
        let raw = LibraryGame(displayName: "Legend of Zelda, The (USA)", systemID: .gba, relativePath: "Legend of Zelda, The (USA).gba")
        let collided = LibraryGame(displayName: "Mario Kart DS (USA) (En,Fr,Es)", systemID: .nds, relativePath: "Mario Kart DS (USA) (En,Fr,Es)-1.nds")
        let pspCode = LibraryGame(displayName: "ULUS10238 Game Name", systemID: .psp, relativePath: "ULUS10238 Game Name.iso")
        let custom = LibraryGame(displayName: "My Zelda (USA)", systemID: .gba, relativePath: "Zelda (USA).gba")
        let alreadyClean = LibraryGame(displayName: "Tetris", systemID: .gba, relativePath: "Tetris.gba")
        try writeLibrary([raw, collided, pspCode, custom, alreadyClean])

        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: documents, supportDirectoryURL: support)
        let names = Dictionary(uniqueKeysWithValues: store.games.map { ($0.id, $0.displayName) })
        XCTAssertEqual(names[raw.id], "The Legend of Zelda")
        XCTAssertEqual(names[collided.id], "Mario Kart DS")
        XCTAssertEqual(names[pspCode.id], "Game Name")
        XCTAssertEqual(names[custom.id], "My Zelda (USA)")
        XCTAssertEqual(names[alreadyClean.id], "Tetris")

        let reloaded = LibraryStore(fileManager: fm, documentsDirectoryURL: documents, supportDirectoryURL: support)
        XCTAssertEqual(reloaded.games.first { $0.id == raw.id }?.displayName, "The Legend of Zelda")
        XCTAssertEqual(reloaded.games.first { $0.id == custom.id }?.displayName, "My Zelda (USA)")
    }

    /// Legacy display-name cleanup is idempotent and does not rewrite library.json on subsequent loads.
    func testLegacyNameCleanupIsIdempotent() throws {
        try writeLibrary([LibraryGame(displayName: "Metroid (USA) [!]", systemID: .gba, relativePath: "Metroid (USA) [!].gba")])

        let first = LibraryStore(fileManager: fm, documentsDirectoryURL: documents, supportDirectoryURL: support)
        XCTAssertEqual(first.games.map(\.displayName), ["Metroid"])
        let afterFirst = try Data(contentsOf: first.libraryFileURL)

        let second = LibraryStore(fileManager: fm, documentsDirectoryURL: documents, supportDirectoryURL: support)
        XCTAssertEqual(second.games.map(\.displayName), ["Metroid"])
        XCTAssertEqual(try Data(contentsOf: second.libraryFileURL), afterFirst)

        var games = second.games
        XCTAssertFalse(LibraryStore.cleanLegacyDisplayNames(&games))
        XCTAssertEqual(games, second.games)
    }

    /// Legacy name cleanup matches import naming for collided suffixes, numbered titles, and user renames.
    func testLegacyNameCleanupMatchesImportNaming() {
        let clash = LibraryGame(displayName: "Game", systemID: .nds, relativePath: "Game-1.nds")
        XCTAssertNil(LibraryStore.cleanedLegacyDisplayName(for: clash))
        let dashed = LibraryGame(displayName: "Game-2 (USA)", systemID: .nds, relativePath: "Game-2 (USA).nds")
        XCTAssertEqual(LibraryStore.cleanedLegacyDisplayName(for: dashed), "Game-2")
        let renamed = LibraryGame(displayName: "Game (USA)-1", systemID: .nds, relativePath: "Game (USA)-2.nds")
        XCTAssertNil(LibraryStore.cleanedLegacyDisplayName(for: renamed))
    }
}
