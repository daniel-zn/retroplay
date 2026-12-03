// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// The property-test helper every property test leans on: same seed, same cases; values stay in
/// the ranges asked for; a failing case is found and replayed by its seed.
final class PropertyTestingTests: XCTestCase {
    /// A seed gives the same values on every run, and different seeds give different values.
    func testSameSeedSameValues() {
        var a = PropertyGenerator(seed: 42), b = PropertyGenerator(seed: 42), c = PropertyGenerator(seed: 43)
        let first = (0..<32).map { _ in a.next() }
        XCTAssertEqual(first, (0..<32).map { _ in b.next() })
        XCTAssertNotEqual(first, (0..<32).map { _ in c.next() })
    }

    /// Generated numbers, picks and strings stay inside what was asked for and reach both ends.
    func testValuesStayInRange() {
        var g = PropertyGenerator(seed: 7)
        var ints = Set<Int>()
        for _ in 0..<2000 {
            let n = g.int(-3...3)
            XCTAssertTrue((-3...3).contains(n))
            ints.insert(n)
            let d = g.double(0.25...0.5)
            XCTAssertTrue((0.25...0.5).contains(d))
            XCTAssertTrue(["x", "y"].contains(g.pick(["x", "y"])))
            let s = g.string(2...4, from: "ab")
            XCTAssertTrue((2...4).contains(s.count))
            XCTAssertTrue(s.allSatisfy { "ab".contains($0) })
        }
        XCTAssertEqual(ints, Set(-3...3))
    }

    /// The run stops at the first case that fails, names its seed, and that seed alone draws the
    /// same values again; a property that never fails runs every case.
    func testFailingCaseIsNamedBySeedAndReplays() throws {
        var failures = 0
        var drawn: [Int] = []
        let failing = firstFailingSeed(count: 500, seed: 1000, failures: { failures }) { g in
            let value = g.int(0...99)
            drawn.append(value)
            if value == 7 { failures += 1 }
        }
        let seed = try XCTUnwrap(failing, "no case drew 7 in 500 tries")
        XCTAssertEqual(drawn.last, 7)
        XCTAssertEqual(drawn.filter { $0 == 7 }.count, 1, "cases ran after the failing one")
        XCTAssertEqual(seed, 1000 + UInt64(drawn.count - 1))
        var replay = PropertyGenerator(seed: seed)
        XCTAssertEqual(replay.int(0...99), 7)

        var runs = 0
        XCTAssertNil(firstFailingSeed(count: 50, seed: 1, failures: { 0 }) { _ in runs += 1 })
        XCTAssertEqual(runs, 50)
    }
}
