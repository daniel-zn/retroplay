// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest

/// LittleBigPlanet PSP splits its savedata across `<discID>PROFILE` (player progress) and
/// `<discID>INSTALL` (a copy of `disc0:/PSP_GAME/USRDIR/archives/gui.arc` plus `PARAM.SFO`).
/// Importing only `<discID>PROFILE` causes the game to wipe the profile unless `<discID>INSTALL`
/// is present before boot. These tests guard companion install creation, repair, and no-op rules
/// using synthetic fixtures.
final class PSPCompanionInstallTests: XCTestCase {
    private var world: URL!
    private var memstick: URL!
    private var discRoot: URL!

    override func setUpWithError() throws {
        world = FileManager.default.temporaryDirectory
            .appendingPathComponent("PSPCompanionInstallTests-\(UUID().uuidString)", isDirectory: true)
        memstick = world.appendingPathComponent("memstick", isDirectory: true)
        discRoot = world.appendingPathComponent("disc", isDirectory: true)
        try FileManager.default.createDirectory(at: savedataDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: discRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: world)
    }

    /// Restoring a missing `<discID>INSTALL` slot copies `gui.arc` verbatim, writes a valid savedata `PARAM.SFO`, leaves `<discID>PROFILE` untouched, and leaves no staging directory behind.
    func testRestoresMissingInstallSlotForExistingProfile() throws {
        let guiBytes = makeSyntheticPayload(count: 600_000)
        try writeDiscGuiArc(guiBytes)
        let profileSentinel = Data("synthetic-profile-progress".utf8)
        let profileDir = try writeProfileSlot(discID: "UCUS98744", extra: ["STORY.SCO": profileSentinel])

        let restored = rp_ppsspp_debug_ensure_companion_install(
            memstick.path,
            "UCUS98744",
            "LittleBigPlanet™",
            3,
            discRoot.path
        )
        XCTAssertTrue(restored)

        let installDir = savedataDir.appendingPathComponent("UCUS98744INSTALL", isDirectory: true)
        let installedGui = try Data(contentsOf: installDir.appendingPathComponent("GUI.ARC"))
        XCTAssertEqual(installedGui, guiBytes)

        let sfo = try parseSFO(Data(contentsOf: installDir.appendingPathComponent("PARAM.SFO")))
        XCTAssertEqual(sfo.strings["CATEGORY"], "MS")
        XCTAssertEqual(sfo.ints["PARENTAL_LEVEL"], 3)
        XCTAssertEqual(sfo.strings["SAVEDATA_DIRECTORY"], "UCUS98744INSTALL")
        XCTAssertEqual(sfo.strings["TITLE"], "LittleBigPlanet™")
        XCTAssertEqual(sfo.strings["SAVEDATA_TITLE"], "LittleBigPlanet™ Installed Data")
        XCTAssertEqual(sfo.strings["SAVEDATA_DETAIL"], "Locally installed GameData")
        XCTAssertEqual(sfo.rawLengths["SAVEDATA_FILE_LIST"], 99 * 32)
        XCTAssertEqual(sfo.rawLengths["SAVEDATA_PARAMS"], 128)

        XCTAssertEqual(try Data(contentsOf: profileDir.appendingPathComponent("STORY.SCO")), profileSentinel)
        let slots = try FileManager.default.contentsOfDirectory(atPath: savedataDir.path).sorted()
        XCTAssertEqual(slots, ["UCUS98744INSTALL", "UCUS98744PROFILE"])
    }

