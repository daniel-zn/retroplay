// SPDX-License-Identifier: GPL-3.0-or-later
import Compression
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
            let iso = Self.makeISO(sfo: PSPProductIDTests.makeParamSFO(discID: rawID), blockSize: blockSize, &g)
            let version: UInt8 = g.bool() ? 1 : 2
            let align = UInt8(g.int(0...6))
            let cso = Self.makeCSO(iso, blockSize: blockSize, version: version, align: align, &g)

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
            let iso = Self.makeISO(sfo: PSPProductIDTests.makeParamSFO(discID: rawID), blockSize: blockSize, &g)
            let cso = Self.makeCSO(iso, blockSize: blockSize, version: g.bool() ? 1 : 2, align: UInt8(g.int(0...4)), &g)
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
            let iso = Self.makeISO(sfo: PSPProductIDTests.makeParamSFO(discID: rawID), blockSize: blockSize, &g)
            var cso = Self.makeCSO(iso, blockSize: blockSize, version: g.bool() ? 1 : 2, align: UInt8(g.int(0...4)), &g)
            for _ in 0..<g.int(1...8) {
                cso[g.int(0..<cso.count)] = g.byte()
            }

            let url = root.appendingPathComponent("\(UUID().uuidString).cso")
            try cso.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            switch PSPProductIDExtractor.extract(from: url) {
            case .found(let id):
                XCTAssertTrue(SaveGameImporter.isValidPSPGameID(id), id)
            case .notFound:
                break
            case .unsupportedFormat(let reason):
                XCTFail("a .cso is a supported format: \(reason)")
            }
        }
    }

    /// Random bytes named .iso or .cso (also behind a valid-looking CISO header) never crash the reader and give no ID.
    func testGarbageGivesNoID() throws {
        try forAll(count: 60) { g in
            var bytes = Data(g.bytes(g.pick([g.int(0...64), g.int(0...4096), g.int(30000...70000)])))
            if g.bool() {
                var header = Data("CISO".utf8)
                header.append(Self.u32LE(24))
                header.append(Self.u32LE(UInt32(g.int(0...(1 << 24)))))
                header.append(Self.u32LE(0))
                header.append(Self.u32LE(UInt32(g.pick([2048, 4096, 8192]))))
                header.append(contentsOf: [UInt8(g.int(1...2)), UInt8(g.int(0...8)), 0, 0])
                bytes = header + bytes
            }
            let url = root.appendingPathComponent("\(UUID().uuidString).\(g.pick(["iso", "cso", "ISO", "CSO"]))")
            try bytes.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            XCTAssertEqual(PSPProductIDExtractor.extract(from: url), .notFound, "\(bytes.count) bytes")
        }
    }

    /// PSPProductIDNormalizer accepts only ASCII IDs, rejects non-ASCII lookalikes (ß, ﬁ, Arabic digits, trailing newlines) and is idempotent (invariant D1).
    func testNormalizerAcceptsOnlyASCIIAndIsIdempotent() {
        let nonASCII = ["ß", "ﬁ", "١", "٢", "０", "Ａ", "Ü", "\u{200B}"]
        forAll(count: 400) { g in
            let candidate: String
            switch g.int(0...4) {
            case 0:
                candidate = g.hostileString(0...24)
            case 1:
                // Valid ID with optional whitespace / hyphens / lowercase
                var id = Self.discID(&g)
                if g.bool(0.3) { id = "  " + id + (g.bool() ? "\n" : " ") }
                candidate = id
            case 2:
                // Near-valid ID polluted with a non-ASCII character (e.g. UCUß10041, NPUH01١٢)
                var chars = Array(Self.discID(&g))
                let pos = g.int(0..<chars.count)
                chars[pos] = Character(g.pick(nonASCII))
                candidate = String(chars)
            case 3:
                // Valid ID followed by a newline and extra junk, or a lone trailing newline inside
                candidate = Self.discID(&g) + "\n" + (g.bool() ? g.string(0...4, from: "A0") : "")
            default:
                // Prefix-only or over-long IDs
                let base = g.pick(["UC", "UL", "NP", "EP", "EB", "HB", "NPUH", "NPEG", "NPHH", "XX"])
                candidate = base + g.string(0...14, from: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_ß١\n")
            }

            if let normalized = PSPProductIDNormalizer.normalize(candidate) {
                XCTAssertTrue(
                    normalized.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) },
                    "D1 violated: non-[A-Z0-9] normalized ID '\(normalized)' from '\(candidate.debugDescription)'"
                )
                XCTAssertTrue(SaveGameImporter.isValidPSPGameID(normalized), normalized)
                XCTAssertEqual(PSPProductIDNormalizer.normalize(normalized), normalized, "D1: normalize must be idempotent")
                let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                XCTAssertTrue(
                    trimmed.allSatisfy(\.isASCII),
                    "D1 violated: non-ASCII input '\(candidate.debugDescription)' normalized to '\(normalized)'"
                )
            }
        }
    }

    /// Overlapping PSP product IDs (e.g. ULUS10041 vs ULUS1004101) agree on longest-matching-prefix ownership across pspSaveFolderOwner, PSPSavedataInventory and GameArtifactCleanup (invariant D3).
    func testOverlappingPSPProductIDsAgreeAcrossOwnerInventoryAndCleanup() throws {
        let fm = FileManager.default
        try forAll(count: 60) { g in
            let caseRoot = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: caseRoot, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: caseRoot) }
            let paths = SavePaths(fileManager: fm, documentsURL: caseRoot)
            try paths.ensureDirectories(fileManager: fm)

            // Build a short 9-char ID, a longer 11-char ID extending it, and 1-2 unrelated IDs.
            let prefix = g.pick(["UL", "UC", "NP"]) + g.pick(["US", "ES", "JS"])
            let digits = g.string(5...5, from: "0123456789")
            let shortID = prefix + digits
            let longID = shortID + g.string(2...2, from: "0123456789")
            var otherDigits = g.string(5...5, from: "0123456789")
            if otherDigits == digits { otherDigits = "99999" }
            let otherID = prefix + otherDigits

            let ids = g.shuffled([shortID, longID, otherID])
            var games: [LibraryGame] = []
            for (idx, id) in ids.enumerated() {
                let name = "Game\(idx)-\(id).iso"
                try Data("ISO".utf8).write(to: paths.gamesDirectory.appendingPathComponent(name))
                games.append(LibraryGame(displayName: "Game \(idx)", systemID: .psp, relativePath: name, pspProductID: id))
            }

            // Generate SAVEDATA folders covering short, long, other, and unowned folders.
            var folderNames: Set<String> = [
                shortID,
                shortID + "DATA00",
                shortID + "_SYS",
                longID,
                otherID + "01",
                "UCUS99999DATA01",
            ]
            for _ in 0..<g.int(0...4) {
                let base = g.pick([shortID, longID, otherID, "ULUS88888"])
                let suffix = g.pick(["", "DATA00", "SAVE01", "-CFG", "_0"])
                let name = base + suffix
                if SaveGameImporter.isValidPSPSaveFolderName(name) {
                    folderNames.insert(name)
                }
            }

            for name in folderNames {
                let dir = paths.pspSavedataDirectory.appendingPathComponent(name, isDirectory: true)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                try Data("SFO".utf8).write(to: dir.appendingPathComponent("PARAM.SFO"))
            }

            let inventory = try PSPSavedataInventory.scan(games: games, paths: paths, fileManager: fm)
            let ownedSet = Set(ids)
            for slot in inventory.slots {
                let expectedOwner = SaveGameImporter.pspSaveFolderOwner(slot.folderName, among: ownedSet)
                if let expectedOwner {
                    XCTAssertEqual(slot.productID, expectedOwner, "D3: inventory owner mismatch for \(slot.folderName)")
                    XCTAssertFalse(inventory.unownedProductIDs.contains(slot.folderName))
                } else {
                    XCTAssertTrue(inventory.unownedProductIDs.contains(slot.folderName))
                }
            }
            // Specifically: folder named `longID` must belong to `longID`, never `shortID`.
            XCTAssertEqual(SaveGameImporter.pspSaveFolderOwner(longID, among: ownedSet), longID)

            // Deleting the shortID game must delete ONLY folders owned by shortID, keeping longID's, otherID's, and unowned folders.
            let shortGame = try XCTUnwrap(games.first { $0.pspProductID == shortID })
            try GameArtifactCleanup.removeArtifacts(for: shortGame, paths: paths, otherGames: games, fileManager: fm)
            for name in folderNames {
                let exists = fm.fileExists(atPath: paths.pspSavedataDirectory.appendingPathComponent(name).path)
                let owner = SaveGameImporter.pspSaveFolderOwner(name, among: ownedSet)
                if owner == shortID {
                    XCTAssertFalse(exists, "D3: shortID-owned folder \(name) should have been removed")
                } else {
                    XCTAssertTrue(exists, "D3: folder \(name) (owner \(owner ?? "none")) must survive deleting \(shortID)")
                }
            }
        }
    }

    /// PSPParamSFO.discID and title return identical results on arbitrary non-zero-startIndex Data slices as on zero-based Data (invariant D9).
    func testParamSFOParsesNonZeroStartIndexSlicesIdentically() {
        forAll(count: 150) { g in
            let sfo: Data
            if g.bool(0.75) {
                let rawID = Self.discID(&g)
                let title = g.bool(0.7) ? g.string(1...18, from: "ABCDEF abcdef 0123456789:-'é漢字") : ""
                sfo = Self.makeParamSFO(entries: [("DISC_ID", rawID), ("TITLE", title)])
            } else {
                // Corrupt / truncated / random bytes
                sfo = Data(g.bytes(g.int(0...128)))
            }
            let prefixLen = g.int(1...97)
            let suffixLen = g.int(0...41)
            let padded = Data(g.bytes(prefixLen)) + sfo + Data(g.bytes(suffixLen))
            let slice = padded[prefixLen..<(prefixLen + sfo.count)]
            XCTAssertEqual(slice.startIndex, prefixLen)

            XCTAssertEqual(PSPParamSFO.discID(from: slice), PSPParamSFO.discID(from: sfo), "D9: discID differs on slice")
            XCTAssertEqual(PSPParamSFO.title(from: slice), PSPParamSFO.title(from: sfo), "D9: title differs on slice")
        }
    }

    private static func makeParamSFO(entries: [(String, String)]) -> Data {
        var keyTable = Data()
        var dataTable = Data()
        var keyOffsets: [UInt16] = []
        var dataOffsets: [UInt32] = []
        var dataLengths: [UInt32] = []
        for (k, v) in entries {
            keyOffsets.append(UInt16(keyTable.count))
            keyTable.append(Data((k + "\0").utf8))
            dataOffsets.append(UInt32(dataTable.count))
            let vData = Data((v + "\0").utf8)
            dataLengths.append(UInt32(vData.count))
            dataTable.append(vData)
        }
        let headerSize = 20
        let indexTableSize = entries.count * 16
        let keyTableOffset = headerSize + indexTableSize
        let dataTableOffset = keyTableOffset + keyTable.count

        var out = Data()
        out.append(u32LE(0x46535000))
        out.append(u32LE(0x00000101))
        out.append(u32LE(UInt32(keyTableOffset)))
        out.append(u32LE(UInt32(dataTableOffset)))
        out.append(u32LE(UInt32(entries.count)))
        for i in 0..<entries.count {
            out.append(withUnsafeBytes(of: keyOffsets[i].littleEndian) { Data($0) })
            out.append(withUnsafeBytes(of: UInt16(4).littleEndian) { Data($0) })
            out.append(u32LE(dataLengths[i]))
            out.append(u32LE(dataLengths[i]))
            out.append(u32LE(dataOffsets[i]))
        }
        out.append(keyTable)
        out.append(dataTable)
        return out
    }

    // MARK: - Generators

    /// A PSP disc ID as PARAM.SFO may hold it: ULUS10238, sometimes lowercase or with a hyphen.
    private static func discID(_ g: inout PropertyGenerator) -> String {
        var id = g.pick(["UC", "UL", "NP"]) + g.pick(["US", "ES", "JS", "JM", "KS", "AS"])
        if g.bool(0.3) { id += "-" }
        id += g.string(5...5, from: "0123456789")
        return g.bool(0.2) ? id.lowercased() : id
    }

    /// An ISO 9660 image (a whole number of `blockSize` blocks): the PVD at sector 16, the root,
    /// PSP_GAME and PARAM.SFO at random sectors, other files listed around them, and the sectors
    /// nothing points at either empty or random.
    private static func makeISO(sfo: Data, blockSize: Int, _ g: inout PropertyGenerator) -> Data {
        let sector = 2048
        let places = Array(g.shuffled(Array(17...60)).prefix(3))
        let (rootLBA, gameLBA, sfoLBA) = (places[0], places[1], places[2])
        let perBlock = blockSize / sector
        let minimum = max(61, g.int(61...200))
        let sectors = (minimum + perBlock - 1) / perBlock * perBlock
        var iso = g.bool() ? Data(g.bytes(sectors * sector)) : Data(count: sectors * sector)

        func put(_ bytes: Data, at offset: Int) {
            iso.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
        }
        func directory(_ wanted: Data, at lba: Int, _ g: inout PropertyGenerator) {
            let others = (0..<g.int(0...5)).map { _ in
                record(name: g.pick(["ICON0.PNG;1", "PIC1.PNG;1", "EBOOT.BIN;1", "UMD_DATA.BIN", "SYSDIR", "USRDIR"]),
                       lba: UInt32(g.int(17...60)), size: UInt32(g.int(1...4096)), isDirectory: false)
            }
            var records = others
            records.insert(wanted, at: g.int(0...others.count))
            put(Data(count: sector), at: lba * sector)
            put(records.reduce(Data(), +), at: lba * sector)
        }

        put(Data(count: sector), at: 16 * sector)
        put(Data([1]) + Data("CD001".utf8), at: 16 * sector)
        put(record(name: "\u{0}", lba: UInt32(rootLBA), size: UInt32(sector), isDirectory: true), at: 16 * sector + 156)
        directory(record(name: "PSP_GAME", lba: UInt32(gameLBA), size: UInt32(sector), isDirectory: true), at: rootLBA, &g)
        directory(record(name: "PARAM.SFO;1", lba: UInt32(sfoLBA), size: UInt32(sfo.count), isDirectory: false), at: gameLBA, &g)
        put(sfo, at: sfoLBA * sector)
        return iso
    }

    private static func record(name: String, lba: UInt32, size: UInt32, isDirectory: Bool) -> Data {
        let nameBytes = Data(name.utf8)
        var rec = Data(count: 33)
        rec.replaceSubrange(2..<6, with: u32LE(lba))
        rec.replaceSubrange(10..<14, with: u32LE(size))
        rec[25] = isDirectory ? 0x02 : 0x00
        rec[32] = UInt8(nameBytes.count)
        rec.append(nameBytes)
        if rec.count % 2 == 1 { rec.append(0) }
        rec[0] = UInt8(rec.count)
        return rec
    }

    /// A CISO image of `iso`: v1 blocks deflated (raw) or stored as is with the top index bit;
    /// v2 blocks deflated, LZ4 with the top index bit, or stored as is at full size. Each block's
    /// kind is random; one that doesn't shrink below the block size (with its zero padding to the
    /// alignment) is stored, as CSO tools do. LZ4 blocks are only used where no padding follows
    /// them (a raw LZ4 block has no end marker, so a decoder reads padding as more input).
    private static func makeCSO(_ iso: Data, blockSize: Int, version: UInt8, align: UInt8,
                                _ g: inout PropertyGenerator) -> Data {
        let blocks = iso.count / blockSize
        let headerAndIndex = 24 + (blocks + 1) * 4
        let unit = 1 << Int(align)
        func padding(after length: Int) -> Int { (unit - (headerAndIndex + length) % unit) % unit }
        var body = Data()
        var index: [UInt32] = []
        for b in 0..<blocks {
            body.append(Data(count: padding(after: body.count)))
            let offset = UInt32((headerAndIndex + body.count) >> Int(align))
            let raw = iso.subdata(in: (b * blockSize)..<((b + 1) * blockSize))
            let kind = g.int(0..<3) // 0 stored, 1 deflate, 2 LZ4 (v2 only, else deflate)
            let lz4 = kind == 2 && version >= 2
            let packed = kind == 0 ? nil : encode(raw, lz4 ? COMPRESSION_LZ4_RAW : COMPRESSION_ZLIB)
            if let packed, packed.count + padding(after: body.count + packed.count) < blockSize,
               !lz4 || padding(after: body.count + packed.count) == 0 {
                index.append(lz4 ? offset | 0x8000_0000 : offset)
                body.append(packed)
            } else {
                index.append(version >= 2 ? offset : offset | 0x8000_0000)
                body.append(raw)
            }
        }
        body.append(Data(count: padding(after: body.count)))
        index.append(UInt32((headerAndIndex + body.count) >> Int(align)))
        var cso = Data("CISO".utf8)
        cso.append(u32LE(24))
        cso.append(u32LE(UInt32(iso.count)))
        cso.append(u32LE(0))
        cso.append(u32LE(UInt32(blockSize)))
        cso.append(contentsOf: [version, align, 0, 0])
        for entry in index { cso.append(u32LE(entry)) }
        cso.append(body)
        return cso
    }

    private static func encode(_ raw: Data, _ algorithm: compression_algorithm) -> Data? {
        var out = [UInt8](repeating: 0, count: raw.count * 2)
        let n = raw.withUnsafeBytes { src in
            compression_encode_buffer(&out, out.count, src.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil, algorithm)
        }
        return n > 0 ? Data(out.prefix(n)) : nil
    }

    private static func u32LE(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }
}
