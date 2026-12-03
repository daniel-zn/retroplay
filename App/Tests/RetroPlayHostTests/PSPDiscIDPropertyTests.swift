// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// Properties of the PSP disc ID cleaning rule (PPSSPP names the per-game ini, texture, plugin and
/// cheat folders, save states and the shader cache after the disc ID, so the host keeps only its
/// letters and digits), checked on any bytes a game image could hold in PARAM.SFO's DISC_ID.
final class PSPDiscIDPropertyTests: XCTestCase {
    private static let alphanumerics = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789".utf8)
    private static let pathBytes = Array("./\\:~ \0\n%".utf8)
    private static let maxLength = 16

    /// The cleaned ID is the first (at most 16) ASCII letters and digits of the raw bytes, in order, and nothing else.
    func testCleanedIDIsTheFirstLettersAndDigitsOfAnyBytes() {
        forAll { g in
            let raw = Self.rawDiscID(&g)
            let id = clean(raw)
            XCTAssertTrue(id.allSatisfy { Self.alphanumerics.contains($0) }, "\(raw) -> \(id)")
            XCTAssertLessThanOrEqual(id.count, Self.maxLength, "\(raw)")
            XCTAssertEqual(id, Array(raw.filter { Self.alphanumerics.contains($0) }.prefix(Self.maxLength)), "\(raw)")
        }
    }

    /// Cleaning an already cleaned ID changes nothing.
    func testCleaningIsIdempotent() {
        forAll { g in
            let once = clean(Self.rawDiscID(&g))
            XCTAssertEqual(clean(once), once)
        }
    }

    /// A real-looking PSP disc ID (four letters, five digits, e.g. ULUS10238) is kept as it is.
    func testRealLookingDiscIDIsUnchanged() {
        forAll { g in
            let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8)
            let digits = Array("0123456789".utf8)
            let id = (0..<4).map { _ in g.pick(letters) } + (0..<5).map { _ in g.pick(digits) }
            XCTAssertEqual(clean(id), id)
        }
    }

    /// A cleaned disc ID used as a file or folder name never names a place outside the folder it's put in.
    func testCleanedIDNeverLeavesItsFolder() {
        let folder = URL(fileURLWithPath: "/RetroPlayDiscIDProperty/memstick/PSP/SYSTEM", isDirectory: true)
        forAll { g in
            let raw = Self.rawDiscID(&g)
            let name = String(decoding: clean(raw), as: UTF8.self)
            guard !name.isEmpty else { return } // the host then uses PPSSPP's generated ID instead
            for target in [folder.appendingPathComponent(name), folder.appendingPathComponent(name, isDirectory: true),
                           folder.appendingPathComponent("\(name)_ppsspp.ini")] {
                let path = target.standardizedFileURL.path
                XCTAssertTrue(path.hasPrefix(folder.path + "/"), "\(raw) -> \(path)")
                XCTAssertEqual(target.standardizedFileURL.deletingLastPathComponent().path, folder.path, "\(raw)")
            }
        }
    }

    // MARK: - Helpers

    /// Raw DISC_ID bytes: empty to long, mixing letters and digits with path characters, NULs,
    /// control bytes and bytes that aren't valid UTF-8 on their own.
    private static func rawDiscID(_ g: inout PropertyGenerator) -> [UInt8] {
        let lengths = [0...4, 0...20, 0...80, 200...600]
        let length = g.int(g.pick(lengths))
        return (0..<length).map { _ in
            switch g.int(0..<4) {
            case 0: return g.pick(alphanumerics)
            case 1: return g.pick(pathBytes)
            case 2: return g.byte() | 0x80
            default: return g.byte()
            }
        }
    }

    /// The cleaned ID (as bytes) of `raw`; its returned length must be the C string's length.
    private func clean(_ raw: [UInt8]) -> [UInt8] {
        let chars = raw.map { CChar(bitPattern: $0) }
        var out = [CChar](repeating: 0, count: 64)
        let length = rp_ppsspp_debug_clean_disc_id(chars, chars.count, &out, out.count)
        let id = out.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        XCTAssertEqual(length, id.count, "returned length for \(raw)")
        return id
    }
}