    /// Calling companion install restoration when `<discID>INSTALL` already has `PARAM.SFO` and matching-size `GUI.ARC` is a no-op.
    func testNoOpWhenInstallSlotAlreadyComplete() throws {
        let guiBytes = makeSyntheticPayload(count: 32_768)
        try writeDiscGuiArc(guiBytes)
        _ = try writeProfileSlot(discID: "UCUS98744")

        XCTAssertTrue(
            rp_ppsspp_debug_ensure_companion_install(memstick.path, "UCUS98744", "LittleBigPlanet", 3, discRoot.path)
        )
        let installSfo = savedataDir.appendingPathComponent("UCUS98744INSTALL/PARAM.SFO")
        let markerDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: markerDate], ofItemAtPath: installSfo.path)

        XCTAssertFalse(
            rp_ppsspp_debug_ensure_companion_install(memstick.path, "UCUS98744", "LittleBigPlanet", 3, discRoot.path)
        )
        let afterDate = try FileManager.default.attributesOfItem(atPath: installSfo.path)[.modificationDate] as? Date
        XCTAssertEqual(afterDate, markerDate)
    }

    /// An incomplete or damaged `<discID>INSTALL` slot (missing `GUI.ARC`, truncated `GUI.ARC`, missing `PARAM.SFO`, or stray file) is atomically replaced without touching `<discID>PROFILE`.
    func testRepairsIncompleteInstallSlotWithoutTouchingProfile() throws {
        let guiBytes = makeSyntheticPayload(count: 65_536)
        try writeDiscGuiArc(guiBytes)
        let profileSentinel = Data("keep-me-intact".utf8)
        let profileDir = try writeProfileSlot(discID: "UCUS98744", extra: ["PS.BIN": profileSentinel])
        let installDir = savedataDir.appendingPathComponent("UCUS98744INSTALL", isDirectory: true)
        let fm = FileManager.default

        // Case 1: INSTALL has PARAM.SFO only (no GUI.ARC).
        try fm.createDirectory(at: installDir, withIntermediateDirectories: true)
        try Data("stub".utf8).write(to: installDir.appendingPathComponent("PARAM.SFO"))
        XCTAssertTrue(rp_ppsspp_debug_ensure_companion_install(memstick.path, "UCUS98744", "LittleBigPlanet", 3, discRoot.path))
        XCTAssertEqual(try Data(contentsOf: installDir.appendingPathComponent("GUI.ARC")), guiBytes)

        // Case 2: INSTALL has a truncated GUI.ARC.
        try Data(guiBytes.prefix(100)).write(to: installDir.appendingPathComponent("GUI.ARC"))
        XCTAssertTrue(rp_ppsspp_debug_ensure_companion_install(memstick.path, "UCUS98744", "LittleBigPlanet", 3, discRoot.path))
        XCTAssertEqual(try Data(contentsOf: installDir.appendingPathComponent("GUI.ARC")), guiBytes)

        // Case 3: INSTALL is missing PARAM.SFO.
        try fm.removeItem(at: installDir.appendingPathComponent("PARAM.SFO"))
        XCTAssertTrue(rp_ppsspp_debug_ensure_companion_install(memstick.path, "UCUS98744", "LittleBigPlanet", 3, discRoot.path))
        XCTAssertTrue(fm.fileExists(atPath: installDir.appendingPathComponent("PARAM.SFO").path))

        // Case 4: A stray regular file occupies `<discID>INSTALL`.
        try fm.removeItem(at: installDir)
        try Data("stray".utf8).write(to: installDir)
        XCTAssertTrue(rp_ppsspp_debug_ensure_companion_install(memstick.path, "UCUS98744", "LittleBigPlanet", 3, discRoot.path))
        XCTAssertEqual(try Data(contentsOf: installDir.appendingPathComponent("GUI.ARC")), guiBytes)

        XCTAssertEqual(try Data(contentsOf: profileDir.appendingPathComponent("PS.BIN")), profileSentinel)
        let entries = try fm.contentsOfDirectory(atPath: savedataDir.path).sorted()
        XCTAssertEqual(entries, ["UCUS98744INSTALL", "UCUS98744PROFILE"])
    }

    /// Companion install restoration does nothing on a clean first boot, for non-LBP profiles or discs without `gui.arc`, or for unsafe disc IDs.
    func testNoOpForCleanBootOrOtherGamesOrUnsafeDiscID() throws {
        let guiBytes = makeSyntheticPayload(count: 8_192)
        try writeDiscGuiArc(guiBytes)

        // Clean memstick (no PROFILE slot): let the game perform its own first-boot install.
        XCTAssertFalse(rp_ppsspp_debug_ensure_companion_install(memstick.path, "UCUS98744", "LittleBigPlanet", 3, discRoot.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: savedataDir.path).isEmpty)

        // Another game's PROFILE slot without LBPKEY.BIN.
        let otherProfile = savedataDir.appendingPathComponent("ULUS10001PROFILE", isDirectory: true)
        try FileManager.default.createDirectory(at: otherProfile, withIntermediateDirectories: true)
        try Data("sfo".utf8).write(to: otherProfile.appendingPathComponent("PARAM.SFO"))
        XCTAssertFalse(rp_ppsspp_debug_ensure_companion_install(memstick.path, "ULUS10001", "OtherGame", 3, discRoot.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: savedataDir.appendingPathComponent("ULUS10001INSTALL").path))

        // Unsafe or empty disc IDs are rejected before touching disk.
        XCTAssertFalse(rp_ppsspp_debug_ensure_companion_install(memstick.path, "../../evil", "LittleBigPlanet", 3, discRoot.path))
        XCTAssertFalse(rp_ppsspp_debug_ensure_companion_install(memstick.path, "", "LittleBigPlanet", 3, discRoot.path))

        // Disc without `PSP_GAME/USRDIR/archives/gui.arc` is a no-op even if a profile exists.
        _ = try writeProfileSlot(discID: "UCUS98744")
        let emptyDisc = world.appendingPathComponent("other-disc", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDisc, withIntermediateDirectories: true)
        XCTAssertFalse(rp_ppsspp_debug_ensure_companion_install(memstick.path, "UCUS98744", "OtherGame", 3, emptyDisc.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: savedataDir.appendingPathComponent("UCUS98744INSTALL").path))
    }

    /// Non-US regional releases (such as European `UCES01264`) restore `<discID>INSTALL` under their own disc ID without a hardcoded ID table.
    func testRestoresInstallSlotForOtherRegionDiscID() throws {
        let guiBytes = makeSyntheticPayload(count: 16_384)
        try writeDiscGuiArc(guiBytes)
        _ = try writeProfileSlot(discID: "UCES01264")

        XCTAssertTrue(
            rp_ppsspp_debug_ensure_companion_install(memstick.path, "UCES01264", "LittleBigPlanet", 3, discRoot.path)
        )
        let installDir = savedataDir.appendingPathComponent("UCES01264INSTALL", isDirectory: true)
        XCTAssertEqual(try Data(contentsOf: installDir.appendingPathComponent("GUI.ARC")), guiBytes)
        let sfo = try parseSFO(Data(contentsOf: installDir.appendingPathComponent("PARAM.SFO")))
        XCTAssertEqual(sfo.strings["SAVEDATA_DIRECTORY"], "UCES01264INSTALL")
    }

    // MARK: - Helpers

    private var savedataDir: URL {
        memstick.appendingPathComponent("PSP/SAVEDATA", isDirectory: true)
    }

    private func makeSyntheticPayload(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            bytes[i] = UInt8((i &* 31 &+ (i >> 8) &+ 7) & 0xFF)
        }
        return Data(bytes)
    }

    private func writeDiscGuiArc(_ data: Data) throws {
        let dir = discRoot.appendingPathComponent("PSP_GAME/USRDIR/archives", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: dir.appendingPathComponent("gui.arc"))
    }

    private func writeProfileSlot(discID: String, extra: [String: Data] = [:]) throws -> URL {
        let dir = savedataDir.appendingPathComponent("\(discID)PROFILE", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("stub-sfo".utf8).write(to: dir.appendingPathComponent("PARAM.SFO"))
        try Data("stub-lbpkey".utf8).write(to: dir.appendingPathComponent("LBPKEY.BIN"))
        for (name, content) in extra {
            try content.write(to: dir.appendingPathComponent(name))
        }
        return dir
    }

    private struct ParsedSFO {
        var strings: [String: String] = [:]
        var ints: [String: UInt32] = [:]
        var rawLengths: [String: Int] = [:]
    }

    private func parseSFO(_ data: Data) throws -> ParsedSFO {
        let b = [UInt8](data)
        XCTAssertGreaterThanOrEqual(b.count, 20)
        XCTAssertEqual(Array(b[0..<4]), [0, 0x50, 0x53, 0x46])
        func u16(_ i: Int) -> Int { Int(b[i]) | (Int(b[i + 1]) << 8) }
        func u32(_ i: Int) -> UInt32 {
            UInt32(b[i]) | (UInt32(b[i + 1]) << 8) | (UInt32(b[i + 2]) << 16) | (UInt32(b[i + 3]) << 24)
        }

        let keyTable = Int(u32(8))
        let dataTable = Int(u32(12))
        let count = Int(u32(16))
        var out = ParsedSFO()
        for idx in 0..<count {
            let e = 20 + idx * 16
            let keyStart = keyTable + u16(e)
            let keyEnd = try XCTUnwrap(b[keyStart...].firstIndex(of: 0))
            let key = String(decoding: b[keyStart..<keyEnd], as: UTF8.self)
            let fmt = u16(e + 2)
            let len = Int(u32(e + 4))
            let valStart = dataTable + Int(u32(e + 12))
            switch fmt {
            case 0x0404:
                out.ints[key] = u32(valStart)
            case 0x0204:
                let slice = b[valStart..<(valStart + len)].prefix { $0 != 0 }
                out.strings[key] = String(decoding: slice, as: UTF8.self)
            case 0x0004:
                out.rawLengths[key] = len
            default:
                break
            }
        }
        return out
    }
}
