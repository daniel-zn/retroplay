// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// Properties of reading a PSP game's ID from its image (488538e: .cso games were read as if
/// they were plain .iso files, so their ID was never found).
final class PSPProductIDPropertyTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PSPProductIDPropertyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A .cso gives the same game ID as the plain .iso it compresses, whatever its block size, version, alignment and mix of deflated, LZ4 and stored blocks.
    func testCSOAndISOGiveTheSameIDForAnyBlockLayout() throws {
        try forAll(count: 40) { g in
            let rawID = Self.discID(&g)
            let expected = try XCTUnwrap(PSPProductIDNormalizer.normalize(rawID), rawID)
            let blockSize = g.pick([2048, 4096, 8192, 16384])
            let iso = Self.makeISO(sfo: DiscImageFixtures.makeParamSFO(discID: rawID), blockSize: blockSize, &g)
            let version: UInt8 = g.bool() ? 1 : 2
            let align = UInt8(g.int(0...6))
            let cso = DiscImageFixtures.makeCSO(iso, blockSize: blockSize, version: version, align: align) { _ in g.int(0..<3) }

            let isoURL = root.appendingPathComponent("\(UUID().uuidString).iso")
            let csoURL = root.appendingPathComponent("\(UUID().uuidString).cso")
            try iso.write(to: isoURL)
            try cso.write(to: csoURL)
            defer {
                try? FileManager.default.removeItem(at: isoURL)
                try? FileManager.default.removeItem(at: csoURL)
            }
            let fromISO = PSPProductIDExtractor.extract(from: isoURL)
            XCTAssertEqual(fromISO, .found(expected), "iso, \(rawID)")
            XCTAssertEqual(PSPProductIDExtractor.extract(from: csoURL), fromISO,
                           "cso v\(version), block \(blockSize), align \(align), \(rawID)")
        }
    }

    /// A cut-off .cso never crashes the reader and never gives another ID: it gives the game's ID or none.
    func testTruncatedCSOGivesTheIDOrNothing() throws {
        try forAll(count: 40) { g in
            let rawID = Self.discID(&g)
            let expected = try XCTUnwrap(PSPProductIDNormalizer.normalize(rawID), rawID)
            let blockSize = g.pick([2048, 4096, 8192])
            let iso = Self.makeISO(sfo: DiscImageFixtures.makeParamSFO(discID: rawID), blockSize: blockSize, &g)
            let cso = DiscImageFixtures.makeCSO(iso, blockSize: blockSize, version: g.bool() ? 1 : 2, align: UInt8(g.int(0...4))) { _ in g.int(0..<3) }
            let cut = cso.prefix(g.int(0...cso.count))

            let url = root.appendingPathComponent("\(UUID().uuidString).cso")
            try Data(cut).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let result = PSPProductIDExtractor.extract(from: url)
            XCTAssertTrue(result == .found(expected) || result == .notFound, "cut at \(cut.count) of \(cso.count): \(result)")
        }
    }

    /// A .cso with bytes overwritten anywhere never crashes the reader; anything it finds is a valid PSP game ID.
    func testCorruptedCSONeverCrashesAndGivesOnlyValidIDs() throws {
        try forAll(count: 40) { g in
            let rawID = Self.discID(&g)
            let blockSize = g.pick([2048, 4096])
            let iso = Self.makeISO(sfo: DiscImageFixtures.makeParamSFO(discID: rawID), blockSize: blockSize, &g)
            var cso = DiscImageFixtures.makeCSO(iso, blockSize: blockSize, version: g.bool() ? 1 : 2, align: UInt8(g.int(0...4))) { _ in g.int(0..<3) }
            for _ in 0..<g.int(1...8) { cso[g.int(0..<cso.count)] = g.byte() }

            let url = root.appendingPathComponent("\(UUID().uuidString).cso")
            try cso.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            switch PSPProductIDExtractor.extract(from: url) {
            case .found(let id): XCTAssertTrue(SaveGameImporter.isValidPSPGameID(id), id)
            case .notFound: break
            case .unsupportedFormat(let reason): XCTFail("a .cso is a supported format: \(reason)")
            }
        }
    }

    /// Random bytes named .iso or .cso (also behind a valid-looking CISO header) never crash the reader and give no ID.
    func testGarbageGivesNoID() throws {
        try forAll(count: 60) { g in
            var bytes = Data(g.bytes(g.pick([g.int(0...64), g.int(0...4096), g.int(30000...70000)])))
            if g.bool() {
                var header = Data("CISO".utf8)
                header.append(DiscImageFixtures.u32LE(24))
                header.append(DiscImageFixtures.u32LE(UInt32(g.int(0...(1 << 24)))))
                header.append(DiscImageFixtures.u32LE(0))
                header.append(DiscImageFixtures.u32LE(UInt32(g.pick([2048, 4096, 8192]))))
                header.append(contentsOf: [UInt8(g.int(1...2)), UInt8(g.int(0...8)), 0, 0])
                bytes = header + bytes
            }
            let url = root.appendingPathComponent("\(UUID().uuidString).\(g.pick(["iso", "cso", "ISO", "CSO"]))")
            try bytes.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            XCTAssertEqual(PSPProductIDExtractor.extract(from: url), .notFound, "\(bytes.count) bytes")
        }
    }

    // MARK: - Generators

    private static func discID(_ g: inout PropertyGenerator) -> String {
        var id = g.pick(["UC", "UL", "NP"]) + g.pick(["US", "ES", "JS", "JM", "KS", "AS"])
        if g.bool(0.3) { id += "-" }
        id += g.string(5...5, from: "0123456789")
        return g.bool(0.2) ? id.lowercased() : id
    }

    /// An ISO 9660 image with PVD at sector 16 and root, PSP_GAME, PARAM.SFO at random sectors.
    private static func makeISO(sfo: Data, blockSize: Int, _ g: inout PropertyGenerator) -> Data {
        let sector = 2048
        let places = Array(g.shuffled(Array(17...60)).prefix(3))
        let (rootLBA, gameLBA, sfoLBA) = (places[0], places[1], places[2])
        let perBlock = blockSize / sector
        let minimum = max(61, g.int(61...200))
        let sectors = (minimum + perBlock - 1) / perBlock * perBlock
        var iso = g.bool() ? Data(g.bytes(sectors * sector)) : Data(count: sectors * sector)

        func put(_ bytes: Data, at offset: Int) { iso.replaceSubrange(offset..<(offset + bytes.count), with: bytes) }
        func directory(_ wanted: Data, at lba: Int, _ g: inout PropertyGenerator) {
            var records = (0..<g.int(0...5)).map { _ in
                DiscImageFixtures.isoDirectoryRecord(
                    name: g.pick(["ICON0.PNG;1", "PIC1.PNG;1", "EBOOT.BIN;1", "UMD_DATA.BIN", "SYSDIR", "USRDIR"]),
                    lba: UInt32(g.int(17...60)), size: UInt32(g.int(1...4096)), isDir: false
                )
            }
            records.insert(wanted, at: g.int(0...records.count))
            put(Data(count: sector), at: lba * sector)
            put(records.reduce(Data(), +), at: lba * sector)
        }

        put(Data(count: sector), at: 16 * sector)
        put(Data([1]) + Data("CD001".utf8), at: 16 * sector)
        put(DiscImageFixtures.isoDirectoryRecord(name: "\0", lba: UInt32(rootLBA), size: UInt32(sector), isDir: true), at: 16 * sector + 156)
        directory(DiscImageFixtures.isoDirectoryRecord(name: "PSP_GAME", lba: UInt32(gameLBA), size: UInt32(sector), isDir: true), at: rootLBA, &g)
        directory(DiscImageFixtures.isoDirectoryRecord(name: "PARAM.SFO;1", lba: UInt32(sfoLBA), size: UInt32(sfo.count), isDir: false), at: gameLBA, &g)
        put(sfo, at: sfoLBA * sector)
        return iso
    }
}
