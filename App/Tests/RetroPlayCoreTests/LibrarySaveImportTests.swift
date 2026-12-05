// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// Library "+" -> Saves: scanning picked files and folders, matching saves to games, and
/// writing them. Every test builds its own fixture tree in a fresh temporary folder.
final class LibrarySaveImportTests: SaveImportTestCase {
    // MARK: RetroArch tree

    /// A RetroArch saves tree matches each core folder to its system, skips save states, and ignores non-saves.
    func testRetroArchSavesTreeMatchesEachCoreFolder() throws {
        let zelda = game("Zelda (USA).gba", .gba)
        let mario = game("Super Mario World (USA).sfc", .snes)
        let mario64 = game("Super Mario 64 (USA).z64", .n64)
        let ff7 = game("Final Fantasy VII (USA).cue", .ps1)
        try write("saves/mGBA/Zelda (USA).srm", size: 32_768)
        try write("saves/Snes9x/Super Mario World (USA).srm", size: 2_048)
        try write("saves/Mupen64Plus-Next/Super Mario 64 (USA).srm", size: SaveFormat.n64CombinedSRMSize)
        try write("saves/PCSX-ReARMed/Final Fantasy VII (USA).srm", size: 131_072)
        try write("states/mGBA/Zelda (USA).state", size: 100)
        try write("states/mGBA/Zelda (USA).state1", size: 100)
        try write("saves/readme.txt", size: 10)

        let batch = plan(games: [zelda, mario, mario64, ff7])

        XCTAssertEqual(batch.items.count, 4, "\(batch.skipped)")
        XCTAssertEqual(item(for: zelda, in: batch)?.plan.destinationURL, paths.sramURL(forRelativeROMPath: zelda.relativePath))
        XCTAssertEqual(item(for: mario, in: batch)?.plan.destinationURL, paths.sramURL(forRelativeROMPath: mario.relativePath))
        XCTAssertEqual(item(for: mario64, in: batch)?.plan.destinationURL, paths.n64SRAMURL(forRelativeROMPath: mario64.relativePath))
        XCTAssertEqual(item(for: ff7, in: batch)?.plan.destinationURL, paths.sramURL(forRelativeROMPath: ff7.relativePath))
        XCTAssertEqual(batch.gameCount, 4)
        XCTAssertNotNil(skipReason("Zelda (USA).state", in: batch))
        XCTAssertNotNil(skipReason("Zelda (USA).state1", in: batch))
        XCTAssertEqual(batch.ignoredFiles, 1)
    }

    // MARK: Names

    /// Save matching normalizes case, region/revision tags, and leading/trailing articles.
    func testMatchesAcrossCaseRegionTagsAndArticles() throws {
        let emerald = game("Pokemon Emerald (USA, Europe).gba", .gba)
        let zelda = game("Legend of Zelda, The - A Link to the Past (USA).sfc", .snes)
        let kirby = game("Kirby.nds", .nds)
        try write("pokemon emerald (Rev 1).SAV", size: 131_072)
        try write("The Legend of Zelda - A Link to the Past.srm", size: 8_192)
        try write("KIRBY.sav", size: 524_288)

        let batch = plan(games: [emerald, zelda, kirby])

        XCTAssertNotNil(item(for: emerald, in: batch), "\(batch.skipped)")
        XCTAssertNotNil(item(for: zelda, in: batch), "\(batch.skipped)")
        XCTAssertNotNil(item(for: kirby, in: batch), "\(batch.skipped)")
    }

    /// Exact region match wins over a regionless title, and ambiguous matches are skipped with a reason.
    func testExactNameWinsOverRegionlessTitleAndAmbiguityIsReported() throws {
        let usa = game("Zelda (USA).gba", .gba)
        let europe = game("Zelda (Europe).gba", .gba)
        try write("A/Zelda (Europe).sav")
        try write("B/Zelda.sav")

        let batch = plan(games: [usa, europe])

        XCTAssertEqual(batch.items.map(\.game.id), [europe.id])
        XCTAssertTrue(try XCTUnwrap(skipReason("B/Zelda.sav", in: batch)).contains("more than one game"))
    }

