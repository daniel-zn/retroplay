// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The library's Cover Flow view: where the covers stand, how they layer, and which game is
/// in the middle. Kept free of SwiftUI so the geometry and focus rules can be tested.
public enum CoverFlow {
    /// Sizes for one carousel, from the space it has.
    public struct Metrics: Equatable, Sendable {
        /// The slot each cover stands in, on its bottom edge: every cover is `coverWidth`
        /// wide, and as tall as its shape makes it (up to `coverHeight`, the tallest).
        public let coverWidth: Double
        public let coverHeight: Double
        /// Scroll distance from one cover to the next (layout width of each item in the
        /// horizontal scroll view). Wider than the drawn spacing between stacked covers so
        /// swiping stays controlled.
        public let step: Double
        /// How far left of the middle cover's left hinge the first left cover's hinge stands:
        /// positive value shifted outward (leftward). Its spine stays inside the screen edge
        /// while its front tucks cleanly behind the middle cover.
        public let firstLeftHingeGap: Double
        /// How far right of the middle cover's right edge the first right cover's spine starts
        /// (air between the middle cover and the first right spine).
        public let rightAir: Double
        /// How far apart successive covers stand in each side stack (by hinge distance).
        public let stackSpacing: Double
        /// How deep the deepest box in the row is drawn (its spine width as it turns).
        public let boxDepth: Double

        public init(coverWidth: Double, coverHeight: Double, boxDepth: Double = 0) {
            self.coverWidth = coverWidth
            self.coverHeight = coverHeight
            self.boxDepth = boxDepth
            // At least 120 points so small landscape covers don't make a swipe race.
            step = max((coverWidth * 0.52).rounded(), 120)
            // Left -1 hinge sits 0.21 * coverWidth past the middle cover's left edge: its
            // spine stays neatly inside a 393 pt phone while ~0.21 * coverWidth of art shows.
            firstLeftHingeGap = (coverWidth * 0.21).rounded()
            // Right +1 spine clears the middle cover's right edge with a crisp sliver of air.
            rightAir = max((coverWidth * CoverFlow.stackAir).rounded(), 2)
            // Generous spacing between stacked spines so the right stack doesn't crowd.
            stackSpacing = (coverWidth * 0.22).rounded()
        }

        public init(coverSide: Double) {
            self.init(coverWidth: coverSide, coverHeight: coverSide)
        }

        /// Projected horizontal width of a spine of depth `depth` at `sideAngle`.
        public static func spineProjection(depth: Double) -> Double {
            depth * sin(CoverFlow.sideAngle * .pi / 180)
        }

        /// Quintic Hermite ease (`C²`): zero first and second derivatives at 0 and 1.
        private static func smootherstep(_ u: Double) -> Double {
            let x = min(max(u, 0), 1)
            return x * x * x * (x * (x * 6 - 15) + 10)
        }

        /// Where a cover's left hinge stands (relative to the viewport centre) when the cover
        /// is at `distance` steps from the middle (`0` = centred, `-1` = first left,
        /// `+1` = first right). Uses a `C²` transition matching `stackSpacing` at `-1`, `0`,
        /// and `+1` so speed and acceleration stay continuous everywhere.
        public func hingeX(steps distance: Double, spineDepth: Double? = nil) -> Double {
            let centerHinge = -coverWidth / 2
            if distance <= -1 {
                return centerHinge - firstLeftHingeGap + (distance + 1) * stackSpacing
            }
            if distance >= 1 {
                let depth = spineDepth ?? boxDepth
                let firstRightHinge = coverWidth / 2 + rightAir + Self.spineProjection(depth: depth)
                return firstRightHinge + (distance - 1) * stackSpacing
            }
            if distance < 0 {
                let u = distance + 1
                let start = centerHinge - firstLeftHingeGap
                return start + stackSpacing * u + ((centerHinge - start) - stackSpacing) * Self.smootherstep(u)
            } else {
                let depth = spineDepth ?? boxDepth
                let end = coverWidth / 2 + rightAir + Self.spineProjection(depth: depth)
                return centerHinge + stackSpacing * distance + ((end - centerHinge) - stackSpacing) * Self.smootherstep(distance)
            }
        }

