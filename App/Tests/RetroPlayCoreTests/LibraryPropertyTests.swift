// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// The library's matching and timing rules checked over generated titles, lists and times: box
/// art found however the server spells a title, search by any of a title's words, and a title's
/// glitch that never asks to wake up in the past.
final class LibraryPropertyTests: XCTestCase {
    // MARK: Box art (0a92cfe, 70965c5)

    private static let titleWords = ["Ratchet", "Clank", "Legend", "Zelda", "Super", "Mario", "Bros.", "3", "Pokémon",
                                     "Emerald", "Kart", "64", "Metroid", "Fusion", "Minish", "Cap", "Crash", "Team"]
    private static let joiners = [" ", " & ", " and ", ": ", " - ", "/", " * ", "? ", "'", " \"", " | "]
    private static let tags = ["", " (USA)", " (Europe)", " (Japan)", " (World)", " (USA) (Beta)", " (Japan) (Rev 1)",
                               " (USA, Europe)", " (Demo)", " [!]", " (Europe) (Virtual Console)"]

    private func title(_ g: inout PropertyGenerator) -> String {
        var text = g.bool(0.3) ? g.pick(["The ", "A "]) : ""
        text += g.pick(Self.titleWords)
        for _ in 0..<g.int(0...3) { text += g.pick(Self.joiners) + g.pick(Self.titleWords) }
        return text
    }

    /// The server's spelling of a title: each of `&*/:<>?\|"` written as "_".
    private func serverSpelling(_ title: String) -> String {
        String(title.map { "&*/:<>?\\|\"".contains($0) ? "_" : $0 })
    }

    /// Any title is matched to its server spelling ("&", ":" and the like written "_"), with "&" or "and", in any case, with or without a ROM extension or tags.
    func testATitleMatchesHoweverTheServerSpellsIt() {
        forAll { g in
            let title = title(&g)
            let normalized = BoxArt.normalizedTitle(title)
            XCTAssertEqual(BoxArt.normalizedTitle(serverSpelling(title) + g.pick(Self.tags)), normalized, title)
            XCTAssertEqual(BoxArt.normalizedTitle(title.replacingOccurrences(of: " & ", with: " and ")), normalized, title)
            XCTAssertEqual(BoxArt.normalizedTitle(title.uppercased() + g.pick([".gba", ".n64", ".iso", ".nds"])), normalized, title)
            XCTAssertEqual(BoxArt.normalizedTitle(normalized), normalized, "normalizing twice")
        }
    }

    /// For any list of releases and any game, the grouped lookup picks the same release as checking every name in turn, and finds one whenever a release has the game's title.
    func testGroupedLookupPicksWhatCheckingEveryNameWould() {
        forAll { g in
            let titles = (0..<g.int(1...5)).map { _ in title(&g) }
            let names = (0..<g.int(0...30)).map { _ in serverSpelling(g.pick(titles)) + g.pick(Self.tags) }
            let game = g.pick(titles)
            let fileName = (g.bool() ? game : g.pick(titles)) + g.pick(Self.tags) + ".gba"
            let wanted = Set([BoxArt.normalizedTitle(game), BoxArt.normalizedTitle(fileName)].filter { !$0.isEmpty })
            let fileTags = BoxArt.tags(of: (fileName as NSString).deletingPathExtension)
            let naive = names.filter { wanted.contains(BoxArt.normalizedTitle($0)) }
                .min { BoxArt.score($0, fileTags: fileTags) < BoxArt.score($1, fileTags: fileTags) }
            let picked = BoxArt.bestMatch(title: game, fileName: fileName, in: names)
            XCTAssertEqual(picked, naive, "\(game) / \(fileName) in \(names)")
        }
    }

    // MARK: Search (6aa312f)

    private static let searchWords = ["Pokémon", "Zelda", "Minish", "Cap", "Ratchet", "Clank", "Kart", "Ñandú", "Café",
                                      "Ｆｕｌｌ", "Metroid", "Fusion", "Crash", "Spyro", "Émeraude", "Señor"]

