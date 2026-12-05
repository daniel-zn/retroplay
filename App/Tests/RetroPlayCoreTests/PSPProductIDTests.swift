// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

final class PSPProductIDTests: SaveImportTestCase {
    // MARK: - PARAM.SFO / normalization

    /// PARAM.SFO parser extracts and normalizes a hyphenated DISC_ID.
    func testParamSFOParsesDiscID() {
        let sfo = DiscImageFixtures.makeParamSFO(discID: "ULUS-12345")
        XCTAssertEqual(PSPParamSFO.discID(from: sfo), "ULUS12345")
    }

    /// PARAM.SFO bytes handed over as a slice of a larger Data (non-zero startIndex) parse the same and never trap (invariant D9).
    func testParamSFOParsesSlicedData() {
        let sfo = DiscImageFixtures.makeParamSFO(discID: "ULUS-12345")
        let padded = Data(repeating: 0xEE, count: 37) + sfo + Data(repeating: 0xEE, count: 5)
        let slice = padded[37..<(37 + sfo.count)]
        XCTAssertNotEqual(slice.startIndex, 0)
        XCTAssertEqual(PSPParamSFO.discID(from: slice), "ULUS12345")
    }

    /// Product ID normalizer trims whitespace, uppercases, strips hyphens, and rejects invalid strings.
    func testProductIDNormalizerUppercasesAndStripsHyphen() {
        XCTAssertEqual(PSPProductIDNormalizer.normalize("ulus-12345"), "ULUS12345")
        XCTAssertEqual(PSPProductIDNormalizer.normalize("  ULUS12345  "), "ULUS12345")
        XCTAssertNil(PSPProductIDNormalizer.normalize("not-a-valid-id"))
    }

    /// Legacy library JSON without pspProductID decodes cleanly with nil product ID.
    func testLibraryGameDecodesWithoutPSPProductIDField() throws {
        let json = """
        [{"id":"A1B2C3D4-E5F6-7890-ABCD-EF1234567890","displayName":"Legacy PSP","systemID":"psp","relativePath":"Game.iso","dateAdded":"2024-01-01T00:00:00Z"}]
        """.data(using: .utf8)!
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let games = try decoder.decode([LibraryGame].self, from: json)
        XCTAssertEqual(games.count, 1)
        XCTAssertNil(games[0].pspProductID)
    }

    /// LibraryGame normalizes pspProductID on init and round-trips through JSON.
    func testLibraryGameEncodesNormalizedPSPProductID() throws {
        let game = LibraryGame(displayName: "Test", systemID: .psp, relativePath: "Game.iso", pspProductID: "ulus-12345")
        XCTAssertEqual(game.pspProductID, "ULUS12345")

        let data = try JSONEncoder().encode([game])
        let decoded = try JSONDecoder().decode([LibraryGame].self, from: data)
        XCTAssertEqual(decoded[0].pspProductID, "ULUS12345")
    }

    // MARK: - PBP / ISO / CSO extraction

    /// PBP extractor reads the embedded PARAM.SFO product ID.
    func testPBPExtractorReadsEmbeddedProductID() throws {
        let pbpURL = root.appendingPathComponent("Game.pbp")
        try DiscImageFixtures.makePBP(sfo: DiscImageFixtures.makeParamSFO(discID: "ULUS-99999")).write(to: pbpURL)
        XCTAssertEqual(PSPProductIDExtractor.extract(from: pbpURL), .found("ULUS99999"))
    }

    /// A CSO (deflated 2 KB blocks with one block stored raw) gives the same PARAM.SFO ID as its ISO.
    func testCSOExtractorReadsEmbeddedProductID() throws {
        let iso = DiscImageFixtures.makeISO(sfo: DiscImageFixtures.makeParamSFO(discID: "UCUS-98744"))
        let isoURL = root.appendingPathComponent("Game.iso")
        try iso.write(to: isoURL)
        XCTAssertEqual(PSPProductIDExtractor.extract(from: isoURL), .found("UCUS98744"))
        for align: UInt8 in [0, 2] {
            let csoURL = root.appendingPathComponent("Game-\(align).cso")
            try DiscImageFixtures.makeCSO(iso, align: align, storedBlocks: [21]).write(to: csoURL)
            XCTAssertEqual(PSPProductIDExtractor.extract(from: csoURL), .found("UCUS98744"), "align \(align)")
        }
    }

    /// CHD files report unsupportedFormat rather than silently returning notFound.
    func testCHDReportsUnsupportedFormat() {
        let url = URL(fileURLWithPath: "/tmp/example.chd")
        guard case .unsupportedFormat(let reason) = PSPProductIDExtractor.extract(from: url) else {
            return XCTFail("expected unsupportedFormat")
        }
        XCTAssertTrue(reason.contains("chd"))
    }

