// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// Single-game battery save and PSP SAVEDATA import planning, validation, and atomic commit.
final class SaveGameImporterTests: SaveImportTestCase {
    private let importer = SaveGameImporter()

    private func sampleGame(system: SystemID, name: String) -> LibraryGame {
        let ext = system.fileExtensions.sorted().first ?? "rom"
        return LibraryGame(displayName: name, systemID: system, relativePath: "\(name).\(ext)")
    }

    /// Save-state files are rejected by single-game battery save import.
    func testRejectsSaveStateExtension() throws {
        let state = try write("Pokemon.slot0.state", data: Data([0x01]))
        XCTAssertThrowsError(try importer.planImport(from: state, for: sampleGame(system: .gba, name: "Pokemon"), paths: paths)) { error in
            XCTAssertEqual(error as? SaveGameImportError, .saveStateNotImportable)
        }
    }

    /// Importing a GBA .srm renames it to the core's .sav destination and writes the file.
    func testGBAImportRenamesMatchingSRMToSAVDestination() throws {
        let source = try write("Zelda.srm", size: 32_768)
        let plan = try importer.planImport(from: source, for: sampleGame(system: .gba, name: "Zelda"), paths: paths, fileManager: fm)
        XCTAssertTrue(plan.destinationURL.path.hasSuffix("/Saves/Zelda.sav"))
        XCTAssertFalse(plan.replacesExisting)
        try importer.commitImport(plan: plan, from: source, overwrite: false, fileManager: fm)
        XCTAssertTrue(fm.fileExists(atPath: plan.destinationURL.path))
    }

    /// N64 single-file import rejects .srm files that are not 290 KiB.
    func testN64Requires290KiBSRM() throws {
        let bad = try write("Mario.srm", size: 512)
        XCTAssertThrowsError(try importer.planImport(from: bad, for: sampleGame(system: .n64, name: "Mario"), paths: paths, fileManager: fm)) { error in
            guard case .invalidSize(let system, let bytes) = error as? SaveGameImportError else {
                return XCTFail("expected invalidSize, got \(error)")
            }
            XCTAssertEqual(system, .n64)
            XCTAssertEqual(bytes, 512)
        }
    }

    /// PSP SAVEDATA folder import requires PARAM.SFO inside the picked folder.
    func testPSPSavedataFolderRequiresPARAMSFO() throws {
        let folder = try pspSave("ULUS12345", param: false)
        XCTAssertThrowsError(try importer.planImport(from: folder, for: sampleGame(system: .psp, name: "Game"), paths: paths, fileManager: fm)) { error in
            XCTAssertEqual(error as? SaveGameImportError, .missingPSPMetadata)
        }
    }

    /// A valid PSP SAVEDATA folder copies into the memstick PSP/SAVEDATA tree.
    func testPSPSavedataFolderCopiesIntoMemstickTree() throws {
        let folder = try pspSave("ULUS12345")
        let plan = try importer.planImport(from: folder, for: sampleGame(system: .psp, name: "Game"), paths: paths, fileManager: fm)
        XCTAssertTrue(plan.destinationURL.path.hasSuffix("/Saves/psp-memstick/PSP/SAVEDATA/ULUS12345"))
        try importer.commitImport(plan: plan, from: folder, overwrite: false, fileManager: fm)
        XCTAssertTrue(fm.fileExists(atPath: plan.destinationURL.appendingPathComponent("PARAM.SFO").path))
    }

    /// A failed overwrite commit leaves the existing battery save untouched.
    func testFailedOverwritePreservesExistingSave() throws {
        let dest = paths.sramURL(forRelativeROMPath: "Zelda.gba")
        let original = Data([0xAA, 0xBB, 0xCC])
        try original.write(to: dest)
        let source = try write("Zelda.sav", size: 32_768)
        let plan = try importer.planImport(from: source, for: sampleGame(system: .gba, name: "Zelda"), paths: paths, fileManager: fm)
        let missing = root.appendingPathComponent("missing-\(UUID().uuidString).sav")
        XCTAssertThrowsError(try importer.commitImport(plan: plan, from: missing, overwrite: true, fileManager: fm))
        XCTAssertEqual(try Data(contentsOf: dest), original)
    }

    /// Replacing an existing save fails unless overwrite is explicitly confirmed.
    func testOverwriteRequiresExplicitConfirmation() throws {
        try Data([0xAA]).write(to: paths.sramURL(forRelativeROMPath: "Zelda.gba"))
        let source = try write("Zelda.sav", size: 32_768)
        let plan = try importer.planImport(from: source, for: sampleGame(system: .gba, name: "Zelda"), paths: paths, fileManager: fm)
        XCTAssertTrue(plan.replacesExisting)
        XCTAssertThrowsError(try importer.commitImport(plan: plan, from: source, overwrite: false, fileManager: fm)) { error in
            guard case .destinationExists = error as? SaveGameImportError else { return XCTFail("expected destinationExists") }
        }
    }

