// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

final class CoverFlowTickTests: XCTestCase {
    /// Establishing the starting cover index or resetting for a list change emits no tick.
    func testInitialIndexEstablishesBaselineWithoutTicking() {
        var gate = CoverFlow.TickGate()
        XCTAssertNil(gate.advance(to: 0, at: 1.0, enabled: true, inGame: false))
        XCTAssertEqual(gate.lastIndex, 0)
        XCTAssertNil(gate.lastTickTime)

        gate.reset(to: 5)
        XCTAssertEqual(gate.lastIndex, 5)
        XCTAssertNil(gate.lastTickTime)
        XCTAssertNil(gate.advance(to: 5, at: 1.5, enabled: true, inGame: false))
    }

    /// Each distinct cover change emits one tick, repeating the same index emits none, and multi-index jumps still emit one.
    func testOneTickPerDistinctIndexChange() {
        var gate = CoverFlow.TickGate()
        gate.reset(to: 0)

        XCTAssertNil(gate.advance(to: 0, at: 1.0, enabled: true, inGame: false))
        XCTAssertEqual(gate.advance(to: 1, at: 1.2, enabled: true, inGame: false), CoverFlow.TickEvent(rate: 1.0))
        XCTAssertNil(gate.advance(to: 1, at: 1.4, enabled: true, inGame: false))
        // Jumping several covers in one geometry callback produces one tick, not a burst.
        XCTAssertEqual(gate.advance(to: 4, at: 1.6, enabled: true, inGame: false), CoverFlow.TickEvent(rate: 1.0))
        XCTAssertEqual(gate.lastIndex, 4)
    }

    /// Index crossings faster than minInterval are dropped without losing track of the current cover.
    func testRateLimitsRapidIndexChanges() {
        var gate = CoverFlow.TickGate(minInterval: 0.042, slowInterval: 0.18, maxRate: 1.14)
        gate.reset(to: 0)

        XCTAssertNotNil(gate.advance(to: 1, at: 1.000, enabled: true, inGame: false))
        // 20 ms later: suppressed, though lastIndex moves to 2.
        XCTAssertNil(gate.advance(to: 2, at: 1.020, enabled: true, inGame: false))
        XCTAssertEqual(gate.lastIndex, 2)
        // Still within 42 ms of the last tick at 1.000.
        XCTAssertNil(gate.advance(to: 3, at: 1.041, enabled: true, inGame: false))
        XCTAssertEqual(gate.lastIndex, 3)
        // Once minInterval has elapsed since 1.000, the next change ticks.
        XCTAssertNotNil(gate.advance(to: 4, at: 1.045, enabled: true, inGame: false))
        XCTAssertEqual(gate.lastTickTime, 1.045)
    }

    /// Faster scroll intervals raise the tick playback rate up to maxRate and slow intervals return to 1.0.
    func testPitchRateRisesDuringFastScrollAndReturnsWhenSlow() throws {
        var gate = CoverFlow.TickGate(minInterval: 0.04, slowInterval: 0.20, maxRate: 1.14)
        gate.reset(to: 0)

        let first = gate.advance(to: 1, at: 1.00, enabled: true, inGame: false)
        XCTAssertEqual(first?.rate, 1.0)

        // Exact minInterval: full pitch lift to maxRate.
        let fastest = gate.advance(to: 2, at: 1.04, enabled: true, inGame: false)
        XCTAssertEqual(try XCTUnwrap(fastest).rate, 1.14, accuracy: 0.0001)

        // Halfway between minInterval (0.04) and slowInterval (0.20) is dt = 0.12 -> rate 1.07.
        let mid = gate.advance(to: 3, at: 1.16, enabled: true, inGame: false)
        XCTAssertEqual(try XCTUnwrap(mid).rate, 1.07, accuracy: 0.0001)

        // Slow scroll (dt >= slowInterval): returns to base rate 1.0.
        let slow = gate.advance(to: 4, at: 1.50, enabled: true, inGame: false)
        XCTAssertEqual(slow?.rate, 1.0)
    }

    /// Muting interface sounds suppresses ticks and keeps lastIndex current so unmuting never replays an old step.
    func testNoTickWhenMutedAndNoStaleTickOnUnmute() {
        var gate = CoverFlow.TickGate()
        gate.reset(to: 0)

        XCTAssertNil(gate.advance(to: 1, at: 1.0, enabled: false, inGame: false))
        XCTAssertNil(gate.advance(to: 2, at: 1.2, enabled: false, inGame: false))
        XCTAssertEqual(gate.lastIndex, 2)
        XCTAssertNil(gate.lastTickTime)

        // Unmuting while still on cover 2 emits nothing.
        XCTAssertNil(gate.advance(to: 2, at: 1.4, enabled: true, inGame: false))
        // Moving to cover 3 ticks normally at base rate.
        XCTAssertEqual(gate.advance(to: 3, at: 1.6, enabled: true, inGame: false), CoverFlow.TickEvent(rate: 1.0))
    }

    /// Cover Flow never ticks while a game is open, and resumes cleanly only on the next move after closing the game.
    func testNoTickDuringGameplayAndResumesCleanlyAfter() {
        var gate = CoverFlow.TickGate()
        gate.reset(to: 2)

        XCTAssertNil(gate.advance(to: 3, at: 1.0, enabled: true, inGame: true))
        XCTAssertNil(gate.advance(to: 4, at: 1.2, enabled: true, inGame: true))
        XCTAssertEqual(gate.lastIndex, 4)

        // Returning to Cover Flow on cover 4 does not fire a delayed tick.
        XCTAssertNil(gate.advance(to: 4, at: 1.5, enabled: true, inGame: false))
        // Next scroll move ticks at base rate.
        XCTAssertEqual(gate.advance(to: 5, at: 1.7, enabled: true, inGame: false), CoverFlow.TickEvent(rate: 1.0))
    }

    /// Resetting for a filter or sort change silences the jump and clears prior rate-limit history.
    func testResetSilentlyAdoptsNewIndexAndClearsRateLimit() {
        var gate = CoverFlow.TickGate(minInterval: 0.05, slowInterval: 0.20, maxRate: 1.14)
        gate.reset(to: 0)

        XCTAssertNotNil(gate.advance(to: 1, at: 1.00, enabled: true, inGame: false))
        gate.reset(to: 10)

        // Immediately scrolling after a filter switch plays at base rate 1.0 rather than being rate-limited by the old list.
        let afterReset = gate.advance(to: 11, at: 1.01, enabled: true, inGame: false)
        XCTAssertEqual(afterReset, CoverFlow.TickEvent(rate: 1.0))
    }
}
