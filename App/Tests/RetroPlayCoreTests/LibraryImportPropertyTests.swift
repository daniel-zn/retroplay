// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// Import naming checked over generated file names: a clash always gets a free name (0e72422),
/// and old rows still named after their raw file are cleaned once, custom names never (65e45e1).
final class LibraryImportPropertyTests: XCTestCase {
    private static let words = ["Legend of Zelda", "Mario", "Game", "Pokemon Emerald", "Ratchet & Clank", "Kart 64", "X"]
    private static let extras = ["", ", The", ", A", " (USA)", " (Europe) (Rev 1)", " [!]", " ULUS-10041", "-2", " - Disc 1"]
    private static let extensions = ["gba", "nds", "iso", "cso", "n64", ""]

    /// A picked file's name the way ROM sets spell them: a title, tags, serials, underscores, a trailing number.
    private func fileName(_ g: inout PropertyGenerator) -> String {
        var base = g.pick(Self.words)
        for _ in 0..<g.int(0...3) { base += g.pick(Self.extras) }
        if g.bool(0.2) { base = base.replacingOccurrences(of: " ", with: "_") }
        let ext = g.pick(Self.extensions)
        return ext.isEmpty ? base : "\(base).\(ext)"
    }

    private func withExtension(_ base: String, of name: String) -> String {
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? base : "\(base).\(ext)"
    }

    /// For any name and any names already taken (in any case), the stored name keeps the extension, uses a base no game has, and is the name itself or its base with the lowest free "-N".
    func testAClashingNameGetsAFreeNumberedName() {
        forAll { g in
            let name = fileName(&g)
            let base = (name as NSString).deletingPathExtension
            var taken = Set((0..<g.int(0...4)).map { _ in GameArtifactCleanup.baseName(of: fileName(&g)) })
            if g.bool(0.6) {
                // The name itself and some of its numbered names are taken.
                taken.insert(base.lowercased())
                for n in 1...g.int(1...4) where g.bool(0.7) { taken.insert("\(base)-\(n)".lowercased()) }
            }
            let stored = LibraryStore.uniqueFileName(for: name, takenBaseNames: taken)
            XCTAssertEqual((stored as NSString).pathExtension, (name as NSString).pathExtension, stored)
            XCTAssertFalse(taken.contains(GameArtifactCleanup.baseName(of: stored)), "\(stored) in \(taken)")
            if !taken.contains(base.lowercased()) {
                XCTAssertEqual(stored, name)
            } else {
                let n = (1...).first { !taken.contains("\(base)-\($0)".lowercased()) }!
                XCTAssertEqual(stored, withExtension("\(base)-\(n)", of: name), "\(name) with \(taken)")
            }
        }
    }

    /// Over any library of old rows still named after their raw file (stored as is or numbered after a clash) and rows the player renamed, loading names the old rows as import does today, leaves renamed rows alone, and a second load changes nothing.
    func testLegacyTitlesAreCleanedOnceAndCustomNamesNever() {
        forAll { g in
            var games: [LibraryGame] = []
            var expected: [String] = []
            for _ in 0..<g.int(1...8) {
                let original = fileName(&g)
                let rawBase = (original as NSString).deletingPathExtension
                let stored = g.bool(0.3) ? withExtension("\(rawBase)-\(g.int(1...9))", of: original) : original
                let rawNames = [(stored as NSString).deletingPathExtension, rawBase]
                let displayName: String
                if g.bool(0.6) {
                    displayName = rawBase
                    let cleaned = ROMImporter.displayName(fromFileName: original)
                    expected.append(cleaned.isEmpty ? rawBase : cleaned)
                } else {
                    // Something the player typed (or today's clean name); never a raw name.
                    var custom = g.bool() ? ROMImporter.displayName(fromFileName: original) : g.hostileString(1...20)
                    if rawNames.contains(custom) { custom += " (mine)" }
                    displayName = custom
                    expected.append(custom)
                }
                games.append(LibraryGame(displayName: displayName, systemID: g.pick(SystemID.allCases), relativePath: stored))
            }
            let before = games
            let changed = LibraryStore.cleanLegacyDisplayNames(&games)
            XCTAssertEqual(games.map(\.displayName), expected, "from \(before.map { ($0.displayName, $0.relativePath) })")
            XCTAssertEqual(changed, games != before)
            XCTAssertEqual(games.map(\.relativePath), before.map(\.relativePath))
            let once = games
            XCTAssertFalse(LibraryStore.cleanLegacyDisplayNames(&games), "second load")
            XCTAssertEqual(games, once)
        }
    }
}
