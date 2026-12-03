// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// Property tests: a rule checked over many generated cases instead of one example. Each case
/// draws its values from its own seeded generator, so a run is the same every time, and a
/// failing case is named by its seed and replays alone with `forAll(seed: <that seed>, count: 1)`.
///
/// Kept to this one small file rather than a library: the properties only need numbers, picks,
/// strings and bytes, and a seeded SplitMix64 gives them reproducibly with nothing to fetch.
/// (Also compiled into RetroPlayHostTests, see project.yml.)
struct PropertyGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    /// SplitMix64 (Steele, Lea and Flood): every seed gives a well-mixed, repeatable stream.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &self) }
    mutating func int(_ range: Range<Int>) -> Int { Int.random(in: range, using: &self) }
    mutating func double(_ range: ClosedRange<Double>) -> Double { Double.random(in: range, using: &self) }
    mutating func bool(_ chance: Double = 0.5) -> Bool { double(0...1) < chance }
    mutating func byte() -> UInt8 { UInt8.random(in: .min ... .max, using: &self) }
    mutating func bytes(_ count: Int) -> [UInt8] { (0..<count).map { _ in byte() } }

    /// One of `items` (which must not be empty).
    mutating func pick<C: Collection>(_ items: C) -> C.Element {
        items[items.index(items.startIndex, offsetBy: int(0..<items.count))]
    }

    /// A random subset of `items`, in their order.
    mutating func subset<C: Collection>(_ items: C) -> [C.Element] { items.filter { _ in bool() } }

    /// `items` in a random order.
    mutating func shuffled<C: Collection>(_ items: C) -> [C.Element] { items.shuffled(using: &self) }

    /// A string of `length` characters, each one of `alphabet`.
    mutating func string(_ length: ClosedRange<Int>, from alphabet: String) -> String {
        let characters = Array(alphabet)
        return String((0..<int(length)).map { _ in pick(characters) })
    }

    /// Text that tries to break whatever reads it: letters, digits, separators, dots, spaces,
    /// control characters, accents, symbols, emoji and other scripts.
    mutating func hostileString(_ length: ClosedRange<Int> = 0...24) -> String {
        string(length, from: Self.hostileAlphabet)
    }

    static let hostileAlphabet = "aZ09_-. /\\:~$%*?<>|\"'\0\t\n\r\u{7F}ÜéçßÆ漢字テスト🙂‍️\u{200B}\u{FEFF}&+,;=()[]{}#@!^`"
}

/// Runs `property` on `count` cases; case `i` gets the generator seeded `seed &+ i`. After the
/// first case for which `failures()` grew it stops and returns that case's seed (nil: all passed).
func firstFailingSeed(
    count: Int,
    seed: UInt64,
    failures: () -> Int,
    _ property: (inout PropertyGenerator) throws -> Void
) rethrows -> UInt64? {
    for i in 0..<UInt64(max(count, 0)) {
        let caseSeed = seed &+ i
        var generator = PropertyGenerator(seed: caseSeed)
        let before = failures()
        try property(&generator)
        if failures() > before { return caseSeed }
    }
    return nil
}

extension XCTestCase {
    /// Checks `property` on `count` cases that differ but repeat on every run. After the first
    /// case that records a failure it stops and names that case's seed.
    func forAll(
        count: Int = 200,
        seed: UInt64 = 0x5EED_2026,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ property: (inout PropertyGenerator) throws -> Void
    ) rethrows {
        let failing = try firstFailingSeed(count: count, seed: seed, failures: { testRun?.totalFailureCount ?? 0 }, property)
        if let failing {
            let hex = "0x" + String(failing, radix: 16)
            XCTFail("Property failed for the case seeded \(hex) (replay it with forAll(seed: \(hex), count: 1))",
                    file: file, line: line)
        }
    }
}