    /// Distinct titles with shared prefixes do not match each other.
    func testSimilarTitlesDoNotMatchEachOther() throws {
        let kart = game("Mario Kart.sfc", .snes)
        let kart64 = game("Mario Kart 64.z64", .n64)
        try write("Mario Kart 64.srm", size: SaveFormat.n64CombinedSRMSize)

        let batch = plan(games: [kart, kart64])
        XCTAssertEqual(batch.items.map(\.game.id), [kart64.id])
    }

    /// Unmatched saves are skipped and reported rather than guessed.
    func testUnmatchedSaveIsReportedNotGuessed() throws {
        try write("Metroid Fusion.sav")
        let batch = plan(games: [game("Metroid Zero Mission.gba", .gba)])
        XCTAssertTrue(batch.items.isEmpty)
        XCTAssertTrue(try XCTUnwrap(skipReason("Metroid Fusion.sav", in: batch)).contains("No game"))
    }

    // MARK: Systems

    /// Save size and extension disambiguate games sharing a title across systems.
    func testSizeAndExtensionPickTheSystem() throws {
        let gbaTetris = game("Tetris.gba", .gba)
        let n64Tetris = game("Tetris.z64", .n64)
        try write("Tetris.srm", size: SaveFormat.n64CombinedSRMSize)
        XCTAssertEqual(plan(games: [gbaTetris, n64Tetris]).items.map(\.game.id), [n64Tetris.id])
    }

    /// A core folder hint settles ambiguity when two systems could accept the same save size.
    func testFolderHintSettlesASaveTwoSystemsCouldRead() throws {
        let nes = game("Tetris.nes", .nes)
        let gba = game("Tetris.gba", .gba)
        try write("saves/Nestopia/Tetris.srm")
        try write("loose/Tetris.srm")

        let batch = plan(games: [nes, gba])
        XCTAssertEqual(batch.items.map(\.game.id), [nes.id])
        XCTAssertTrue(try XCTUnwrap(skipReason("loose/Tetris.srm", in: batch)).contains("more than one game"))
    }

    /// An embedded ROM extension in the save filename selects the matching system.
    func testRomExtensionInSaveNamePicksTheSystem() throws {
        let nes = game("Tetris.nes", .nes)
        let gba = game("Tetris.gba", .gba)
        try write("Tetris.gba.sav")
        XCTAssertEqual(plan(games: [nes, gba]).items.map(\.game.id), [gba.id])
    }

    /// Saves with invalid byte sizes are skipped with the owning system's size error.
    func testWrongSizeIsSkippedWithTheSystemsRule() throws {
        try write("Zelda.sav", size: 1_000)
        try write("Mario.srm", size: 512)
        let batch = plan(games: [game("Zelda.gba", .gba), game("Mario.z64", .n64)])
        XCTAssertTrue(batch.items.isEmpty)
        XCTAssertEqual(skipReason("Zelda.sav", in: batch), SaveGameImportError.invalidSize(system: .gba, bytes: 1_000).localizedDescription)
        XCTAssertEqual(skipReason("Mario.srm", in: batch), SaveGameImportError.invalidSize(system: .n64, bytes: 512).localizedDescription)
    }

    /// RetroArch #RZIP-compressed saves are detected and skipped with the compression error.
    func testRzipCompressedSaveIsSkipped() throws {
        var data = Data("#RZIPv\u{1}#".utf8)
        XCTAssertTrue(SaveGameImporter.looksRzipCompressed(data))
        data.append(Data(count: 32_768 - data.count))
        try write("Zelda.srm", data: data)

        let batch = plan(games: [game("Zelda.gba", .gba)])
        XCTAssertTrue(batch.items.isEmpty)
        XCTAssertEqual(skipReason("Zelda.srm", in: batch), SaveGameImportError.compressedRetroArchSave.localizedDescription)
    }

    /// Loose N64 EEPROM files plan into the combined save item with their part listed.
    func testLooseN64FilesAreImportedIntoTheCombinedSave() throws {
        try write("Mario.eep", size: 512)
        let mario = game("Mario.z64", .n64)
        let batch = plan(games: [mario])
        XCTAssertEqual(item(for: mario, in: batch)?.addedParts, ["EEPROM"], "\(batch.skipped)")
    }

