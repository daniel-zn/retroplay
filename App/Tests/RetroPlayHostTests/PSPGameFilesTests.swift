// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// A PSP game image says what its disc ID is, and PPSSPP names files after it (the per-game ini,
/// texture, plugin and cheat folders, save states, the shader cache), so RetroPlay keeps only its
/// letters and digits. Texture replacement and plugins load files from the memory stick, so they
/// stay off whatever an ini says. The boot tests start PPSSPP on a PSP .iso from the app's Games
/// folder (Scripts/app-tests.sh copies the test games there), each with its own memory stick.
final class PSPGameFilesTests: XCTestCase {
    private var world: URL!

    override func setUpWithError() throws {
        world = FileManager.default.temporaryDirectory
            .appendingPathComponent("PSPGameFilesTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: world, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: world)
    }

    func testDiscIDKeepsOnlyLettersAndDigits() {
        XCTAssertEqual(clean("ULUS10238"), "ULUS10238")
        XCTAssertEqual(clean("NPJH50624"), "NPJH50624")
        XCTAssertEqual(clean("../../x"), "x")
        XCTAssertEqual(clean("AB/CD"), "ABCD")
        XCTAssertEqual(clean("AB\\CD"), "ABCD")
        XCTAssertEqual(clean(".."), "")
        XCTAssertEqual(clean("UL\0US10238"), "ULUS10238")
        XCTAssertEqual(clean("ULUS 10238\n"), "ULUS10238")
        XCTAssertEqual(clean("ÜLUS10238"), "LUS10238")
        XCTAssertEqual(clean(String(repeating: "A", count: 40)), String(repeating: "A", count: 16))
    }

    func testValidDiscIDIsUnchanged() throws {
        let game = try libraryGame()
        XCTAssertEqual(try boot(game.url).discID, game.discID)
    }

    func testDiscIDNamingAnotherFolderIsCleaned() throws {
        let game = try libraryGame()
        for (raw, expected) in [("../../x", "x"), ("AB/CD", "ABCD")] {
            let image = try copy(of: game, withDiscID: raw)
            XCTAssertEqual(try boot(image).discID, expected, "disc ID \(raw)")
        }
    }

    func testGameIniCannotTurnOnTextureReplacementOrPlugins() throws {
        let game = try libraryGame()
        let system = memoryStick.appendingPathComponent("PSP/SYSTEM", isDirectory: true)
        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
        let ini = """
            [General]
            LoadPlugins = True
            EnablePlugins = True
            EnableFileHandlerPlugins = True
            DumpFileTypes = 3
            [Graphics]
            ReplaceTextures = True
            SaveNewTextures = True

            """
        try ini.write(to: system.appendingPathComponent("\(game.discID)_ppsspp.ini"), atomically: true, encoding: .utf8)
        XCTAssertFalse(try boot(game.url).fileLoading, "texture replacement, plugins or dumps are on")
    }

    // MARK: - Helpers

    private var memoryStick: URL { world.appendingPathComponent("memstick", isDirectory: true) }

    private func clean(_ raw: String) -> String {
        let bytes = Array(raw.utf8).map { CChar(bitPattern: $0) }
        var out = [CChar](repeating: 0, count: 64)
        let length = rp_ppsspp_debug_clean_disc_id(bytes, bytes.count, &out, out.count)
        let id = text(out)
        XCTAssertEqual(length, id.utf8.count)
        return id
    }

    /// The NUL-terminated C string in `chars`.
    private func text(_ chars: [CChar]) -> String {
        String(decoding: chars.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private struct Loaded {
        let discID: String
        let fileLoading: Bool
    }

    /// Boots `image` in PPSSPP (as a game starts in RetroPlay) and reads what it loaded.
    private func boot(_ image: URL) throws -> Loaded {
        let cache = world.appendingPathComponent("cache", isDirectory: true)
        for folder in [memoryStick, cache] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let bridge = try XCTUnwrap(rp_ppsspp_create(memoryStick.path, cache.path))
        defer { rp_ppsspp_destroy(bridge) }
        var error = [CChar](repeating: 0, count: 512)
        guard rp_ppsspp_load(bridge, image.path, &error, error.count) else {
            throw NSError(domain: "PSPGameFilesTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "PPSSPP didn't boot \(image.lastPathComponent): \(text(error))",
            ])
        }
        var discID = [CChar](repeating: 0, count: 64)
        var fileLoading = true
        XCTAssertTrue(rp_ppsspp_debug_loaded_game(bridge, &discID, discID.count, &fileLoading))
        return Loaded(discID: text(discID), fileLoading: fileLoading)
    }

    private struct Game {
        let url: URL
        let discID: String
        /// Where PARAM.SFO's DISC_ID entry and value sit in the image.
        let entryOffset: UInt64
        let valueOffset: UInt64
        let valueMaxLength: Int
    }

    /// A copy of the game (an APFS clone, so it costs no space) whose PARAM.SFO says `discID`.
    private func copy(of game: Game, withDiscID discID: String) throws -> URL {
        let bytes = Array(discID.utf8)
        XCTAssertLessThan(bytes.count, game.valueMaxLength)
        let image = world.appendingPathComponent("\(UUID().uuidString).iso")
        try FileManager.default.copyItem(at: game.url, to: image)
        let handle = try FileHandle(forUpdating: image)
        defer { try? handle.close() }
        try handle.seek(toOffset: game.valueOffset)
        try handle.write(contentsOf: Data(bytes + [UInt8](repeating: 0, count: game.valueMaxLength - bytes.count)))
        try handle.seek(toOffset: game.entryOffset + 4)
        try handle.write(contentsOf: withUnsafeBytes(of: UInt32(bytes.count + 1).littleEndian) { Data($0) })
        return image
    }

    /// The first plain PSP .iso in the app's Games folder whose PARAM.SFO has a disc ID.
    private func libraryGame() throws -> Game {
        let games = try XCTUnwrap(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)
            .appendingPathComponent("Games", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: games, includingPropertiesForKeys: nil)) ?? []
        for url in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
        where url.pathExtension.lowercased() == "iso" {
            if let game = try? Self.read(url) { return game }
        }
        throw XCTSkip("No PSP .iso in \(games.path) (Scripts/app-tests.sh copies RETROPLAY_TEST_GAMES there)")
    }

    private static func read(_ url: URL) throws -> Game? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        func read(_ offset: UInt64, _ count: Int) throws -> [UInt8] {
            try handle.seek(toOffset: offset)
            return [UInt8](try handle.read(upToCount: count) ?? Data())
        }
        func u16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ b: [UInt8], _ i: Int) -> Int { u16(b, i) | u16(b, i + 2) << 16 }

