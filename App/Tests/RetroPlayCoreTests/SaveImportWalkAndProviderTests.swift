// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// Folder walk, File Provider coordination, read errors, missing/wrong item kinds,
/// case-sensitive PSP slot spellings, and empty-listing SMB snapshot unpacking.
final class SaveImportWalkAndProviderTests: SaveImportTestCase {
    private var ff4: LibraryGame { psp("FF4", "ULUS10560") }
    private var atv: LibraryGame { psp("ATV Offroad Fury Pro", "UCUS98648") }
    private var snapshots: [String] { (try? fm.contentsOfDirectory(atPath: FolderSnapshot.root.path)) ?? [] }

    private func listsNothing(_ names: Set<String>) {
        FolderWalk.bulkListing = { names.contains($0.lastPathComponent) ? [] : nil }
    }

    /// Example backup layout: 2026-10-30/UCUS98648PROFILE00 (ATV Offroad Fury Pro).
    private func atvSave() throws -> URL {
        for file in ["PARAM.SFO", "PROFILE.BIN", "ICON0.PNG", "PIC1.PNG"] {
            try write("2026-10-30/UCUS98648PROFILE00/\(file)", size: 16)
        }
        return pick.appendingPathComponent("2026-10-30")
    }

    /// 22-file PSP profile slot (PARAM.SFO, three media files, 18 data files) with unique bytes.
    private func makeSlot(in parent: String = "Share/Game Saves") throws -> (URL, [String: Data]) {
        let slot = root.appendingPathComponent("\(parent)/UCUS98648PROFILE00", isDirectory: true)
        try fm.createDirectory(at: slot, withIntermediateDirectories: true)
        var files = ["PARAM.SFO": Data("\0PSF synthetic".utf8)]
        for (index, name) in ["ICON0.PNG", "ICON1.PMF", "PIC1.PNG"].enumerated() {
            files[name] = Data(repeating: UInt8(index + 1), count: 1_000 + index * 500)
        }
        for index in 0..<18 {
            files[String(format: "DATA%02d.BIN", index)] = Data((0..<(4_096 + index * 37)).map { UInt8(($0 + index) & 0xFF) })
        }
        for (name, data) in files { try data.write(to: slot.appendingPathComponent(name)) }
        return (slot, files)
    }