    /// PS1 memory cards accept DuckStation _1.mcd names and reject wrong-sized .mcr cards.
    func testPS1MemoryCardsIncludingDuckStationSlotNames() throws {
        let crash = game("Crash Bandicoot (USA).cue", .ps1)
        let spyro = game("Spyro the Dragon (USA).cue", .ps1)
        try write("memcards/Crash Bandicoot (USA)_1.mcd", size: 131_072)
        try write("memcards/Spyro the Dragon (USA).mcr", size: 8_192)

        let batch = plan(games: [crash, spyro])
        XCTAssertEqual(batch.items.map(\.game.id), [crash.id])
        XCTAssertEqual(
            skipReason("Spyro the Dragon (USA).mcr", in: batch),
            SaveGameImportError.invalidSize(system: .ps1, bytes: 8_192).localizedDescription
        )
    }

    // MARK: PSP

    /// PSP SAVEDATA folders match by product ID, hold missing-game saves separately, and reject slots without PARAM.SFO.
    func testPSPSavedataFoldersMatchByProductID() throws {
        let gow = game("God of War.iso", .psp, pspID: "UCUS98737")
        try pspSave("PSP/SAVEDATA/UCUS98737DATA00")
        try pspSave("PSP/SAVEDATA/UCUS98737SYSTEM")
        try pspSave("PSP/SAVEDATA/ULUS10041DATA00")
        try pspSave("PSP/SAVEDATA/UCUS98737DATA01", param: false)

        let batch = plan(games: [gow])

        XCTAssertEqual(
            Set(batch.items.filter { !$0.forMissingGame }.map(\.plan.destinationURL.lastPathComponent)),
            ["UCUS98737DATA00", "UCUS98737SYSTEM"]
        )
        XCTAssertTrue(batch.items.filter { !$0.forMissingGame }.allSatisfy { $0.game.id == gow.id })
        XCTAssertEqual(batch.forMissingGames.map(\.plan.destinationURL.lastPathComponent), ["ULUS10041DATA00"])
        XCTAssertTrue(try XCTUnwrap(skipReason("UCUS98737DATA01", in: batch)).hasPrefix(SaveGameImportError.missingPSPMetadata.localizedDescription))
        XCTAssertFalse(batch.skipped.contains { $0.name.hasSuffix("DATA.BIN") })
    }

    /// An imported SAVEDATA folder goes to the game whose ID is the longest match, not to a shorter ID it starts with (invariant D3).
    func testPSPFolderGoesToLongestMatchingID() throws {
        let short = game("Short.iso", .psp, pspID: "ULUS10041")
        let long = game("Long.iso", .psp, pspID: "ULUS1004101")
        try pspSave("PSP/SAVEDATA/ULUS1004101")
        try pspSave("PSP/SAVEDATA/ULUS10041DATA00")

        let owners = Dictionary(uniqueKeysWithValues: plan(games: [short, long]).items.map { ($0.plan.destinationURL.lastPathComponent, $0.game.id) })
        XCTAssertEqual(owners, ["ULUS1004101": long.id, "ULUS10041DATA00": short.id])
    }

    /// Directly picking a PSP slot folder and a loose save file imports both.
    func testPickedSlotFolderAndFileDirectly() throws {
        let gow = game("God of War.iso", .psp, pspID: "UCUS98737")
        let zelda = game("Zelda.gba", .gba)
        let slot = try pspSave("UCUS98737DATA00")
        let save = try write("Zelda.sav")
        XCTAssertEqual(Set(plan([slot, save], games: [gow, zelda]).items.map(\.game.id)), [gow.id, zelda.id])
    }

    // MARK: Duplicates and existing saves

    /// When two saves match one game, the newer file wins and the older copy is reported as skipped.
    func testNewestCopyOfTheSameSaveWins() throws {
        let zelda = game("Zelda.gba", .gba)
        let now = Date()
        try write("old/Zelda.sav", fill: 1, modified: now.addingTimeInterval(-3_600))
        try write("new/Zelda.srm", fill: 2, modified: now)

        let batch = plan(games: [zelda])
        XCTAssertEqual(batch.items.count, 1)
        XCTAssertEqual(batch.items.first?.sourceName, "Pick/new/Zelda.srm")
        XCTAssertTrue(try XCTUnwrap(skipReason("old/Zelda.sav", in: batch)).contains("newer"))
    }