        /// Horizontal shift applied relative to a cover's layout slot (`distance` points from
        /// the viewport centre) so its front face and spine sit at `hingeX`.
        public func pose(distance: Double, spineDepth: Double? = nil) -> Pose {
            let t = step > 0 ? distance / step : 0
            let turn = Self.smootherstep(abs(t))
            let targetCenter = hingeX(steps: t, spineDepth: spineDepth) + coverWidth / 2
            return Pose(
                xShift: targetCenter - distance,
                rotation: turn * CoverFlow.sideAngle,
                dimming: 0.40 * Self.smootherstep(abs(t) / 3.0)
            )
        }

        /// Every cover is drawn this one width (scaled whole, never stretched; heights vary
        /// with each cover's shape), leaving room on both flanks for the stacks and fitting
        /// the tallest cover shape (`tallestAspect`, width over height) inside `height`.
        public static func fitting(
            width: Double,
            height: Double,
            tallestAspect: Double = 0.71,
            deepestBox: Double = 0,
            minimum: Double = 110
        ) -> Metrics {
            let aspect = min(max(tallestAspect, 0.3), 2)
            let side = max(minimum, min(width * 0.6, height * aspect, 440).rounded(.down))
            return Metrics(
                coverWidth: side,
                coverHeight: (side / aspect).rounded(.up),
                boxDepth: (side * deepestBox).rounded()
            )
        }

        /// How big a cover of `aspect` (width over height) is drawn: the row's one width, as
        /// tall as its shape makes it. Shapes taller than the slot fit to `coverHeight`.
        public func coverSize(aspect: Double) -> (width: Double, height: Double) {
            guard aspect > 0 else { return (coverWidth, coverHeight) }
            let height = coverWidth / aspect
            if height <= coverHeight + 0.5 { return (coverWidth, height) }
            return (coverHeight * aspect, coverHeight)
        }

        /// The cover's hit-test span relative to its own layout centre when `offset` covers
        /// away from the middle cover (`0` = centre). The centre cover owns its entire front
        /// width; side covers yield the centre cover's band so a tap on the middle cover
        /// always plays it. Pass the cover's own `spineDepth` in mixed libraries so shallow
        /// cases do not claim space past their drawn spine.
        public func restTapSpan(offset: Int, spineDepth: Double? = nil) -> (left: Double, right: Double) {
            let centerLeft = -coverWidth / 2
            let centerRight = coverWidth / 2
            if offset == 0 {
                return (centerLeft, centerRight)
            }
            let depth = spineDepth ?? boxDepth
            let slotCenter = Double(offset) * step
            let hinge = hingeX(steps: Double(offset), spineDepth: depth)
            let spineLeft = hinge - Self.spineProjection(depth: depth)
            let frontRight = hinge + coverWidth * cos(CoverFlow.sideAngle * .pi / 180)
            if offset < 0 {
                let left = spineLeft - slotCenter
                let right = min(frontRight, centerLeft) - slotCenter
                return (left, max(right, left + 1))
            } else {
                let left = max(spineLeft, centerRight) - slotCenter
                let right = frontRight - slotCenter
                return (left, max(right, left + 1))
            }
        }

        /// The cover in the middle for a horizontal content offset (measured from the first
        /// cover centred), clamped to the list.
        public func index(forOffset offset: Double, count: Int) -> Int {
            guard count > 0, step > 0 else { return 0 }
            return min(max(Int((offset / step).rounded()), 0), count - 1)
        }

        /// The cover that sits in front in `layer(index:centeredAt:)` for a continuous scroll
        /// offset. Advances at `layerFlipOffset` past a cover's centre, while adjacent covers
        /// still have air between them, so they never flip order while overlapping.
        public func layerIndex(forOffset offset: Double, count: Int) -> Int {
            guard count > 0, step > 0 else { return 0 }
            let s = offset / step
            return min(max(Int(ceil(s - CoverFlow.layerFlipOffset)), 0), count - 1)
        }