    private func assertHolds(_ folder: URL, _ files: [String: Data], line: UInt = #line) throws {
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(), files.keys.sorted(), line: line)
        for (name, data) in files {
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(name)), data, name, line: line)
        }
    }

    private func libraryImport(_ picked: URL, games: [LibraryGame]) throws -> SaveImportBatch {
        let access = SecurityScopedAccess([picked])
        defer { access.stop() }
        let batch = plan(access.readURLs, games: games)
        for item in batch.items {
            try LibrarySaveImporter.install(item.plan, from: item.sourceURL, overwrite: false, gameIDs: item.gameIDs, paths: paths)
        }
        XCTAssertFalse(snapshots.isEmpty, "the folder wasn't read from its zipped copy")
        return batch
    }

    // MARK: Coordinated File Provider & walk limits

    /// Copying a PSP slot coordinates nested subfolders so lazy providers materialize them before copy.
    func testPSPCopyCoordinatesALazyDataSubfolder() throws {
        let source = try write("ULUS10560System/PARAM.SFO", size: 3).deletingLastPathComponent()
        let data = source.appendingPathComponent("DATA")
        try fm.createDirectory(at: data, withIntermediateDirectories: true)
        let presenter = TestFilePresenter(data) { try Data("NEW PROGRESS".utf8).write(to: $0.appendingPathComponent("PROGRESS.BIN")) }
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }
        let planned = plan([source], games: [ff4])
        let dest = try XCTUnwrap(planned.items.first?.plan.destinationURL)
        try fm.createDirectory(at: dest.appendingPathComponent("DATA"), withIntermediateDirectories: true)
        try Data("OLD".utf8).write(to: dest.appendingPathComponent("PARAM.SFO"))
        try Data("OLD PROGRESS".utf8).write(to: dest.appendingPathComponent("DATA/PROGRESS.BIN"))

        let outcome = LibrarySaveImporter().commit(planned, replaceExisting: true, paths: paths)
        XCTAssertEqual(outcome.imported.count, 1, "\(outcome.failed)")
        XCTAssertEqual(try? Data(contentsOf: dest.appendingPathComponent("DATA/PROGRESS.BIN")), Data("NEW PROGRESS".utf8))
    }

    /// Scanning coordinates each subfolder so a lazy File Provider populates its saves on demand.
    func testEachSubfolderIsCoordinatedSoALazyProviderFillsIt() throws {
        let folder = pick.appendingPathComponent("Inner")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let presenter = TestFilePresenter(folder) { try Data(count: 8_192).write(to: $0.appendingPathComponent("Zelda.sav")) }
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }

        let result = SaveFolderScanner.scan([pick])
        XCTAssertEqual(result.candidates.map(\.url.lastPathComponent), ["Zelda.sav"], "\(result.skipped)")
    }

    /// PSP slots count against maxCandidates, wide folders stop at maxEntries, and picked roots count against maxEntries.
    func testWalkRespectsCandidateEntryAndRootBudgets() throws {
        for index in 0..<10 { try write(String(format: "Slots/ULUS10560DATA%02d/PARAM.SFO", index), size: 3) }
        let slotScan = SaveFolderScanner.scan([pick.appendingPathComponent("Slots")], limits: SaveScanLimits(maxCandidates: 1))
        XCTAssertEqual(slotScan.candidates.count, 1)
        XCTAssertTrue(slotScan.truncated)

        for index in 0..<300 { try write("Wide/F\(index).sav", size: 1) }
        let counting = ListingCounter()
        counting.install()
        defer { counting.uninstall() }
        let wideScan = SaveFolderScanner.scan([pick.appendingPathComponent("Wide")], limits: SaveScanLimits(maxEntries: 5))
        XCTAssertTrue(wideScan.truncated)
        XCTAssertEqual(counting.listings, 1)
        XCTAssertGreaterThan(counting.largest, 0)
        XCTAssertLessThanOrEqual(counting.largest, 6)
        XCTAssertLessThanOrEqual(wideScan.ignoredFiles + wideScan.candidates.count + wideScan.skipped.count, 5)

        let roots = try (0..<20).map { index -> URL in
            let url = root.appendingPathComponent("Empty\(index)")
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let rootCounter = ListingCounter()
        rootCounter.install()
        defer { rootCounter.uninstall() }
        let rootScan = SaveFolderScanner.scan(roots, limits: SaveScanLimits(maxEntries: 1))
        XCTAssertEqual(rootCounter.listings, 1)
        XCTAssertTrue(rootScan.truncated)
    }

    /// Truncating a PSP slot folder's listing before PARAM.SFO neither misclassifies its internal .sav files as standalone battery saves nor falsely reports missing metadata.
    func testTruncatedPSPSlotListingDoesNotMisclassifyInternalSavesOrReportMissingMetadata() throws {
        let mixedSlot = root.appendingPathComponent("PickMixed/uCjS10001Slot", isDirectory: true)
        let mixedSav = try write("PickMixed/uCjS10001Slot/SLOT.SAV", size: 32, under: root)
        let mixedParam = try write("PickMixed/uCjS10001Slot/PARAM.SFO", size: 16, under: root)
        let upperSlot = root.appendingPathComponent("PickUpper/UCJS10001SLOT", isDirectory: true)
        let upperSav = try write("PickUpper/UCJS10001SLOT/SLOT.SAV", size: 32, under: root)
        let upperParam = try write("PickUpper/UCJS10001SLOT/PARAM.SFO", size: 16, under: root)

        FolderWalk.bulkListing = { folder in
            switch folder.lastPathComponent {
            case mixedSlot.lastPathComponent: return [mixedSav, mixedParam]
            case upperSlot.lastPathComponent: return [upperSav, upperParam]
            default: return nil
            }
        }
        defer { FolderWalk.bulkListing = nil }

        // Budget of 3: 1 for Pick*, 1 for slot folder, 1 for SLOT.SAV — stops before PARAM.SFO.
        let mixedScan = SaveFolderScanner.scan([root.appendingPathComponent("PickMixed")], limits: SaveScanLimits(maxEntries: 3))
        XCTAssertTrue(mixedScan.truncated)
        XCTAssertTrue(mixedScan.candidates.isEmpty, "internal SLOT.SAV must not become a battery save: \(mixedScan.candidates)")
        XCTAssertTrue(mixedScan.skipped.isEmpty, "truncated listing must not emit skip errors: \(mixedScan.skipped)")

        let upperScan = SaveFolderScanner.scan([root.appendingPathComponent("PickUpper")], limits: SaveScanLimits(maxEntries: 3))
        XCTAssertTrue(upperScan.truncated)
        XCTAssertTrue(upperScan.candidates.isEmpty)
        XCTAssertTrue(upperScan.skipped.isEmpty, "truncated uppercase slot must not claim missing PARAM.SFO: \(upperScan.skipped)")
    }

    /// Cancellation stops a busy coordinated read, an active scan between entries, and a blocked File Provider wait.
    func testCancellationStopsActiveReadsScansAndBlockedProviders() async throws {
        let folder = try write("Slow/Zelda.sav").deletingLastPathComponent()
        let readCancel = ImportCancellation()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { readCancel.cancel() }
        let started = Date()
        XCTAssertThrowsError(try CoordinatedRead.run(folder, readCancel) { _ in
            while !readCancel.isCancelled { Thread.sleep(forTimeInterval: 0.01) }
            try readCancel.check()
        }) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)

        let scanCancel = ImportCancellation()
        scanCancel.cancel()
        let scan = SaveFolderScanner.scan([pick], cancellation: scanCancel)
        XCTAssertTrue(scan.cancelled)
        XCTAssertTrue(scan.candidates.isEmpty)

        let save = try write("Blocked/Zelda.sav")
        let presenterAsked = expectation(description: "presenter asked")
        let completed = expectation(description: "cancelled scan returned")
        let release = DispatchSemaphore(value: 0)
        let blockedFolder = save.deletingLastPathComponent()
        let presenter = TestFilePresenter(blockedFolder) { _ in
            presenterAsked.fulfill()
            release.wait()
        }
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }
        let task = Task.detached {
            let result = SaveFolderScanner.scan([blockedFolder])
            completed.fulfill()
            return result
        }
        await fulfillment(of: [presenterAsked], timeout: 5)
        task.cancel()
        await fulfillment(of: [completed], timeout: 2)
        release.signal()
        let result = await task.value
        XCTAssertTrue(result.cancelled)
    }

    /// Folder names alone (like Vita title IDs without sce_sys, PC, or Wii U without account markers) never hide saves.
    func testFolderNamesAloneNeverSkipSaves() throws {
        try write("Vita/PCSA00017/Zelda.sav")
        let vitaScan = SaveFolderScanner.scan([pick.appendingPathComponent("Vita")])
        XCTAssertEqual(vitaScan.candidates.count, 1)
        XCTAssertEqual(vitaScan.otherSystemSaves, 0)

        try write("PC/RetroArch/saves/mGBA/Zelda.sav")
        XCTAssertEqual(SaveFolderScanner.scan([pick.appendingPathComponent("PC")]).candidates.count, 1)

        try write("Backups/Wii U/Breath of the Wild/game_data.sav", size: 4_096)
        let batch = plan([pick.appendingPathComponent("Backups")], games: [game("Zelda.gba", .gba)])
        XCTAssertEqual(batch.skipped.map(\.name), ["Backups/Wii U/Breath of the Wild/game_data.sav"])
    }

    /// In-game battery save import marks fresh boot so AutoResumeLoader skips pre-import quick saves.
    @MainActor
    func testInGameImportKeepsTheNextLaunchFromResumingTheOldQuickSave() async throws {
        let zelda = game("Zelda.gba", .gba)
        let quick = try SaveStateStore.quickSaveURL(system: .gba, gameID: zelda.id, paths: paths)
        try Data([1]).write(to: quick)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: quick.path)
        let source = try write("Zelda.sav")

        let importPlan = try SaveGameImporter().planImport(from: source, for: zelda, paths: paths)
        try LibrarySaveImporter.install(importPlan, from: source, overwrite: true, gameIDs: [zelda.id], paths: paths)

        XCTAssertTrue(FreshBoot.isPending(zelda.id, system: .gba, paths: paths))
        let core = RecordingCore()
        let status = await AutoResumeLoader.apply(
            core: core, system: .gba, gameID: zelda.id, paths: paths, notBefore: FreshBoot.importDate(zelda.id, paths: paths)
        )
        XCTAssertNotEqual(status, .loaded)
        XCTAssertNil(core.loaded)
    }

    // MARK: Case-sensitive PSP slot spellings

    /// On a case-sensitive volume, a failed install under mixed-case spelling preserves the old uppercase slot.
    func testAFailedInstallUnderTheGamesSpellingKeepsTheOldSlot() throws {
        try useCaseSensitiveRoot()
        let old = paths.pspSavedataDirectory.appendingPathComponent("ULUS10560SYSTEM")
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("OLD".utf8).write(to: old.appendingPathComponent("PARAM.SFO"))
        let source = try write("ULUS10560System/PARAM.SFO", size: 3).deletingLastPathComponent()
        let item = try XCTUnwrap(plan([source], games: [ff4]).items.first)

        XCTAssertThrowsError(try SaveGameImporter().commitImport(
            plan: item.plan, from: source, overwrite: true, fileManager: TestFileManager(maxAllowedMoves: 0)
        ))
        XCTAssertEqual(try Data(contentsOf: old.appendingPathComponent("PARAM.SFO")), Data("OLD".utf8))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: paths.pspSavedataDirectory.path), ["ULUS10560SYSTEM"])
    }

    /// Mixed-case PSP slot spelling beats a newer all-uppercase copy, while two mixed-case spellings report ambiguity.
    func testMixedCasePSPSpellingsOnCaseSensitiveVolume() throws {
        try useCaseSensitiveRoot()
        let mixed = try pspSave("Choice/ULUS10560System", fill: 1)
        let upper = try pspSave("Choice/ULUS10560SYSTEM", fill: 2)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: mixed.appendingPathComponent("PARAM.SFO").path)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2)], ofItemAtPath: upper.appendingPathComponent("PARAM.SFO").path)

        let chosen = plan([pick.appendingPathComponent("Choice")], games: [ff4])
        XCTAssertEqual(chosen.items.map(\.plan.destinationURL.lastPathComponent), ["ULUS10560System"])
        XCTAssertNotNil(skipReason("ULUS10560SYSTEM", in: chosen))

        try pspSave("Conflict/ULUS10560System")
        try pspSave("Conflict/ULUS10560system")
        let conflict = plan([pick.appendingPathComponent("Conflict")], games: [ff4])
        XCTAssertTrue(conflict.items.isEmpty)
        XCTAssertEqual(conflict.skipped.count, 2)
    }

    /// Installing an exact mixed-case spelling leaves an unrelated uppercase sibling intact, or replaces it when alone.
    func testCaseSensitivePSPInstallReplacesUppercaseOnlyWhenExactIsAbsent() throws {
        try useCaseSensitiveRoot()
        let upper = paths.pspSavedataDirectory.appendingPathComponent("ULUS10560SYSTEM")
        let exact = paths.pspSavedataDirectory.appendingPathComponent("ULUS10560System")
        for (url, bytes) in [(upper, Data("UPPER".utf8)), (exact, Data("EXACT".utf8))] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try bytes.write(to: url.appendingPathComponent("PARAM.SFO"))
        }
        let source = try pspSave("ULUS10560System", fill: 9)
        let both = LibrarySaveImporter().commit(plan([source], games: [ff4]), replaceExisting: true, paths: paths)
        XCTAssertEqual(both.imported.count, 1)
        XCTAssertEqual(try Data(contentsOf: upper.appendingPathComponent("PARAM.SFO")), Data("UPPER".utf8))
        XCTAssertEqual(try Data(contentsOf: exact.appendingPathComponent("PARAM.SFO")), Data(repeating: 9, count: 3))

        try fm.removeItem(at: exact)
        let replaceUpper = LibrarySaveImporter().commit(plan([source], games: [ff4]), replaceExisting: true, paths: paths)
        XCTAssertEqual(replaceUpper.imported.count, 1)
        let names = try fm.contentsOfDirectory(atPath: paths.pspSavedataDirectory.path).filter { !$0.hasPrefix(".") }
        XCTAssertEqual(names, ["ULUS10560System"])
    }

    // MARK: Read errors & missing/wrong provider item kinds

    /// Unreadable subfolders, picked folders, inaccessible items, and non-searchable folders are reported as read errors.
    func testUnreadableFoldersAndItemsAreReportedNeverSilentlySkipped() throws {
        try write("Saves/GBA/Zelda/2026-10-30/Zelda.sav")
        try write("Saves/GBA/Metroid/2026-10-30/Metroid.sav")
        try lock(pick.appendingPathComponent("Saves/GBA/Metroid"))
        let partial = SaveFolderScanner.scan([pick.appendingPathComponent("Saves")])
        XCTAssertEqual(partial.candidates.map(\.url.lastPathComponent), ["Zelda.sav"])
        XCTAssertTrue(try XCTUnwrap(partial.skipped.first { $0.name.hasSuffix("GBA/Metroid") }).reason.hasPrefix("Couldn't read it"))

        try write("LockedRoot/GBA/Zelda.sav")
        try lock(pick.appendingPathComponent("LockedRoot"))
        let lockedRoot = SaveFolderScanner.scan([pick.appendingPathComponent("LockedRoot")])
        XCTAssertTrue(lockedRoot.candidates.isEmpty)
        XCTAssertEqual(lockedRoot.skipped.count, 1)
        XCTAssertTrue((lockedRoot.skipped.first?.reason ?? "").hasPrefix("Couldn't read it"))

        try write("Outer/Inner/Zelda.sav")
        try lock(pick.appendingPathComponent("Outer"))
        let lockedParent = SaveFolderScanner.scan([pick.appendingPathComponent("Outer/Inner")])
        XCTAssertEqual(lockedParent.ignoredFiles, 0)
        XCTAssertEqual(lockedParent.skipped.map(\.name), ["Inner"])
        XCTAssertTrue((lockedParent.skipped.first?.reason ?? "").hasPrefix("Couldn't read it"))

        let readOnly = pick.appendingPathComponent("ReadOnly")
        for index in 0..<300 { try write("ReadOnly/\(index).sav", size: 1) }
        try lock(readOnly, permissions: 0o400)
        let noSearch = SaveFolderScanner.scan([readOnly], limits: SaveScanLimits(maxEntries: 5))
        XCTAssertEqual(noSearch.skipped.count, 1)
        XCTAssertFalse(noSearch.truncated)
    }

    /// Folders whose resource values omit or misreport isDirectory are still verified against the filesystem and walked.
    func testMissingOrWrongProviderItemKindsStillFindSaves() throws {
        let picked = try atvSave()
        for (target, reported) in [
            ("UCUS98648PROFILE00", FolderWalk.Reported()),
            ("UCUS98648PROFILE00", FolderWalk.Reported(isDirectory: false, isRegularFile: true)),
            ("2026-10-30", FolderWalk.Reported(isDirectory: false, isRegularFile: true)),
        ] {
            FolderWalk.reported = { $0.lastPathComponent == target ? reported : nil }
            XCTAssertEqual(plan([picked], games: [atv]).items.map(\.game.id), [atv.id], target)
        }
        FolderWalk.reported = nil
        XCTAssertEqual(FolderWalk.item(root.appendingPathComponent("Somewhere/Unknown"), reported: FolderWalk.Reported()).kind, .folder)
        let file = try write("plain.bin", size: 16)
        XCTAssertEqual(FolderWalk.item(file, reported: FolderWalk.Reported()).kind, .file)
    }

    /// Empty scans record bounded diagnostic notes, and PSP folders missing PARAM.SFO report how many entries they listed.
    func testScanNotesAndMissingParamSFOEntryCount() throws {
        try write("EmptyNotes/readme.txt", size: 16)
        try fm.createDirectory(at: pick.appendingPathComponent("EmptyNotes/Empty"), withIntermediateDirectories: true)
        let batch = plan([pick.appendingPathComponent("EmptyNotes")], games: [atv])
        XCTAssertTrue(batch.items.isEmpty)
        XCTAssertEqual(batch.skipped, [])
        XCTAssertEqual(batch.notes, [
            "“EmptyNotes”: 1 folder, 1 file",
            "“EmptyNotes/readme.txt”: not a save file",
            "“EmptyNotes/Empty”: 0 folders, 0 files",
        ])

        try write("MissingParam/UCUS98648PROFILE00/PROFILE.BIN", size: 16)
        try write("MissingParam/UCUS98648PROFILE00/ICON0.PNG", size: 16)
        let missingParam = plan([pick.appendingPathComponent("MissingParam")], games: [atv])
        let reason = try XCTUnwrap(skipReason("UCUS98648PROFILE00", in: missingParam))
        XCTAssertTrue(reason.contains("PARAM.SFO") && reason.contains("(2 entries listed)"), reason)

        for index in 0..<20 { try write("ManyNotes/file\(index).txt", size: 16) }
        let capped = SaveFolderScanner.scan([pick.appendingPathComponent("ManyNotes")])
        XCTAssertEqual(capped.notes.count, SaveFolderScanner.maxNotes + 1)
        XCTAssertEqual(capped.notes.last, "…")
    }

    // MARK: Empty-listing SMB snapshot fallback

    /// Library and in-game imports unpack zipped copies of folders listed empty and clean up snapshots afterward.
    func testLibraryAndInGameImportCopyAll22FilesOfASlotListedEmpty() throws {
        let (slot, files) = try makeSlot()
        listsNothing(["UCUS98648PROFILE00"])
        let batch = try libraryImport(slot, games: [atv])
        XCTAssertEqual(batch.skipped, [])
        XCTAssertEqual(batch.items.map(\.game.id), [atv.id])
        try assertHolds(paths.pspSavedataDirectory.appendingPathComponent("UCUS98648PROFILE00"), files)
        XCTAssertEqual(files.count, 22)
        XCTAssertEqual(snapshots, [])

        try fm.removeItem(at: paths.pspSavedataDirectory.appendingPathComponent("UCUS98648PROFILE00"))
        let access = SecurityScopedAccess([slot])
        let importPlan = try SaveGameImporter().planImport(from: slot, for: atv, paths: paths, fileManager: fm)
        try LibrarySaveImporter.install(importPlan, from: slot, overwrite: false, gameIDs: [atv.id], paths: paths)
        XCTAssertFalse(snapshots.isEmpty)
        access.stop()
        try assertHolds(importPlan.destinationURL, files)
        XCTAssertEqual(snapshots, [])
    }

    /// Ancestor folders that all list empty still unpack and find nested PSP slots and accented battery saves.
    func testNestedEmptyListedFoldersUnpackSlotsAndBatterySaves() throws {
        let (_, files) = try makeSlot(in: "NestedPick/PSP/SAVEDATA")
        listsNothing(["NestedPick", "PSP", "SAVEDATA", "UCUS98648PROFILE00"])
        let pspBatch = try libraryImport(root.appendingPathComponent("NestedPick", isDirectory: true), games: [atv])
        XCTAssertEqual(pspBatch.items.map(\.game.id), [atv.id], "\(pspBatch.skipped) \(pspBatch.notes)")
        try assertHolds(paths.pspSavedataDirectory.appendingPathComponent("UCUS98648PROFILE00"), files)

        let emerald = LibraryGame(displayName: "Pokémon Emerald", systemID: .gba, relativePath: "Pokémon Emerald (USA).gba")
        let mario = LibraryGame(displayName: "Super Mario World", systemID: .snes, relativePath: "Super Mario World (USA).sfc")
        let saves = root.appendingPathComponent("Share/My Saves", isDirectory: true)
        let emeraldSave = Data((0..<131_072).map { UInt8($0 % 251) })
        let marioSave = Data((0..<2_048).map { UInt8($0 % 13) })
        try write("Game Boy Advance/Pokémon Emerald (USA).sav", data: emeraldSave, under: saves)
        try write("Super Nintendo/Old ones/Super Mario World (USA).srm", data: marioSave, under: saves)
        listsNothing(["My Saves"])
        let batteryBatch = try libraryImport(saves, games: [emerald, mario])
        XCTAssertEqual(batteryBatch.skipped, [])
        XCTAssertEqual(Set(batteryBatch.items.map(\.game.id)), [emerald.id, mario.id])
        XCTAssertEqual(try Data(contentsOf: paths.sramURL(forRelativeROMPath: emerald.relativePath)), emeraldSave)
        XCTAssertEqual(try Data(contentsOf: paths.sramURL(forRelativeROMPath: mario.relativePath)), marioSave)
    }

    /// Truly empty folders and cancelled empty-listed imports leave no unpacked snapshot behind.
    func testEmptyFolderAndCancelledEmptyListingLeaveNoSnapshot() throws {
        let empty = pick.appendingPathComponent("Empty", isDirectory: true)
        try fm.createDirectory(at: empty, withIntermediateDirectories: true)
        let found = plan([empty], games: [atv])
        XCTAssertEqual(found.items, [])
        XCTAssertEqual(found.skipped, [])
        XCTAssertEqual(snapshots, [])

        let (slot, _) = try makeSlot()
        listsNothing(["UCUS98648PROFILE00"])
        let cancellation = ImportCancellation()
        cancellation.cancel()
        XCTAssertThrowsError(try SaveGameImporter.validatePSPFolderContents(slot, fileManager: fm, cancellation: cancellation)) {
            XCTAssertTrue($0 is CancellationError, "\($0)")
        }
        XCTAssertEqual(snapshots, [])
    }

    /// When neither listing nor zip snapshot succeeds, import guides the user to copy locally; unreadable folders stay read errors.
    func testEmptyListingFallbackErrorAndUnreadableFolderError() throws {
        let (slot, _) = try makeSlot()
        listsNothing(["UCUS98648PROFILE00"])
        FolderSnapshot.take = { _ in throw CocoaError(.fileReadUnknown) }
        let message = "iOS listed “UCUS98648PROFILE00” as empty and couldn't give RetroPlay a copy of it. Copy the folder to On My iPhone in Files and import it from there."
        XCTAssertThrowsError(try SaveGameImporter().planImport(from: slot, for: atv, paths: paths, fileManager: fm)) {
            XCTAssertEqual($0 as? SaveGameImportError, .listedEmpty("UCUS98648PROFILE00"))
            XCTAssertEqual($0.localizedDescription, message)
        }
        let found = plan([slot], games: [atv])
        XCTAssertEqual(found.items, [])
        XCTAssertEqual(found.skipped.map(\.reason), [message])

        FolderWalk.bulkListing = nil
        FolderSnapshot.take = nil
        try lock(slot)
        XCTAssertThrowsError(try SaveGameImporter.validatePSPFolderContents(slot, fileManager: fm)) {
            XCTAssertTrue($0.localizedDescription.contains("couldn't be read"), $0.localizedDescription)
        }
    }

    /// Paths spelled through the /var symlink or its /private/var target both find nested PSP slots.
    func testAPickSpelledThroughTheVarLinkOrItsTargetFindsTheSlot() throws {
        _ = try makeSlot(in: "VarPick/PSP/SAVEDATA")
        let path = root.appendingPathComponent("VarPick", isDirectory: true).path
        guard path.hasPrefix("/private/var/") || path.hasPrefix("/var/") else {
            throw XCTSkip("the temporary folder isn't under the /var link here: \(path)")
        }
        let short = path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path
        for spelling in [short, "/private" + short] {
            let found = plan([URL(fileURLWithPath: spelling, isDirectory: true)], games: [atv])
            XCTAssertEqual(found.items.map(\.game.id), [atv.id], "\(spelling): \(found.skipped)")
        }
    }
}
