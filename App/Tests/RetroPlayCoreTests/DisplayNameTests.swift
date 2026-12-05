// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

final class DisplayNameTests: XCTestCase {
    private func name(_ file: String) -> String {
        ROMImporter.displayName(fromFileName: file)
    }

    func testMovesTrailingArticleToFront() {
        XCTAssertEqual(name("Legend of Zelda, The - Ocarina of Time.z64"), "The Legend of Zelda - Ocarina of Time")
        XCTAssertEqual(name("Bug's Life, A.n64"), "A Bug's Life")
    }

    func testDropsDiscProductCode() {
        XCTAssertEqual(name("Crush ULUS10238.iso"), "Crush")
        XCTAssertEqual(name("ULUS-10238 Crush.iso"), "Crush")
        XCTAssertEqual(name("crush ulus10238.iso"), "crush")
    }

    func testDropsRegionAndDumpTags() {
        XCTAssertEqual(name("Pokemon - Emerald Version (USA, Europe).gba"), "Pokemon - Emerald Version")
        XCTAssertEqual(name("Mario Kart DS (USA) (Rev 1) [!].nds"), "Mario Kart DS")
    }

    func testLeavesCleanNamesAlone() {
        XCTAssertEqual(name("Super Mario Advance 4 - Super Mario Bros. 3.gba"), "Super Mario Advance 4 - Super Mario Bros. 3")
        XCTAssertEqual(name("Toy Story 3.nds"), "Toy Story 3")
        XCTAssertEqual(name("Theme Park, Deluxe.nds"), "Theme Park, Deluxe")
    }

    func testUnderscoresBecomeSpaces() {
        XCTAssertEqual(name("Metroid_Fusion.gba"), "Metroid Fusion")
    }

    func testFallsBackWhenOnlyTagsRemain() {
        XCTAssertEqual(name("(USA).gba"), "(USA)")
    }

    /// The cleanup skips each pattern on a name it can't change (for speed): on any file name,
    /// it gives what running every pattern always gave.
    func testSkippingPatternsChangesNoName() {
        func everyPattern(_ fileName: String) -> String {
            let base = (fileName as NSString).deletingPathExtension
            var name = base.replacingOccurrences(of: "_", with: " ")
            name = name.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
            name = name.replacingOccurrences(of: #"(?i)\b[A-Z]{4}[-_ ]?\d{5}\b"#, with: "", options: .regularExpression)
            name = name.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " -"))
            if let match = name.firstMatch(of: /^(.+?), (The|A|An)(\s+-\s+.*|:.*)?$/) {
                name = "\(match.2) \(match.1)\(match.3 ?? "")"
            }
            if !name.isEmpty { return name }
            return base.isEmpty ? fileName : base
        }
        let pieces = ["Zelda", "ULUS", "10238", "ulus-10238", "SLES_12345", "(USA)", "[!]", "(", "]", ", The", ", A",
                      " - ", ":", "  ", "\t", "\u{00A0}", "_", "-", "3", "12345", "١٢٣٤٥", "Pokémon", "漢字", " ", "a"]
        forAll(count: 2_000) { gen in
            let file = (0..<gen.int(0...7)).map { _ in gen.pick(pieces) }.joined() + gen.pick([".gba", ".iso", "", ".z64"])
            XCTAssertEqual(name(file), everyPattern(file), "file \(file.debugDescription)")
        }
    }
}