    /// Byte-identical existing saves are reported as already up to date while differing saves plan as replacements.
    func testIdenticalExistingSaveIsAlreadyUpToDate() throws {
        let zelda = game("Zelda.gba", .gba)
        let mario = game("Mario.gba", .gba)
        try write("Zelda.sav", fill: 7)
        try write("Mario.sav", fill: 7)
        try Data(repeating: 7, count: 8_192).write(to: paths.sramURL(forRelativeROMPath: zelda.relativePath))
        try Data(repeating: 9, count: 8_192).write(to: paths.sramURL(forRelativeROMPath: mario.relativePath))

        let batch = plan(games: [zelda, mario])
        XCTAssertEqual(batch.items.map(\.game.id), [mario.id])
        XCTAssertTrue(batch.items[0].replacesExisting)
        XCTAssertEqual(batch.replacements.count, 1)
        XCTAssertTrue(try XCTUnwrap(skipReason("Zelda.sav", in: batch)).contains("already has"))
    }

    // MARK: Junk and limits

    /// Archives and iCloud placeholders are skipped with guidance, while hidden folders and .DS_Store are ignored.
    func testArchivesHiddenFilesAndICloudPlaceholders() throws {
        try write("saves.zip", size: 100)
        try write(".hidden/Zelda.sav")
        try write("cloud/.Zelda.sav.icloud", size: 100)
        try write("cloud/.DS_Store", size: 10)

        let batch = plan(games: [game("Zelda.gba", .gba)])
        XCTAssertTrue(batch.items.isEmpty)
        XCTAssertTrue(try XCTUnwrap(skipReason("saves.zip", in: batch)).contains("unzip"))
        XCTAssertTrue(try XCTUnwrap(skipReason("cloud/Zelda.sav", in: batch)).contains("iCloud"))
        XCTAssertFalse(batch.skipped.contains { $0.name.contains(".hidden") })
    }

    /// Deeply nested saves are found within the default depth limit and marked truncated when exceeding a custom limit.
    func testDeepNestingIsFoundWithinTheDepthLimit() throws {
        let zelda = game("Zelda.gba", .gba)
        try write("a/b/c/d/e/Zelda.sav")

        XCTAssertNotNil(item(for: zelda, in: plan(games: [zelda])))
        let shallow = plan(games: [zelda], limits: SaveScanLimits(maxDepth: 3))
        XCTAssertTrue(shallow.items.isEmpty)
        XCTAssertTrue(shallow.truncated)
    }

    /// Scanning a folder with more entries than maxEntries stops cleanly and flags truncation.
    func testHugeFolderStopsAtTheEntryLimit() throws {
        for index in 0..<400 { try write("junk/\(index / 50)/file\(index).bin", size: 1) }
        try write("Zelda.sav")

        let scan = SaveFolderScanner.scan([pick], limits: SaveScanLimits(maxEntries: 100), fileManager: fm)
        XCTAssertTrue(scan.truncated)
        XCTAssertLessThanOrEqual(scan.ignoredFiles, 100)
    }

    /// Scanning stops once maxCandidates saves are collected and flags truncation.
    func testCandidateLimitStopsTheScan() throws {
        for index in 0..<20 { try write("Game\(index).sav") }
        let scan = SaveFolderScanner.scan([pick], limits: SaveScanLimits(maxCandidates: 5), fileManager: fm)
        XCTAssertEqual(scan.candidates.count, 5)
        XCTAssertTrue(scan.truncated)
    }

    // MARK: Commit

