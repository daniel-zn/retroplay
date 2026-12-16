// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public extension CoverFlow {
    /// One audible Cover Flow scroll tick, with a playback rate scaled by scroll speed.
    struct TickEvent: Equatable, Sendable {
        /// Playback rate multiplier (`1.0` at normal speed, slightly higher on fast flicks).
        public let rate: Float

        public init(rate: Float) {
            self.rate = rate
        }
    }

    /// Decides when a Cover Flow focus change emits a tick sound and at what pitch rate.
    ///
    /// Pure value type kept free of SwiftUI and AVFoundation so every gating rule (one tick per
    /// index change, rate limiting, speed-based pitch variation, mute/in-game suppression, and
    /// silent list resets) is covered by fast unit tests.
    struct TickGate: Equatable, Sendable {
        /// Minimum spacing (seconds) between audible ticks so fast flicks never stack into mush.
        public static let defaultMinInterval: TimeInterval = 0.042
        /// At or above this interval (seconds), ticks play at base pitch (`1.0`).
        public static let defaultSlowInterval: TimeInterval = 0.18
        /// Maximum playback rate multiplier on fast flicks (subtle brightness lift without shrillness).
        public static let defaultMaxRate: Float = 1.14

        public let minInterval: TimeInterval
        public let slowInterval: TimeInterval
        public let maxRate: Float

        /// Most recent cover index seen; `nil` until seeded or first advanced.
        public private(set) var lastIndex: Int?
        /// Monotonic timestamp (seconds) of the last emitted tick, if any.
        public private(set) var lastTickTime: TimeInterval?

        public init(
            minInterval: TimeInterval = defaultMinInterval,
            slowInterval: TimeInterval = defaultSlowInterval,
            maxRate: Float = defaultMaxRate
        ) {
            self.minInterval = max(0, minInterval)
            self.slowInterval = max(self.minInterval, slowInterval)
            self.maxRate = max(1.0, maxRate)
        }

        /// Seeds the tracked index without emitting a tick (initial load, filter or sort change).
        public mutating func reset(to index: Int?) {
            lastIndex = index
            lastTickTime = nil
        }

        /// Records `index` at monotonic timestamp `now` and returns a `TickEvent` when the focus
        /// moved to a different cover and all playback guards pass.
        ///
        /// Always updates `lastIndex` even when suppressed so re-enabling sound or exiting a game
        /// never replays a stale transition.
        public mutating func advance(
            to index: Int,
            at now: TimeInterval,
            enabled: Bool,
            inGame: Bool
        ) -> TickEvent? {
            guard let previous = lastIndex else {
                lastIndex = index
                return nil
            }
            guard index != previous else { return nil }
            lastIndex = index

            guard enabled, !inGame else { return nil }

            let rate: Float
            if let last = lastTickTime {
                let dt = now - last
                guard dt >= minInterval else { return nil }
                if dt >= slowInterval || slowInterval <= minInterval {
                    rate = 1.0
                } else {
                    let speed = (slowInterval - dt) / (slowInterval - minInterval)
                    let clamped = min(max(speed, 0), 1)
                    rate = 1.0 + Float(clamped) * (maxRate - 1.0)
                }
            } else {
                rate = 1.0
            }

            lastTickTime = now
            return TickEvent(rate: rate)
        }
    }
}
