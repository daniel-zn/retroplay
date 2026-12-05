// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import XCTest
@testable import RetroPlayCore

final class CoverArtTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var store: CoverArtStore!

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("rp-cover-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        store = CoverArtStore(fileManager: fm, documentsDirectoryURL: root)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    private func writeTemp(_ name: String, _ data: Data) throws -> URL {
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    /// GBA and N64 ROMs return nil because they carry no embedded cover art.
    func testGBAAndN64HaveNoEmbeddedCover() throws {
        let gba = try writeTemp("empty.gba", Data("FAKEGBA".utf8))
        let n64 = try writeTemp("empty.z64", Data("FAKEN64".utf8))
        XCTAssertNil(CoverArtExtractor.extractImageData(from: gba, system: .gba))
        XCTAssertNil(CoverArtExtractor.extractImageData(from: n64, system: .n64))
    }

    /// Compressed CSO images are skipped locally without network requests.
    func testCSOIsSkippedWithoutNetwork() throws {
        let url = try writeTemp("game.cso", Data("CISO".utf8) + Data(repeating: 0, count: 64))
        XCTAssertNil(CoverArtExtractor.extractImageData(from: url, system: .psp))
    }

    /// PSP PBP ICON0.PNG is extracted locally as PNG bytes.
    func testPBPIcon0IsExtractedLocally() throws {
        let png = try XCTUnwrap(CoverArtPNG.encodeRGBA(
            width: 2, height: 2,
            pixels: [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 0, 255]
        ))
        let url = try writeTemp("game.pbp", DiscImageFixtures.makePBP(icon0: png))
        let extracted = try XCTUnwrap(CoverArtExtractor.extractImageData(from: url, system: .psp))
        XCTAssertTrue(extracted.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }

    /// PSP ISO 9660 ICON0.PNG is extracted locally without modifying the PNG payload.
    func testISO9660Icon0IsExtractedLocally() throws {
        let png = try XCTUnwrap(CoverArtPNG.encodeRGBA(width: 2, height: 2, pixels: Array(repeating: 180, count: 16)))
        let url = try writeTemp("game.iso", DiscImageFixtures.makeISO(rootFile: ("ICON0.PNG", png), sectors: 24))
        XCTAssertEqual(CoverArtExtractor.extractImageData(from: url, system: .psp), png)
    }

    /// NDS ROM banner icon and palette decode into a valid PNG.
    func testNDSBannerBecomesPNG() throws {
        var rom = Data(repeating: 0, count: 0x800)
        rom[0x68] = 0x00; rom[0x69] = 0x02 // Banner at 0x200
        rom[0x200 + 0x20] = 0x11
        rom[0x200 + 0x220 + 2] = 0xFF; rom[0x200 + 0x220 + 3] = 0x7F // Palette index 1 = white (RGB555)
        let url = try writeTemp("game.nds", rom)
        let extracted = try XCTUnwrap(CoverArtExtractor.extractImageData(from: url, system: .nds))
        XCTAssertTrue(extracted.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }

    /// Installing cover art from a ROM stores it with .rom origin and makes it displayable.
    func testROMCoverIsInstalledWithROMOrigin() throws {
        let id = UUID()
        let png = try XCTUnwrap(CoverArtPNG.encodeRGBA(width: 2, height: 2, pixels: Array(repeating: 40, count: 16)))
        let romURL = try writeTemp("game.pbp", DiscImageFixtures.makePBP(icon0: png))
        XCTAssertTrue(try store.installFromGameFile(gameID: id, fileURL: romURL, system: .psp))
        XCTAssertEqual(store.origin(forGameID: id), .rom)
        XCTAssertTrue(store.hasCover(forGameID: id))
        XCTAssertEqual(store.displayableCoverURL(forGameID: id), store.coverURL(forGameID: id))
    }

    /// Legacy covers without an origin sidecar remain displayable and removable.
    func testLegacyCoverWithoutOriginIsNotMisclassifiedAsScreenshot() throws {
        let id = UUID()
        try store.ensureDirectory()
        try Data("legacy-user-cover".utf8).write(to: store.coverURL(forGameID: id))
        XCTAssertTrue(store.hasCover(forGameID: id))
        XCTAssertNil(store.origin(forGameID: id))
        XCTAssertEqual(store.displayableCoverURL(forGameID: id), store.coverURL(forGameID: id))
        try store.removeCover(forGameID: id)
        XCTAssertFalse(store.hasCover(forGameID: id))
    }

    /// Screenshot-origin covers are suppressed from display while remaining removable.
    func testScreenshotOriginCoverIsIgnoredButRemainsRemovable() throws {
        let id = UUID()
        try store.ensureDirectory()
        try Data("old-frame-cover".utf8).write(to: store.coverURL(forGameID: id))
        try "frame".write(to: store.originURL(forGameID: id), atomically: true, encoding: .utf8)

        XCTAssertTrue(store.hasCover(forGameID: id))
        XCTAssertEqual(store.origin(forGameID: id), .frame)
        XCTAssertNil(store.displayableCoverURL(forGameID: id))
        try store.removeCover(forGameID: id)
        XCTAssertFalse(store.hasCover(forGameID: id))
    }
    /// `decodedCover(forGameID:)` decodes box art, custom, ROM, and legacy covers with exact `isBoxArt` flags, skipping frame markers and missing files.
    func testDecodedCoverClassifiesOriginsAndSkipsFrames() throws {
        let png = try XCTUnwrap(CoverArtPNG.encodeRGBA(
            width: 4,
            height: 4,
            pixels: Array(repeating: 128, count: 4 * 4 * 4)
        ))

        let missingID = UUID()
        XCTAssertNil(store.decodedCover(forGameID: missingID))

        let boxID = UUID()
        XCTAssertTrue(try store.installBoxArt(png, forGameID: boxID))
        let decodedBox = try XCTUnwrap(store.decodedCover(forGameID: boxID))
        XCTAssertTrue(decodedBox.isBoxArt)
        XCTAssertEqual(decodedBox.image.width, 4)

        let customID = UUID()
        XCTAssertTrue(try store.installCustom(png, forGameID: customID))
        let decodedCustom = try XCTUnwrap(store.decodedCover(forGameID: customID))
        XCTAssertTrue(decodedCustom.isBoxArt)

        let romID = UUID()
        let pbpURL = try writeTemp("icon.pbp", DiscImageFixtures.makePBP(icon0: png))
        XCTAssertTrue(try store.installFromGameFile(gameID: romID, fileURL: pbpURL, system: .psp))
        let decodedROM = try XCTUnwrap(store.decodedCover(forGameID: romID))
        XCTAssertFalse(decodedROM.isBoxArt)

        let legacyID = UUID()
        try fm.copyItem(at: store.coverURL(forGameID: boxID), to: store.coverURL(forGameID: legacyID))
        let decodedLegacy = try XCTUnwrap(store.decodedCover(forGameID: legacyID))
        XCTAssertFalse(decodedLegacy.isBoxArt)

        let frameID = UUID()
        try fm.copyItem(at: store.coverURL(forGameID: boxID), to: store.coverURL(forGameID: frameID))
        try "frame".write(to: store.originURL(forGameID: frameID), atomically: true, encoding: .utf8)
        XCTAssertNil(store.decodedCover(forGameID: frameID))
    }
}
