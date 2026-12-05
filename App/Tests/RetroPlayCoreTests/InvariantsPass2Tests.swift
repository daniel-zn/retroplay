// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation
import XCTest
@testable import RetroPlayCore

final class InvariantsPass2Tests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("rp-inv2-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? fm.removeItem(at: root) }
    }

    // MARK: - Audio (B1 / B7 / non-finite rates)

    /// AudioRenderState outputs silence without trapping on non-finite or non-positive rates, primes at high rates, and reprimes after pause.
    func testAudioRenderGuardsNonFiniteAndHighRatesAndReprimes() {
        let ring = AudioRingBuffer(capacity: 16_384)
        let state = AudioRenderState(ring: ring, outputRate: 44_100)
        var left = [Float](repeating: 1, count: 256)
        var right = [Float](repeating: 1, count: 256)

        for bad in [Double.nan, .infinity, -.infinity, 0, -44_100] {
            state.sourceRateBits.store(bad.bitPattern, ordering: .relaxed)
            let samples = [Int16](repeating: 1000, count: 512 * 2)
            samples.withUnsafeBufferPointer { _ = ring.write($0.baseAddress!, count: 512) }
            let silent = left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    state.render(frameCount: 256, left: l.baseAddress!, right: r.baseAddress!)
                }
            }
            XCTAssertTrue(silent, "rate \(bad) must produce silence")
            XCTAssertEqual(ring.availableFrames, 0)
        }

        // Rate above 327 kHz where 50 ms would exceed the 16,384-frame ring (B1 liveness).
        state.sourceRateBits.store((400_000.0).bitPattern, ordering: .relaxed)
        let fill = [Int16](repeating: 8_192, count: 9_000 * 2)
        fill.withUnsafeBufferPointer { _ = ring.write($0.baseAddress!, count: 9_000) }
        let highRateSilent = left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                state.render(frameCount: 64, left: l.baseAddress!, right: r.baseAddress!)
            }
        }
        XCTAssertFalse(highRateSilent, "high source rate must still prime within half the ring")

        // After pause requests a reprime, a tiny refill stays quiet until target is reached again.
        ring.reset()
        state.requestReprime()
        let tiny = [Int16](repeating: 8_192, count: 64 * 2)
        tiny.withUnsafeBufferPointer { _ = ring.write($0.baseAddress!, count: 64) }
        state.sourceRateBits.store((44_100.0).bitPattern, ordering: .relaxed)
        let afterPauseSilent = left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                state.render(frameCount: 64, left: l.baseAddress!, right: r.baseAddress!)
            }
        }
        XCTAssertTrue(afterPauseSilent, "reprime after pause must wait for target fill before outputting")
    }

    // MARK: - Input & Core Math

    /// PadHitTesting returns neutral coordinates without trapping or producing NaN on non-finite inputs and deadzone >= 1.
    func testPadHitTestingGuardsNonFiniteAndDegenerateInputs() {
        let d = PadHitTesting.dpad(dx: .nan, dy: 20)
        XCTAssertFalse(d.up || d.down || d.left || d.right)

        let a1 = PadHitTesting.analog(dx: .nan, dy: 0, radius: 40)
        let a2 = PadHitTesting.analog(dx: .infinity, dy: 0, radius: 40)
        XCTAssertEqual(a1.x, 0); XCTAssertEqual(a1.y, 0)
        XCTAssertEqual(a2.x, 0); XCTAssertEqual(a2.y, 0)

        let c1 = PadHitTesting.circleToSquare(x: .infinity, y: 0)
        let c2 = PadHitTesting.circleToSquare(x: .nan, y: 1)
        XCTAssertEqual(c1.x, 0); XCTAssertEqual(c1.y, 0)
        XCTAssertEqual(c2.x, 0); XCTAssertEqual(c2.y, 0)

        let u1 = PadHitTesting.analogUnit(dx: 50, dy: 0, radius: 40, deadzone: 1.0)
        let u2 = PadHitTesting.analogUnit(dx: 50, dy: 0, radius: 40, deadzone: 1.5)
        let u3 = PadHitTesting.analogUnit(dx: .nan, dy: 0, radius: 40, deadzone: 0.1)
        XCTAssertEqual(u1.x, 0); XCTAssertEqual(u1.y, 0)
        XCTAssertEqual(u2.x, 0); XCTAssertEqual(u2.y, 0)
        XCTAssertEqual(u3.x, 0); XCTAssertEqual(u3.y, 0)

        let t1 = PadHitTesting.ndsTouch(x: .nan, y: 10, width: 100, height: 100)
        let t2 = PadHitTesting.ndsTouch(x: .infinity, y: 10, width: 100, height: 100)
        XCTAssertEqual(t1.x, 0); XCTAssertEqual(t1.y, 0)
        XCTAssertEqual(t2.x, 0); XCTAssertEqual(t2.y, 0)
    }

    /// PSPRenderResolution.auto clamps non-finite and overflow-sized display pixel bounds without trapping.
    func testPSPRenderResolutionGuardsNonFiniteAndHugeSizes() {
        XCTAssertEqual(
            PSPRenderResolution.auto.scale(forDisplayPixels: CGSize(width: CGFloat.infinity, height: 1000)),
            PSPRenderResolution.autoFallbackScale
        )
        XCTAssertEqual(
            PSPRenderResolution.auto.scale(forDisplayPixels: CGSize(width: CGFloat.nan, height: 1000)),
            PSPRenderResolution.autoFallbackScale
        )
        XCTAssertEqual(
            PSPRenderResolution.auto.scale(forDisplayPixels: CGSize(width: CGFloat.greatestFiniteMagnitude, height: 1000)),
            PSPRenderResolution.autoMaximumScale
        )
    }

    /// TitleGlitch returns nil immediately for non-finite timestamps instead of looping forever.
    func testTitleGlitchGuardsNonFiniteTime() {
        let glitch = TitleGlitch(seed: 42)
        XCTAssertNil(glitch.frame(at: .infinity, glyphs: 8, reduceMotion: false))
        XCTAssertNil(glitch.frame(at: .nan, glyphs: 8, reduceMotion: false))
        XCTAssertNil(glitch.nextChange(after: .infinity, reduceMotion: false))
        XCTAssertNil(glitch.nextChange(after: .nan, reduceMotion: false))
    }

    // MARK: - Migrations, Save Isolation, and Cleanup (F5, F7, F11, F15, D3)

    /// Migrating Documents/Cache moves RetroPlay's boxart and psp caches while leaving unrelated user files intact (invariant F5).
    func testMigrationPreservesUserFilesInLegacyCacheDirectory() throws {
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let support = root.appendingPathComponent("Support", isDirectory: true)
        let legacyCache = documents.appendingPathComponent("Cache", isDirectory: true)
        try fm.createDirectory(at: legacyCache.appendingPathComponent("psp", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: legacyCache.appendingPathComponent("boxart", isDirectory: true), withIntermediateDirectories: true)
        try Data("shader".utf8).write(to: legacyCache.appendingPathComponent("psp/shader.bin"))
        try Data("art".utf8).write(to: legacyCache.appendingPathComponent("boxart/cover.jpg"))
        let userFile = legacyCache.appendingPathComponent("my-notes.txt")
        try Data("keep me".utf8).write(to: userFile)

        let paths = SavePaths(fileManager: fm, documentsURL: documents, supportURL: support)
        try paths.migrateAppDataOutOfDocuments(fileManager: fm)

        XCTAssertTrue(fm.fileExists(atPath: support.appendingPathComponent("Cache/psp/shader.bin").path))
        XCTAssertTrue(fm.fileExists(atPath: support.appendingPathComponent("Cache/boxart/cover.jpg").path))
        XCTAssertFalse(fm.fileExists(atPath: legacyCache.appendingPathComponent("psp").path))
        XCTAssertFalse(fm.fileExists(atPath: legacyCache.appendingPathComponent("boxart").path))
        XCTAssertEqual(try Data(contentsOf: userFile), Data("keep me".utf8))
    }

    /// A colliding .cue disc import renames its sheet to match its unique folder so saves and cleanup never collide (invariant F11).
    @MainActor
    func testCueFolderImportRenamesSheetToAvoidBaseNameCollision() throws {
        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        let inbox = root.appendingPathComponent("Inbox", isDirectory: true)
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)

        let gba = inbox.appendingPathComponent("Crash.gba")
        try Data("gba-rom".utf8).write(to: gba)
        let first = try store.importSummary(from: [gba])
        XCTAssertEqual(first.added.map(\.relativePath), ["Crash.gba"])

        let bin = inbox.appendingPathComponent("Crash.bin")
        let cue = inbox.appendingPathComponent("Crash.cue")
        try Data("ps1-track-bytes".utf8).write(to: bin)
        try Data("FILE \"Crash.bin\" BINARY\n  TRACK 01 MODE2/2352\n".utf8).write(to: cue)
        let second = try store.importSummary(from: [bin, cue])
        XCTAssertEqual(second.added.map(\.relativePath), ["Crash-1/Crash-1.cue"])

        let gbaGame = try XCTUnwrap(first.added.first)
        let ps1Game = try XCTUnwrap(second.added.first)
        XCTAssertNotEqual(
            GameArtifactCleanup.baseName(of: gbaGame.relativePath),
            GameArtifactCleanup.baseName(of: ps1Game.relativePath)
        )

        let paths = SavePaths(fileManager: fm, documentsURL: root)
        let gbaSave = paths.sramURL(forRelativeROMPath: gbaGame.relativePath)
        let ps1Save = paths.sramURL(forRelativeROMPath: ps1Game.relativePath)
        try fm.createDirectory(at: ps1Save.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("gba-save".utf8).write(to: gbaSave)
        try Data("ps1-save".utf8).write(to: ps1Save)

        try GameArtifactCleanup.removeArtifacts(for: ps1Game, paths: paths, otherGames: [gbaGame], fileManager: fm)
        XCTAssertFalse(fm.fileExists(atPath: ps1Save.path), "deleting Crash-1/Crash-1.cue must delete its own save")
        XCTAssertTrue(fm.fileExists(atPath: gbaSave.path), "Crash.gba's save must stay intact")
    }

    /// Reconciling the Games folder sweeps orphan .importing-* artifacts when idle and drops removed game IDs from missingGameIDs (invariant F7).
    @MainActor
    func testReconcileSweepsOrphansAndDropsRemovedMissingIDs() async throws {
        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        let inbox = root.appendingPathComponent("Inbox", isDirectory: true)
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        let rom = inbox.appendingPathComponent("Solo.gba")
        try Data("rom".utf8).write(to: rom)
        let added = try XCTUnwrap(try store.importFiles(from: [rom]).first)

        let orphan = store.gamesDirectoryURL.appendingPathComponent(".importing-leftover.gba")
        try Data("partial".utf8).write(to: orphan)
        try fm.removeItem(at: store.absoluteURL(for: added))

        await store.reconcileWithGamesFolder()
        XCTAssertFalse(fm.fileExists(atPath: orphan.path))
        XCTAssertTrue(store.missingGameIDs.contains(added.id))

        try store.remove(added)
        await store.reconcileWithGamesFolder()
        XCTAssertFalse(store.missingGameIDs.contains(added.id))
    }

    /// InGameSave.lastSaved uses the longest-prefix PSP owner across the library so a shorter ID never shows a longer ID's save date (invariant D3).
    func testInGameSaveLastSavedUsesLongestMatchingPSPProductID() throws {
        let paths = SavePaths(fileManager: fm, documentsURL: root)
        try paths.ensureDirectories(fileManager: fm)
        let shorter = LibraryGame(displayName: "Short", systemID: .psp, relativePath: "Short.iso", pspProductID: "ULUS10041")
        let longer = LibraryGame(displayName: "Long", systemID: .psp, relativePath: "Long.iso", pspProductID: "ULUS1004101")

        let slot = paths.pspSavedataDirectory.appendingPathComponent("ULUS1004101DATA00", isDirectory: true)
        try fm.createDirectory(at: slot, withIntermediateDirectories: true)
        try Data("sfo".utf8).write(to: slot.appendingPathComponent("PARAM.SFO"))

        XCTAssertNil(InGameSave.lastSaved(for: shorter, in: [shorter, longer], paths: paths, fileManager: fm))
        XCTAssertNotNil(InGameSave.lastSaved(for: longer, in: [shorter, longer], paths: paths, fileManager: fm))
    }

    /// Merging an N64 save part fails cleanly instead of falling back to a blank combined save when the existing save cannot be read (invariant F15).
    func testN64PartialSaveMergeFailsInsteadOfWipingWhenExistingSaveUnreadable() throws {
        let paths = SavePaths(fileManager: fm, documentsURL: root)
        try paths.ensureDirectories(fileManager: fm)
        let game = LibraryGame(displayName: "Mario", systemID: .n64, relativePath: "Mario.z64")
        let dest = paths.n64SRAMURL(forRelativeROMPath: game.relativePath)
        // A directory at the save path makes fileExists true while Data(contentsOf:) throws.
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)

        let srcDir = root.appendingPathComponent("ImportSrc", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let eep = srcDir.appendingPathComponent("Mario.eep")
        try Data(repeating: 0x5A, count: 2048).write(to: eep)

        let importer = LibrarySaveImporter()
        let scan = SaveFolderScanner.scan([srcDir], fileManager: fm)
        let batch = importer.plan(scan, games: [game], paths: paths, fileManager: fm)
        XCTAssertEqual(batch.items.count, 1)

        let outcome = importer.commit(batch, replaceExisting: true, paths: paths, fileManager: fm)
        XCTAssertTrue(outcome.imported.isEmpty, "unreadable existing combined save must not be overwritten with a blank merge")
        XCTAssertEqual(outcome.failed.count, 1)
    }

    /// A failed saveState removes its temporary staging file instead of leaving .tmp behind on disk.
    func testFailedSaveStateCleansUpTemporaryFile() async throws {
        let prior = NativeDriverRegistry.factory(for: .gba)
        defer { if let prior { NativeDriverRegistry.register(.gba, factory: prior) } }
        NativeDriverRegistry.register(.gba) { FailingSaveStateDriver() }
        let core = NativeEmulatorCore(systemID: .gba)
        let rom = root.appendingPathComponent("Test.gba")
        try Data("rom".utf8).write(to: rom)
        let paths = SavePaths(fileManager: fm, documentsURL: root)
        try await core.loadROM(at: rom, saves: paths)

        let dest = root.appendingPathComponent("slot0.state")
        do {
            try await core.saveState(to: dest)
            XCTFail("expected saveState to throw")
        } catch {}

        await core.stopAndWait()
        XCTAssertFalse(fm.fileExists(atPath: dest.appendingPathExtension("tmp").path))
        XCTAssertFalse(fm.fileExists(atPath: dest.path))
    }

    /// Background imports keep importActivityCount positive while running and restore it to zero on completion (invariant L3).
    @MainActor
    func testImportActivityCountReturnsToZeroAfterBackgroundImport() async throws {
        let store = LibraryStore(fileManager: fm, documentsDirectoryURL: root)
        let inbox = root.appendingPathComponent("Inbox", isDirectory: true)
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        let rom = inbox.appendingPathComponent("Test.gba")
        try Data("rom".utf8).write(to: rom)

        XCTAssertEqual(store.importActivityCount, 0)
        _ = try await store.importInBackground(from: [rom])
        XCTAssertEqual(store.importActivityCount, 0)
    }
}

private final class FailingSaveStateDriver: NativeEmulatorDriver {
    var frameRate: Double { 60 }
    var audioSampleRate: Double { 44_100 }
    var supportsSaveStates: Bool { true }
    func load(romURL: URL, saves: SavePaths) throws {}
    func setInput(_ input: EmulatorInputState) {}
    func runFrame() {}
    func readAudio(into buffer: UnsafeMutablePointer<Int16>, maxFrames: Int) -> Int { 0 }
    func copyVideo(into buffer: VideoFrameBuffer) -> Bool { false }
    func saveState(to url: URL) throws {
        try Data("partial".utf8).write(to: url)
        throw EmulatorCoreError.romLoadFailed("simulated write failure")
    }
    func loadState(from url: URL) throws {}
    func tearDown() {}
}
