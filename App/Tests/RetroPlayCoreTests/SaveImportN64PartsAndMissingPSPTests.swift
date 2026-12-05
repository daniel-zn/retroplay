// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// Loose N64 saves (.eep, .mpk, .sra, .fla) merged into the game's combined save, region by
/// region, in the core's byte order; and PSP saves for games not in the library kept under
/// their own names.
final class SaveImportN64PartsAndMissingPSPTests: SaveImportTestCase {
    private let mario = LibraryGame(displayName: "Super Mario 64", systemID: .n64, relativePath: "Super Mario 64 (USA).z64")
    private let kart = LibraryGame(displayName: "Mario Kart 64", systemID: .n64, relativePath: "Mario Kart 64 (USA).z64")

    /// Bytes 0, 1, 2... (so a swap or an offset shows), `count` long.
    private func pattern(_ count: Int, seed: UInt8 = 0) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &+ Int(seed)) })
    }

    private func pak(_ fill: UInt8) -> Data {
        var pak = N64CombinedSave.formattedPak(serial: [1, 2, 3, 4, 5, 6])
        pak.replaceSubrange(0x300..<0x400, with: Data(repeating: fill, count: 0x100))
        return pak
    }

    private func region(_ data: Data, _ region: N64CombinedSave.Region) -> Data {
        data.subdata(in: region.offset..<region.offset + region.length)
    }

    // MARK: Layout and formatting

    /// Combined N64 save offsets match Mupen64Plus-Next's libretro save memory layout.
    func testTheLayoutIsTheCoresSaveMemory() {
        XCTAssertEqual(N64CombinedSave.size, SaveFormat.n64CombinedSRMSize)
        XCTAssertEqual(N64CombinedSave.Region.eeprom.offset, 0)
        XCTAssertEqual(N64CombinedSave.Region.controllerPak(1).offset, 0x800)
        XCTAssertEqual(N64CombinedSave.Region.controllerPak(4).offset, 0x800 + 3 * 0x8000)
        XCTAssertEqual(N64CombinedSave.Region.sram.offset, 0x20800)
        XCTAssertEqual(N64CombinedSave.Region.flashRAM.offset, 0x28800)
    }

    /// A blank N64 combined save fills EEPROM/SRAM/Flash with 0xFF and formats all four Controller Paks.
    func testABlankSaveIsAsTheCoreFormatsIt() {
        let blank = N64CombinedSave.blank()
        XCTAssertEqual(blank.count, N64CombinedSave.size)
        XCTAssertTrue(region(blank, .eeprom).allSatisfy { $0 == 0xFF })
        XCTAssertTrue(region(blank, .sram).allSatisfy { $0 == 0xFF })
        XCTAssertTrue(region(blank, .flashRAM).allSatisfy { $0 == 0xFF })
        for index in 1...4 {
            let pak = region(blank, .controllerPak(index))
            XCTAssertTrue(N64CombinedSave.isFormattedPak(pak), "pak \(index)")
            XCTAssertEqual(pak[0x100 + 10], 0x00); XCTAssertEqual(pak[0x100 + 11], 0x03)
            XCTAssertEqual(pak.subdata(in: 0x100..<0x200), pak.subdata(in: 0x200..<0x300))
            for block in [3, 4, 6] { XCTAssertEqual(pak.subdata(in: block * 32..<block * 32 + 32), pak.subdata(in: 32..<64)) }
        }
    }

    // MARK: Each loose type

    /// 4 Kbit and 16 Kbit N64 EEPROM files copy verbatim while invalid sizes throw.
    func testEEPROMOf4And16KbitIsCopiedAsIs() throws {
        for size in [512, 2048] {
            let parts = try N64CombinedSave.parts(extension: "eep", data: pattern(size), name: "Mario", folders: [])
            XCTAssertEqual(parts.map(\.region), [.eeprom])
            XCTAssertEqual(parts[0].bytes, pattern(size))
        }
        XCTAssertThrowsError(try N64CombinedSave.parts(extension: "eep", data: pattern(1000), name: "Mario", folders: []))
    }

    /// Controller Pak files keep canonical order and unswap word-swapped paks into the named slot.
    func testAControllerPakIsKeptInItsOrderAndAWordSwappedOneIsTurnedBack() throws {
        let original = pak(0x42)
        let asIs = try N64CombinedSave.parts(extension: "mpk", data: original, name: "Mario Kart 64", folders: [])
        XCTAssertEqual(asIs.map(\.region), [.controllerPak(1)])
        XCTAssertEqual(asIs[0].bytes, original)
        let swapped = try N64CombinedSave.parts(extension: "mpk", data: N64CombinedSave.swappingWords(original), name: "Mario Kart 64_2", folders: [])
        XCTAssertEqual(swapped.map(\.region), [.controllerPak(2)])
        XCTAssertEqual(swapped[0].bytes, original)
    }

    /// Four-pak .mpk bundles import only the formatted paks in order.
    func testAFourPakFileFillsEachFormattedPak() throws {
        var four = Data()
        for fill in [UInt8(1), 2, 3] { four += pak(fill) }
        four += Data(count: N64CombinedSave.pakSize)
        let parts = try N64CombinedSave.parts(extension: "mpk", data: four, name: "Mario Kart 64", folders: [])
        XCTAssertEqual(parts.map(\.region), [.controllerPak(1), .controllerPak(2), .controllerPak(3)])
        XCTAssertEqual(parts[1].bytes, pak(2))
    }

    /// Unformatted Controller Pak files are rejected with notAControllerPak.
    func testAnUnformattedPakIsRefused() {
        XCTAssertThrowsError(try N64CombinedSave.parts(extension: "mpk", data: Data(count: 0x8000), name: "Mario", folders: [])) {
            XCTAssertEqual($0 as? N64CombinedSave.ImportError, .notAControllerPak)
        }
    }

    /// N64 SRAM/FlashRAM keep emulator byte order, word-swap flash-cart dumps, and reject invalid FlashRAM sizes.
    func testSRAMAndFlashRAMFromAnEmulatorAreCopiedAndFromAFlashCartSwapped() throws {
        let sram = pattern(0x8000)
        let emulator = try N64CombinedSave.parts(extension: "sra", data: sram, name: "Zelda", folders: ["Project64", "Save"])
        XCTAssertEqual(emulator[0].bytes, sram)
        XCTAssertNotNil(emulator[0].note, "an assumed byte order is said")
        let cart = try N64CombinedSave.parts(extension: "sra", data: sram, name: "Zelda", folders: ["ED64", "gamedata"])
        XCTAssertEqual(cart[0].bytes, N64CombinedSave.swappingWords(sram))
        XCTAssertNil(cart[0].note)
        XCTAssertEqual(cart[0].bytes.prefix(4), Data([3, 2, 1, 0]))
        let flash = try N64CombinedSave.parts(extension: "fla", data: pattern(0x20000), name: "Zelda", folders: [])
        XCTAssertEqual(flash.map(\.region), [.flashRAM])
        XCTAssertThrowsError(try N64CombinedSave.parts(extension: "fla", data: pattern(0x8000), name: "Zelda", folders: []))
    }

    /// Merging loose N64 parts updates only the supplied regions and preserves all other bytes.
    func testMergingWritesOnlyTheGivenRegions() {
        var existing = N64CombinedSave.blank()
        existing.replaceSubrange(N64CombinedSave.sramOffset..<N64CombinedSave.sramOffset + 4, with: Data([9, 9, 9, 9]))
        let existingPak2 = region(existing, .controllerPak(2))
        let merged = N64CombinedSave.merge([
            .init(region: .eeprom, bytes: pattern(512)),
            .init(region: .controllerPak(1), bytes: pak(7)),
        ], into: existing)
        XCTAssertEqual(merged.count, N64CombinedSave.size)
        XCTAssertEqual(merged.prefix(512), pattern(512))
        XCTAssertTrue(merged.subdata(in: 512..<0x800).allSatisfy { $0 == 0xFF })
        XCTAssertEqual(region(merged, .controllerPak(1)), pak(7))
        XCTAssertEqual(region(merged, .controllerPak(2)), existingPak2)
        XCTAssertEqual(merged.subdata(in: N64CombinedSave.sramOffset..<N64CombinedSave.sramOffset + 4), Data([9, 9, 9, 9]))
    }

    // MARK: Planning and importing

    /// Multiple loose N64 files for one game combine into a single import item listing every added part.
    func testLooseFilesForOneGameAreOneItemSayingWhatTheyAdd() throws {
        try write("saves/Super Mario 64 (USA).eep", data: pattern(512))
        try write("saves/Mario Kart 64 (USA).mpk", data: pak(1))
        try write("saves/Mario Kart 64 (USA)_2.mpk", data: pak(2))
        let batch = plan(games: [mario, kart])
        XCTAssertEqual(batch.items.count, 2, "\(batch.skipped)")
        let kartItem = try XCTUnwrap(item(for: kart, in: batch))
        XCTAssertEqual(kartItem.addedParts, ["Controller Pak 1", "Controller Pak 2"])
        XCTAssertEqual(kartItem.plan.destinationURL, paths.n64SRAMURL(forRelativeROMPath: kart.relativePath))
        XCTAssertEqual(item(for: mario, in: batch)?.addedParts, ["EEPROM"])
        XCTAssertFalse(kartItem.replacesExisting)
    }

    /// Committing a loose N64 part respects replaceExisting and merges only its region into an existing combined save.
    func testImportingMergesIntoTheExistingSaveAndKeepsTheRest() throws {
        let dest = paths.n64SRAMURL(forRelativeROMPath: mario.relativePath)
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        var existing = N64CombinedSave.blank()
        existing.replaceSubrange(N64CombinedSave.flashOffset..<N64CombinedSave.flashOffset + 3, with: Data([5, 6, 7]))
        try existing.write(to: dest)
        try write("Super Mario 64 (USA).eep", data: pattern(2048, seed: 3))

        let batch = plan(games: [mario])
        XCTAssertTrue(try XCTUnwrap(batch.items.first).replacesExisting)
        let kept = LibrarySaveImporter().commit(batch, replaceExisting: false, paths: paths, fileManager: fm)
        XCTAssertEqual(kept.kept.count, 1)
        XCTAssertEqual(try Data(contentsOf: dest), existing)

        let outcome = LibrarySaveImporter().commit(batch, replaceExisting: true, paths: paths, fileManager: fm)
        XCTAssertEqual(outcome.imported.count, 1, "\(outcome.failed)")
        let after = try Data(contentsOf: dest)
        XCTAssertEqual(region(after, .eeprom), pattern(2048, seed: 3))
        XCTAssertEqual(region(after, .flashRAM), region(existing, .flashRAM))
        XCTAssertEqual(region(after, .controllerPak(3)), region(existing, .controllerPak(3)))
    }

    /// Importing a loose N64 save when no combined save exists initializes a blank combined save around it.
    func testImportingWithNoSaveStartsFromABlankOne() throws {
        try write("Super Mario 64 (USA).sra", data: pattern(0x8000))
        let outcome = LibrarySaveImporter().commit(plan(games: [mario]), replaceExisting: true, paths: paths, fileManager: fm)
        XCTAssertEqual(outcome.imported.count, 1, "\(outcome.failed)")
        let saved = try Data(contentsOf: paths.n64SRAMURL(forRelativeROMPath: mario.relativePath))
        XCTAssertEqual(saved.count, N64CombinedSave.size)
        XCTAssertEqual(region(saved, .sram), pattern(0x8000))
        XCTAssertTrue(region(saved, .eeprom).allSatisfy { $0 == 0xFF })
        XCTAssertTrue(N64CombinedSave.isFormattedPak(region(saved, .controllerPak(1))))
    }

    /// Two loose N64 files for the same region keep the newer file and skip the older copy.
    func testTwoFilesForOneRegionUseTheNewer() throws {
        try write("a/Super Mario 64 (USA).eep", data: pattern(512, seed: 1), modified: Date(timeIntervalSince1970: 1_000))
        try write("b/Super Mario 64 (USA).eep", data: pattern(512, seed: 2), modified: Date(timeIntervalSince1970: 2_000))
        let batch = plan(games: [mario])
        XCTAssertEqual(batch.items.first?.n64Parts.first?.bytes, pattern(512, seed: 2))
        XCTAssertTrue(batch.skipped.contains { $0.name.hasPrefix("Pick/a/") || $0.name.contains("a/Super") })
    }

    /// Unmatched or wrong-sized loose N64 files are skipped with clear reasons.
    func testALooseFileForNoGameOrOfTheWrongSizeIsReported() throws {
        try write("Banjo-Kazooie.eep", data: pattern(512))
        try write("Super Mario 64 (USA).sra", data: pattern(100))
        let batch = plan(games: [mario])
        XCTAssertTrue(batch.items.isEmpty)
        XCTAssertTrue(batch.skipped.contains { $0.name.hasSuffix("Banjo-Kazooie.eep") && $0.reason.contains("No N64 game") }, "\(batch.skipped)")
        XCTAssertTrue(batch.skipped.contains { $0.name.hasSuffix(".sra") && $0.reason.contains("32 KiB") }, "\(batch.skipped)")
    }

    // MARK: PSP saves for games not in the library

    /// A PSP save for a game not in the library is installed under its folder name without marking any game fresh.
    func testAPSPSaveForAGameNotInTheLibraryIsKeptUnderItsName() throws {
        try pspSave("PSP/SAVEDATA/ULUS10041SAVE00")
        let batch = plan(games: [mario])
        let item = try XCTUnwrap(batch.forMissingGames.first, "\(batch.skipped)")
        XCTAssertEqual(item.game.displayName, "ULUS10041")
        XCTAssertTrue(item.gameIDs.isEmpty)
        XCTAssertEqual(batch.gameCount, 0)
        XCTAssertTrue(batch.newSaves.isEmpty)
        let outcome = LibrarySaveImporter().commit(batch, replaceExisting: true, paths: paths, fileManager: fm)
        XCTAssertEqual(outcome.imported.count, 1, "\(outcome.failed)")
        let installed = paths.pspSavedataDirectory.appendingPathComponent("ULUS10041SAVE00")
        XCTAssertEqual(try Data(contentsOf: installed.appendingPathComponent("DATA.BIN")), Data("DATA".utf8))
    }

    /// Missing-game PSP saves replace an existing SAVEDATA folder only when replaceExisting is true.
    func testItReplacesAFolderHereOnlyWhenChosen() throws {
        let here = paths.pspSavedataDirectory.appendingPathComponent("ULUS10041SAVE00", isDirectory: true)
        try fm.createDirectory(at: here, withIntermediateDirectories: true)
        try Data("PSF".utf8).write(to: here.appendingPathComponent("PARAM.SFO"))
        try Data("OLD".utf8).write(to: here.appendingPathComponent("DATA.BIN"))
        try pspSave("PSP/SAVEDATA/ULUS10041SAVE00", data: "NEW")
        let batch = plan(games: [])
        XCTAssertTrue(try XCTUnwrap(batch.forMissingGames.first).replacesExisting)
        _ = LibrarySaveImporter().commit(batch, replaceExisting: false, paths: paths, fileManager: fm)
        XCTAssertEqual(try Data(contentsOf: here.appendingPathComponent("DATA.BIN")), Data("OLD".utf8))
        _ = LibrarySaveImporter().commit(batch, replaceExisting: true, paths: paths, fileManager: fm)
        XCTAssertEqual(try Data(contentsOf: here.appendingPathComponent("DATA.BIN")), Data("NEW".utf8))
    }

    /// A missing-game PSP folder without PARAM.SFO is still refused and reported as skipped.
    func testAnInvalidPSPFolderForAMissingGameIsStillRefused() throws {
        try pspSave("PSP/SAVEDATA/ULUS10041SAVE00", param: false)
        let batch = plan(games: [])
        XCTAssertTrue(batch.items.isEmpty)
        XCTAssertFalse(batch.skipped.isEmpty)
    }
}