    /// A save picked for a game whose ID can't be read is placed with a warning that it couldn't be checked.
    func testPSPImportForGameWithUnknownIDWarnsItWasNotChecked() throws {
        let folder = try makeSavedataFolder(named: "UCES01264SAVE00")
        let game = LibraryGame(displayName: "Game", systemID: .psp, relativePath: "Game.chd")
        let plan = try SaveGameImporter().planImport(from: folder, for: game, paths: paths, fileManager: fm)
        XCTAssertTrue(plan.destinationURL.path.hasSuffix("/psp-memstick/PSP/SAVEDATA/UCES01264SAVE00"))
        let warning = try XCTUnwrap(plan.warning)
        XCTAssertTrue(warning.contains("UCES01264SAVE00") && warning.contains("couldn't check"), warning)
    }

    // MARK: - ROM ownership & save import matching

    /// ROM ownership validation rejects a ROM whose embedded product ID differs from the library entry.
    func testROMOwnershipRejectsTitleMismatch() throws {
        let pbpURL = root.appendingPathComponent("Other.pbp")
        try DiscImageFixtures.makePBP(sfo: DiscImageFixtures.makeParamSFO(discID: "ULUS-11111")).write(to: pbpURL)
        let game = LibraryGame(displayName: "Mine", systemID: .psp, relativePath: "Mine.pbp", pspProductID: "ULUS99999")

        XCTAssertThrowsError(try PSPROMOwnership.validate(romURL: pbpURL, game: game)) { error in
            guard case .romLoadFailed(let message) = error as? EmulatorCoreError else {
                return XCTFail("expected romLoadFailed")
            }
            XCTAssertTrue(message.contains("ULUS11111") && message.contains("ULUS99999"))
        }
    }

    /// PSP save import rejects a save folder whose product ID does not match the game.
    func testPSPImportRejectsTitleMismatch() throws {
        let folder = try write("ULUS11111/PARAM.SFO", data: DiscImageFixtures.makeParamSFO(discID: "ULUS-11111")).deletingLastPathComponent()
        let game = psp("Game", "ULUS99999")

        XCTAssertThrowsError(try SaveGameImporter().planImport(from: folder, for: game, paths: paths, fileManager: fm)) { error in
            XCTAssertEqual(error as? SaveGameImportError, .pspTitleMismatch(expected: "ULUS99999", imported: "ULUS11111"))
        }
    }

    /// PSP save import accepts a save folder matching the game's known product ID.
    func testPSPImportAllowsMatchWhenProductIDKnown() throws {
        let folder = try write("ULUS12345/PARAM.SFO", data: DiscImageFixtures.makeParamSFO(discID: "ULUS-12345")).deletingLastPathComponent()
        let plan = try SaveGameImporter().planImport(from: folder, for: psp("Game", "ULUS12345"), paths: paths, fileManager: fm)
        XCTAssertTrue(plan.destinationURL.path.hasSuffix("/SAVEDATA/ULUS12345"))
    }

    // MARK: - Cleanup ownership & inventory

    /// Cleanup removes only the deleted game's SAVEDATA folder and leaves other titles intact.
    func testCleanupDeletesOnlyExactSavedataFolder() throws {
        let mine = try write("ULUS11111/PARAM.SFO", data: Data("mine".utf8), under: paths.pspSavedataDirectory).deletingLastPathComponent()
        let other = try write("ULUS22222/PARAM.SFO", data: Data("other".utf8), under: paths.pspSavedataDirectory).deletingLastPathComponent()
        try Data("iso".utf8).write(to: paths.gameROMURL(forRelativePath: "Game.iso"))

        let result = try GameArtifactCleanup.removeArtifacts(for: psp("Game", "ULUS11111"), paths: paths, fileManager: fm)
        XCTAssertEqual(result, .complete)
        XCTAssertFalse(fm.fileExists(atPath: mine.path))
        XCTAssertTrue(fm.fileExists(atPath: other.path))
    }

    /// Cleanup retains SAVEDATA with a reason when the deleted PSP game has no known product ID.
    func testCleanupRetainsSavedataWhenProductIDUnknown() throws {
        let savedata = try write("ULUS12345/PARAM.SFO", data: Data("save".utf8), under: paths.pspSavedataDirectory).deletingLastPathComponent()
        try Data("iso".utf8).write(to: paths.gameROMURL(forRelativePath: "Game.iso"))

        let game = LibraryGame(displayName: "Game", systemID: .psp, relativePath: "Game.iso")
        let result = try GameArtifactCleanup.removeArtifacts(for: game, paths: paths, fileManager: fm)
        XCTAssertTrue(result.retainedPSPSavedata)
        XCTAssertNotNil(result.retainedPSPSavedataReason)
        XCTAssertTrue(fm.fileExists(atPath: savedata.path))
    }