    /// Commit respects replaceExisting=false to keep existing saves and replaceExisting=true to overwrite them.
    func testCommitKeepsOrReplacesExistingSaves() throws {
        let zelda = game("Zelda.gba", .gba)
        let mario = game("Mario.gba", .gba)
        let zeldaDest = paths.sramURL(forRelativeROMPath: zelda.relativePath)
        let marioDest = paths.sramURL(forRelativeROMPath: mario.relativePath)
        try Data(repeating: 1, count: 8_192).write(to: zeldaDest)
        try write("Zelda.sav", fill: 2)
        try write("Mario.sav", fill: 3)
        let batch = plan(games: [zelda, mario])
        let importer = LibrarySaveImporter()

        let keep = importer.commit(batch, replaceExisting: false, paths: paths, fileManager: fm)
        XCTAssertEqual(keep.imported.map(\.game.id), [mario.id])
        XCTAssertEqual(keep.kept.map(\.game.id), [zelda.id])
        XCTAssertEqual(try Data(contentsOf: zeldaDest), Data(repeating: 1, count: 8_192))
        XCTAssertEqual(try Data(contentsOf: marioDest), Data(repeating: 3, count: 8_192))

        let replace = importer.commit(batch, replaceExisting: true, paths: paths, fileManager: fm)
        XCTAssertEqual(Set(replace.imported.map(\.game.id)), [zelda.id, mario.id])
        XCTAssertEqual(try Data(contentsOf: zeldaDest), Data(repeating: 2, count: 8_192))
        XCTAssertTrue(replace.failed.isEmpty)
    }

    /// Imported games stay marked for fresh boot until a quick save newer than the import is written.
    func testImportedGamesBootFreshUntilANewerQuickSave() throws {
        let zelda = game("Zelda.gba", .gba)
        let mario = game("Mario.gba", .gba)
        let old = try SaveStateStore.quickSaveURL(system: .gba, gameID: zelda.id, paths: paths)
        try Data([1]).write(to: old)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: old.path)
        try write("Zelda.sav")

        _ = LibrarySaveImporter().commit(plan(games: [zelda, mario]), replaceExisting: false, paths: paths, fileManager: fm)