        /// How many covers on each side of the centred offset can have any drawn pixel inside
        /// a viewport of `viewportWidth` points.
        public func visibleReach(viewportWidth: Double) -> (left: Int, right: Int) {
            guard viewportWidth > 0, stackSpacing > 0 else { return (1, 1) }
            let half = viewportWidth / 2
            let cosAngle = cos(CoverFlow.sideAngle * .pi / 180)
            let leftExtent = (-half - coverWidth * cosAngle) - (-coverWidth / 2 - firstLeftHingeGap)
            let left = max(1, Int(ceil(abs(min(leftExtent, 0)) / stackSpacing)) + 1)
            // Spine projection cancels out of `firstRightHinge - spineProjection`.
            let rightExtent = half - (coverWidth / 2 + rightAir)
            let right = max(1, Int(ceil(max(rightExtent, 0) / stackSpacing)) + 1)
            return (left, right)
        }
    }

    /// How a cover is drawn at one scroll position.
    public struct Pose: Equatable, Sendable {
        /// Points to shift the cover horizontally from its layout position.
        public let xShift: Double
        /// Degrees about the vertical left hinge; 0 faces the player, positive turns right.
        public let rotation: Double
        /// 0…1 darkening for covers away from the middle.
        public let dimming: Double
    }

    /// Air between the middle cover's right edge and the first right cover's spine (share of
    /// a cover's width; clamped to at least 2 pt).
    public static let stackAir: Double = 0.012

    /// Step fraction past a cover's centre where adjacent covers swap layer order while still
    /// separated by `rightAir`.
    public static let layerFlipOffset: Double = 0.06

    /// How far the side covers turn away (degrees about the left hinge).
    public static let sideAngle: Double = 55

    /// Perspective factor passed to SwiftUI's `rotation3DEffect`.
    public static let perspective: Double = 0.35

    /// How deep each system's box is, for its width: cardboard boxes for cartridge systems,
    /// plastic cases for disc and card ones.
    public static func boxDepth(_ system: SystemID) -> Double {
        switch system {
        case .atari7800: return 0.16
        case .nes: return 0.15
        case .snes, .gba: return 0.13
        case .n64, .genesis: return 0.11
        case .psp: return 0.08
        case .nds: return 0.07
        case .ps1: return 0.05
        }
    }

    /// Layering order around the active cover: the centred cover is always strictly in front
    /// (0), and both left and right stacks descend cleanly behind it outward.
    public static func layer(index: Int, centeredAt: Int) -> Double {
        -Double(abs(index - centeredAt))
    }

    /// Which game to centre after the list changed.
    ///
    /// Within one filter (a new sort, an import, a delete) pass `currentIndex`, where the
    /// middle game stood: it stays in the middle while it's listed, and when it was removed
    /// the game that took its place is next.
    ///
    /// After switching filter pass `currentIndex: nil`: each filter returns to the game last
    /// centred there (`remembered`); a filter visited for the first time keeps the middle
    /// game when it has it (All → GBA on a GBA game).
    public static func focus(
        in ids: [UUID],
        current: UUID?,
        currentIndex: Int? = nil,
        remembered: UUID? = nil
    ) -> UUID? {
        guard !ids.isEmpty else { return nil }
        if let currentIndex {
            if let current, ids.contains(current) { return current }
            return ids[min(max(currentIndex, 0), ids.count - 1)]
        }
        if let remembered, ids.contains(remembered) { return remembered }
        if let current, ids.contains(current) { return current }
        return ids[0]
    }

    /// The game last centred in each filter, stored as one string in user defaults
    /// ("all=UUID;gba=UUID").
    public struct Memory: Equatable, Sendable {
        public private(set) var games: [String: UUID]

        public init(raw: String) {
            var games: [String: UUID] = [:]
            for entry in raw.split(separator: ";") {
                let parts = entry.split(separator: "=", maxSplits: 1)
                guard parts.count == 2, let id = UUID(uuidString: String(parts[1])) else { continue }
                games[String(parts[0])] = id
            }
            self.games = games
        }

        public var raw: String {
            games.keys.sorted().map { "\($0)=\(games[$0]!.uuidString)" }.joined(separator: ";")
        }

        public subscript(filter: String) -> UUID? {
            get { games[filter] }
            set { games[filter] = newValue }
        }
    }
}