    /// SAVEDATA inventory maps owned slots, flags orphan folders, and lists games missing saves.
    func testSavedataInventoryMapsOwnership() throws {
        for name in ["ULUS11111", "ULUS99999"] {
            try fm.createDirectory(at: paths.pspSavedataDirectory.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let known = psp("Known", "ULUS11111")
        let missing = psp("Missing", "ULUS22222")

        let inventory = try PSPSavedataInventory.scan(games: [known, missing], paths: paths, fileManager: fm)
        XCTAssertEqual(inventory.slots.map(\.productID), ["ULUS11111", "ULUS99999"])
        XCTAssertEqual(inventory.unownedProductIDs, ["ULUS99999"])
        XCTAssertEqual(inventory.gamesMissingSavedata, [missing.id])
    }

    /// SAVEDATA inventory attributes suffixed slot folders to their owning product ID.
    func testSavedataInventoryListsSuffixedFoldersForOwningGame() throws {
        for name in ["ULUS10041DATA00", "ULUS10041DATA01", "ULES00151SAVE", "SAVEDATA"] {
            try fm.createDirectory(at: paths.pspSavedataDirectory.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let owner = psp("Owner", "ULUS10041")
        let other = psp("Other", "ULUS10042")

        let inventory = try PSPSavedataInventory.scan(games: [owner, other], paths: paths, fileManager: fm)
        XCTAssertEqual(inventory.slots.map(\.folderName), ["ULES00151SAVE", "ULUS10041DATA00", "ULUS10041DATA01"])
        XCTAssertEqual(inventory.slots.map(\.productID), ["ULES00151", "ULUS10041", "ULUS10041"])
        XCTAssertEqual(inventory.unownedProductIDs, ["ULES00151SAVE"])
        XCTAssertEqual(inventory.gamesMissingSavedata, [other.id])
    }

    /// A normalized product ID is only ever ASCII [A-Z0-9]: other scripts' digits, "ß" and a trailing newline are rejected (invariant D1).
    func testNormalizerAcceptsOnlyASCIIIDs() {
        XCTAssertEqual(PSPProductIDNormalizer.normalize(" ulus-10041\n"), "ULUS10041")
        XCTAssertNil(PSPProductIDNormalizer.normalize("UCUß10041"))
        XCTAssertNil(PSPProductIDNormalizer.normalize("ULUS10041\u{0660}\u{0661}"))
        XCTAssertFalse(SaveGameImporter.isValidPSPGameID("ULUS10041\n"))
        XCTAssertFalse(SaveGameImporter.isValidPSPSaveFolderName("ULUS10041DATA00\n"))
        for raw in ["ULUS10041", "npuh10001", "UCUS-98648"] {
            let once = PSPProductIDNormalizer.normalize(raw)
            XCTAssertNotNil(once)
            XCTAssertEqual(once.flatMap(PSPProductIDNormalizer.normalize), once)
        }
    }

    /// A SAVEDATA folder belongs to the longest library ID it matches, so deleting ULUS10041 keeps ULUS1004101's folder (invariant D3).
    func testSaveFolderBelongsToLongestMatchingID() throws {
        XCTAssertEqual(SaveGameImporter.pspSaveFolderOwner("ULUS1004101", among: ["ULUS10041", "ULUS1004101"]), "ULUS1004101")
        XCTAssertEqual(SaveGameImporter.pspSaveFolderOwner("ULUS10041DATA00", among: ["ULUS10041", "ULUS1004101"]), "ULUS10041")

        for name in ["ULUS10041DATA00", "ULUS1004101"] {
            try fm.createDirectory(at: paths.pspSavedataDirectory.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let short = psp("A", "ULUS10041")
        let long = psp("B", "ULUS1004101")

        let inventory = try PSPSavedataInventory.scan(games: [short, long], paths: paths, fileManager: fm)
        XCTAssertEqual(inventory.slots.map(\.folderName), ["ULUS1004101", "ULUS10041DATA00"])
        XCTAssertEqual(inventory.slots.map(\.productID), ["ULUS1004101", "ULUS10041"])
        XCTAssertEqual(inventory.gamesMissingSavedata, [])

        try GameArtifactCleanup.removeArtifacts(for: short, paths: paths, otherGames: [long], fileManager: fm)
        XCTAssertFalse(fm.fileExists(atPath: paths.pspSavedataDirectory.appendingPathComponent("ULUS10041DATA00").path))
        XCTAssertTrue(fm.fileExists(atPath: paths.pspSavedataDirectory.appendingPathComponent("ULUS1004101").path))
    }

    private func makeSavedataFolder(named name: String) throws -> URL {
        let folder = pick.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try DiscImageFixtures.makeParamSFO(discID: String(name.prefix(9))).write(to: folder.appendingPathComponent("PARAM.SFO"))
        try Data(repeating: 0xA5, count: 64 * 1024).write(to: folder.appendingPathComponent("DATA.BIN"))
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: folder.appendingPathComponent("ICON0.PNG"))
        return folder
    }
}