        XCTAssertTrue(FreshBoot.isPending(zelda.id, system: .gba, paths: paths, fileManager: fm))
        XCTAssertTrue(FreshBoot.isPending(zelda.id, system: .gba, paths: paths, fileManager: fm))
        XCTAssertFalse(FreshBoot.isPending(mario.id, system: .gba, paths: paths, fileManager: fm))
        try Data([2]).write(to: old)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: old.path)
        XCTAssertFalse(FreshBoot.isPending(zelda.id, system: .gba, paths: paths, fileManager: fm))
        XCTAssertNotNil(FreshBoot.importDate(zelda.id, paths: paths))
    }

    /// Importing a PSP save marks every library copy sharing that PSP product ID for fresh boot.
    func testEveryCopyOfAPSPGameBootsFresh() throws {
        let iso = game("God of War.iso", .psp, pspID: "UCUS98737")
        let cso = game("God of War.cso", .psp, pspID: "UCUS98737")
        try pspSave("SAVEDATA/UCUS98737DATA00")

        let outcome = LibrarySaveImporter().commit(plan(games: [iso, cso]), replaceExisting: false, paths: paths, fileManager: fm)
        XCTAssertEqual(outcome.imported.count, 1)
        XCTAssertTrue(FreshBoot.isPending(iso.id, system: .psp, paths: paths, fileManager: fm))
        XCTAssertTrue(FreshBoot.isPending(cso.id, system: .psp, paths: paths, fileManager: fm))
    }

    /// Game launches are blocked during scanning, reviewing, and committing, and writes are blocked while a game is open.
    func testNoGameStartsWhileSavesAreBeingImported() {
        XCTAssertTrue(SaveImportPhase.idle.allowsLaunchingGames)
        for phase in [SaveImportPhase.scanning, .reviewing, .committing] {
            XCTAssertFalse(phase.allowsLaunchingGames, "\(phase)")
        }
        XCTAssertFalse(SaveImportPhase.mayWrite(gameOpen: true))
        XCTAssertTrue(SaveImportPhase.mayWrite(gameOpen: false))
    }

    /// Replacing an existing PSP SAVEDATA folder removes old files and installs the imported slot contents.
    func testCommitReplacesPSPSlotFolder() throws {
        let gow = game("God of War.iso", .psp, pspID: "UCUS98737")
        let existing = paths.pspSavedataDirectory.appendingPathComponent("UCUS98737DATA00", isDirectory: true)
        try fm.createDirectory(at: existing, withIntermediateDirectories: true)
        try Data("OLD".utf8).write(to: existing.appendingPathComponent("OLD.BIN"))
        try pspSave("SAVEDATA/UCUS98737DATA00")

        let batch = plan(games: [gow])
        XCTAssertEqual(batch.replacements.count, 1)
        let outcome = LibrarySaveImporter().commit(batch, replaceExisting: true, paths: paths, fileManager: fm)
        XCTAssertEqual(outcome.imported.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: existing.appendingPathComponent("PARAM.SFO").path))
        XCTAssertFalse(fm.fileExists(atPath: existing.appendingPathComponent("OLD.BIN").path))
    }

    // MARK: Pieces

    /// Title normalization strips tags/diacritics, normalizes ampersands, and moves trailing articles.
    func testNormalizedTitle() {
        XCTAssertEqual(TitleIndex.normalizedTitle("Legend of Zelda, The - A Link to the Past (USA) [!]"), "the legend of zelda a link to the past")
        XCTAssertEqual(TitleIndex.normalizedTitle("Pokémon - Émeraude (France)"), "pokemon emeraude")
        XCTAssertEqual(TitleIndex.normalizedTitle("Banjo_&_Kazooie"), "banjo and kazooie")
        XCTAssertEqual(TitleIndex.normalizedTitle("(Demo)"), "")
    }

    /// Save-state extensions are recognized without misclassifying battery save or unrelated extensions.
    func testSaveStateExtensions() {
        for ext in ["state", "state1", "state9", "auto", "ss0", "ppst"] {
            XCTAssertTrue(SaveImportContentTypes.isSaveStateExtension(ext), ext)
        }
        for ext in ["sav", "srm", "stats", "ssa"] {
            XCTAssertFalse(SaveImportContentTypes.isSaveStateExtension(ext), ext)
        }
    }

    /// SaveFormat and SavePaths agree on battery save destinations for every supported system.
    func testSaveDestinations() {
        let saves = paths.savesDirectory.path
        let expected: [(SystemID, String, String)] = [
            (.gba, "Pocket/Zelda.gba", "\(saves)/Pocket/Zelda.sav"),
            (.nds, "Kirby.nds", "\(saves)/Kirby.sav"),
            (.n64, "Mario.z64", "\(saves)/n64/Mario.srm"),
            (.psp, "God of War.iso", "\(saves)/psp-memstick/PSP/SAVEDATA"),
            (.nes, "Zelda.nes", "\(saves)/Zelda.sav"),
            (.snes, "Chrono Trigger.sfc", "\(saves)/Chrono Trigger.sav"),
            (.genesis, "Sonic.md", "\(saves)/Sonic.sav"),
            (.atari7800, "Asteroids.a78", "\(saves)/Asteroids.sav"),
            (.ps1, "FF7/FF7.cue", "\(saves)/FF7/FF7.sav"),
        ]
        XCTAssertEqual(Set(expected.map(\.0)), Set(SystemID.allCases))
        for (system, rom, path) in expected {
            let game = LibraryGame(displayName: "x", systemID: system, relativePath: rom)
            XCTAssertEqual(SaveFormat.of(system).destination(for: game, paths: paths).path, path, "\(system)")
            XCTAssertEqual(paths.batterySaveURL(for: game).path, path, "\(system)")
        }
        XCTAssertTrue(SaveImportContentTypes.isBatteryExtension("mcd"))
        XCTAssertEqual(SaveFormat.n64CombinedSRMSize, 296_960)
    }

    /// In-game import keeps wider legacy PS1 rules while folder scan requires a 128 KiB memory card.
    func testInGameImportKeepsItsWiderRulesButTheScanDoesNot() throws {
        let card = try write("FF7.mcr")
        let ff7 = game("FF7.cue", .ps1)
        XCTAssertNoThrow(try SaveGameImporter().planImport(from: card, for: ff7, paths: paths, fileManager: fm))
        XCTAssertTrue(plan(games: [ff7]).items.isEmpty)
    }
}