        // ISO 9660: the primary volume descriptor's root directory, then PSP_GAME/PARAM.SFO.
        let pvd = try read(16 * 2048, 2048)
        guard pvd.count == 2048, pvd[0] == 1, Array(pvd[1..<6]) == Array("CD001".utf8) else { return nil }
        var extent = (lba: u32(pvd, 156 + 2), size: u32(pvd, 156 + 10))
        for wanted in ["PSP_GAME", "PARAM.SFO"] {
            let dir = try read(UInt64(extent.lba) * 2048, min(extent.size, 1 << 20))
            var i = 0
            var found: (lba: Int, size: Int)?
            while i + 33 < dir.count, found == nil {
                let length = Int(dir[i])
                if length == 0 { i = (i / 2048 + 1) * 2048; continue }
                let nameLength = Int(dir[i + 32])
                guard i + 33 + nameLength <= dir.count else { break }
                let name = String(decoding: dir[(i + 33)..<(i + 33 + nameLength)], as: UTF8.self)
                    .split(separator: ";").first.map(String.init) ?? ""
                if name.uppercased() == wanted { found = (u32(dir, i + 2), u32(dir, i + 10)) }
                i += length
            }
            guard let found else { return nil }
            extent = found
        }

        // PARAM.SFO: "\0PSF", key table, data table, entry count, then 16-byte entries.
        let sfoOffset = UInt64(extent.lba) * 2048
        let sfo = try read(sfoOffset, extent.size)
        guard sfo.count >= 20, Array(sfo[0..<4]) == [0, 0x50, 0x53, 0x46] else { return nil }
        let keyTable = u32(sfo, 8), dataTable = u32(sfo, 12), count = u32(sfo, 16)
        for entry in 0..<count {
            let e = 20 + entry * 16
            guard e + 16 <= sfo.count else { return nil }
            let keyStart = keyTable + u16(sfo, e)
            guard keyStart < sfo.count, let keyEnd = sfo[keyStart...].firstIndex(of: 0),
                  String(decoding: sfo[keyStart..<keyEnd], as: UTF8.self) == "DISC_ID" else { continue }
            let valueStart = dataTable + u32(sfo, e + 12), maxLength = u32(sfo, e + 8)
            guard valueStart + maxLength <= sfo.count else { return nil }
            let value = sfo[valueStart..<(valueStart + maxLength)].prefix { $0 != 0 }
            let discID = String(decoding: value, as: UTF8.self)
            guard !discID.isEmpty else { return nil }
            return Game(url: url, discID: discID, entryOffset: sfoOffset + UInt64(e),
                        valueOffset: sfoOffset + UInt64(valueStart), valueMaxLength: maxLength)
        }
        return nil
    }
}