    /// Nested ROM paths preserve their relative subfolder inside Saves/.
    func testNestedGBAImportUsesRelativeDestination() throws {
        let source = try write("Zelda.sav", size: 32_768)
        let target = LibraryGame(displayName: "Zelda", systemID: .gba, relativePath: "Pocket/Zelda.gba")
        let plan = try importer.planImport(from: source, for: target, paths: paths, fileManager: fm)
        XCTAssertTrue(plan.destinationURL.path.hasSuffix("/Saves/Pocket/Zelda.sav"))
    }

    /// Importing a PSP SAVEDATA folder into a non-PSP game fails with an explicit format error.
    func testRejectsSavedataFolderForNonPSPGame() throws {
        let folder = try pspSave("ULUS12345")
        XCTAssertThrowsError(try importer.planImport(from: folder, for: sampleGame(system: .gba, name: "Zelda"), paths: paths, fileManager: fm)) { error in
            guard case .unsupportedFormat(let detail) = error as? SaveGameImportError else {
                return XCTFail("expected unsupportedFormat, got \(error)")
            }
            XCTAssertTrue(detail.contains("PSP SAVEDATA"))
        }
    }

    /// Single-game battery save import rejects a file whose name does not match the game.
    func testBasenameMismatchIsExplicit() throws {
        let source = try write("WrongName.sav", size: 32_768)
        XCTAssertThrowsError(try importer.planImport(from: source, for: sampleGame(system: .gba, name: "Zelda"), paths: paths, fileManager: fm)) { error in
            XCTAssertEqual(error as? SaveGameImportError, .basenameMismatch(expected: "Zelda", got: "WrongName"))
        }
    }

    /// Picking the parent SAVEDATA folder itself is rejected instead of copying the whole directory.
    func testRejectsSavedataRootDirectory() throws {
        let folder = root.appendingPathComponent("SAVEDATA", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertThrowsError(try importer.planImport(from: folder, for: sampleGame(system: .psp, name: "Game"), paths: paths, fileManager: fm)) { error in
            guard case .unsupportedFormat(let detail) = error as? SaveGameImportError else {
                return XCTFail("expected unsupportedFormat, got \(error)")
            }
            XCTAssertTrue(detail.contains("SAVEDATA"))
        }
    }

    /// Unsafe path traversal and empty folder names are rejected for PSP saves.
    func testPSPImportRejectsUnsafeSavedataFolderNames() {
        XCTAssertFalse(SavePaths.isSafeFileName("../ULUS12345"))
        XCTAssertFalse(SavePaths.isSafeFileName("ULUS/12345"))
        XCTAssertFalse(SavePaths.isSafeFileName(""))
        XCTAssertTrue(SavePaths.isSafeFileName("ULUS12345"))
    }

    /// Overwriting an existing PSP SAVEDATA folder replaces both PARAM.SFO and save data cleanly.
    func testPSPSavedataOverwriteReplacesExistingFolder() throws {
        let existing = paths.pspSavedataDirectory.appendingPathComponent("ULUS12345", isDirectory: true)
        try fm.createDirectory(at: existing, withIntermediateDirectories: true)
        try Data("ORIGINAL".utf8).write(to: existing.appendingPathComponent("PARAM.SFO"))
        try Data("OLD".utf8).write(to: existing.appendingPathComponent("SAVE.BIN"))

        let source = root.appendingPathComponent("ULUS12345", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("NEW-SFO".utf8).write(to: source.appendingPathComponent("PARAM.SFO"))
        try Data("NEW".utf8).write(to: source.appendingPathComponent("SAVE.BIN"))

        let plan = try importer.planImport(from: source, for: sampleGame(system: .psp, name: "Game"), paths: paths, fileManager: fm)
        try importer.commitImport(plan: plan, from: source, overwrite: true, fileManager: fm)
        XCTAssertEqual(try Data(contentsOf: existing.appendingPathComponent("SAVE.BIN")), Data("NEW".utf8))
        XCTAssertEqual(try Data(contentsOf: existing.appendingPathComponent("PARAM.SFO")), Data("NEW-SFO".utf8))
    }

    /// Committing with overwrite replaces the existing battery save bytes in place.
    func testCommitImportOverwritesExistingBatterySave() throws {
        let source = try write("Zelda.sav", size: 32_768, fill: 0xAB)
        let plan = try importer.planImport(from: source, for: sampleGame(system: .gba, name: "Zelda"), paths: paths, fileManager: fm)
        try Data(repeating: 0x01, count: 32_768).write(to: plan.destinationURL)
        try importer.commitImport(plan: plan, from: source, overwrite: true, fileManager: fm)
        XCTAssertEqual(try Data(contentsOf: plan.destinationURL), Data(repeating: 0xAB, count: 32_768))
    }
}