    /// Any of a title's words, in any order, case and spacing, with or without their accents or full width, find it; one word it doesn't have doesn't.
    func testAnyOfATitlesWordsFindIt() {
        forAll { g in
            let words = (0..<g.int(1...4)).map { _ in g.pick(Self.searchWords) }
            let title = words.joined(separator: g.pick([" ", " - ", ": ", " & "]))
            let game = LibraryGame(displayName: title, systemID: g.pick(SystemID.allCases), relativePath: "game")
            let asked = g.shuffled(g.subset(words)).map { word in
                var typed = g.bool() ? word.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil) : word
                if g.bool() { typed = typed.uppercased() } else if g.bool() { typed = typed.lowercased() }
                return typed
            }
            let separator = g.pick([" ", "  ", ", ", " - "])
            if asked.isEmpty {
                XCTAssertFalse(LibrarySearch.matches(game, query: g.pick(["", "   ", " - ", "!?"])))
            } else {
                XCTAssertTrue(LibrarySearch.matches(game, query: asked.joined(separator: separator)), "\(asked) in \(title)")
                let missing = (asked + ["qzxv"]).joined(separator: separator)
                XCTAssertFalse(LibrarySearch.matches(game, query: missing), "\(missing) in \(title)")
            }
        }
    }

    /// A system's name or core, in any case, lists every game of that system and no game of another (whose title doesn't hold the words).
    func testASystemsNameListsItsGamesOnly() {
        forAll { g in
            let system = g.pick(SystemID.allCases)
            let other = g.pick(SystemID.allCases.filter { $0 != system })
            let title = (0..<g.int(1...3)).map { _ in g.pick(Self.searchWords) }.joined(separator: " ")
            var query = g.bool() ? system.displayName : system.defaultCoreName
            query = g.bool() ? query.uppercased() : query.lowercased()
            XCTAssertTrue(LibrarySearch.matches(LibraryGame(displayName: title, systemID: system, relativePath: "a"), query: query), query)
            let otherNames = [other.displayName, other.defaultCoreName].map { LibrarySearch.words(in: $0) }
            if !otherNames.contains(LibrarySearch.words(in: query)) {
                XCTAssertFalse(LibrarySearch.matches(LibraryGame(displayName: title, systemID: other, relativePath: "b"), query: query),
                               "\(query) for \(other)")
            }
        }
    }

    // MARK: Title glitch (501e370, 6a9f784)

    /// Asked at any time, including exactly when a frame or burst begins or ends, the next change is later than the time asked, and the title looks the same until then.
    func testNextChangeIsLaterAndNothingChangesBefore() throws {
        try forAll(count: 400) { g in
            let glitch = TitleGlitch(text: g.hostileString(1...20), appearance: g.next())
            let k = g.int(0...6)
            let start = glitch.burstStart(k)
            // Burst edges and frame edges, where the sums behind them round either way.
            let t = g.pick([start, start + Double(g.int(0...TitleGlitch.frameCounts.upperBound)) * TitleGlitch.cycle,
                            g.double(0...80), start - 1e-9, start + 1e-9])
            let next = try XCTUnwrap(glitch.nextChange(after: t, reduceMotion: false))
            XCTAssertGreaterThan(next, t, "at \(t)")
            let glyphs = g.int(1...30)
            let a = t + 2e-6, b = next - 2e-6
            if b > a {
                XCTAssertEqual(glitch.frame(at: a, glyphs: glyphs, reduceMotion: false),
                               glitch.frame(at: g.double(a...b), glyphs: glyphs, reduceMotion: false), "between \(t) and \(next)")
            }
        }
    }

    /// For any title, bursts come within their timings: the first in `firstAfter`, then one every `gaps`, each five to seven frames, and never one with Reduce Motion.
    func testBurstsKeepTheirTimings() {
        forAll { g in
            let glitch = TitleGlitch(text: g.hostileString(1...20), appearance: g.next())
            XCTAssertTrue(TitleGlitch.firstAfter.contains(glitch.burstStart(0)))
            for k in 1..<6 {
                let gap = glitch.burstStart(k) - glitch.burstStart(k - 1)
                XCTAssertTrue((TitleGlitch.gaps.lowerBound - 1e-9...TitleGlitch.gaps.upperBound + 1e-9).contains(gap), "gap \(gap)")
                XCTAssertTrue(TitleGlitch.frameCounts.contains(glitch.frameCount(k)))
            }
            XCTAssertNil(glitch.frame(at: g.double(0...60), glyphs: g.int(1...30), reduceMotion: true))
            XCTAssertNil(glitch.nextChange(after: g.double(0...60), reduceMotion: true))
        }
    }

    /// Any burst frame of a title of any length shapes every glyph, hacks at least one and never more than half (so it still reads), and blocks one glyph on the first frame only.
    func testAGlitchedTitleStillReads() {
        forAll { g in
            let glitch = TitleGlitch(text: g.hostileString(1...20), appearance: g.next())
            let glyphs = g.int(1...40)
            let index = g.int(0..<TitleGlitch.frameCounts.upperBound)
            let frame = glitch.frame(burst: g.int(0...20), index: index, glyphs: glyphs)
            XCTAssertEqual(frame.shapes.count, glyphs)
            let hacked = frame.shapes.filter { if case .hacked = $0 { true } else { false } }.count
            let blocks = frame.shapes.filter { $0 == .block }.count
            XCTAssertEqual(blocks, index == 0 ? 1 : 0)
            XCTAssertLessThanOrEqual(hacked, max(1, glyphs / 2))
            XCTAssertGreaterThanOrEqual(hacked + blocks, 1)
            if index == 0 { XCTAssertTrue(frame.smear) }
        }
    }
}
