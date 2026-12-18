// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// Cover Flow's geometry, swipes and page rest, checked over every size of row, scroll offset,
/// swipe and bar height rather than the few the regression tests in CoverFlowTests pick.
final class CoverFlowPropertyTests: XCTestCase {
    // MARK: Generators

    /// A row the library could lay out: any phone width and height in either orientation, text
    /// size squeezing the height, the tallest cover shape of any system mix, its deepest box.
    private func row(_ g: inout PropertyGenerator) -> CoverFlow.Metrics {
        CoverFlow.Metrics.fitting(
            width: g.double(320...1400),
            height: g.double(200...1000),
            tallestAspect: g.double(0.55...1.4),
            deepestBox: g.double(0.05...0.16)
        )
    }

    // MARK: Fitting the row (3f9f994, f3ad09c)

    /// For any space and tallest shape, the tallest cover keeps the row's one width (its slot rounds up, never down), every shorter shape keeps it too, and no cover is drawn taller than the slot.
    func testEveryCoverAtLeastAsWideAsTheTallestKeepsTheRowWidth() {
        forAll { g in
            let tallest = g.double(0.3...2)
            let metrics = CoverFlow.Metrics.fitting(width: g.double(100...1600), height: g.double(20...1200),
                                                    tallestAspect: tallest, deepestBox: g.double(0...0.2))
            for aspect in [tallest, g.double(tallest...3), g.double(tallest...3)] {
                let size = metrics.coverSize(aspect: aspect)
                XCTAssertEqual(size.width, metrics.coverWidth, "aspect \(aspect), tallest \(tallest)")
                XCTAssertLessThanOrEqual(size.height, metrics.coverHeight + 0.5, "aspect \(aspect)")
            }
        }
    }

    /// Any cover shape is drawn whole (never stretched) inside the slot: its width over height is its aspect, it is no wider than the row's width and no taller than the slot.
    func testAnyCoverShapeFitsTheSlotUnstretched() {
        forAll { g in
            let metrics = row(&g)
            let aspect = g.double(0.2...3)
            let size = metrics.coverSize(aspect: aspect)
            XCTAssertEqual(size.width / size.height, aspect, accuracy: aspect * 1e-9)
            XCTAssertLessThanOrEqual(size.width, metrics.coverWidth + 1e-9)
            XCTAssertLessThanOrEqual(size.height, metrics.coverHeight + 0.5)
        }
    }

    /// The row never shrinks a cover below its minimum, and whenever the space holds the minimum the slot stands within the height it was given.
    func testTheSlotStaysInsideTheSpaceItWasGiven() {
        forAll { g in
            let width = g.double(100...1600), height = g.double(20...1200), aspect = g.double(0.3...2)
            let metrics = CoverFlow.Metrics.fitting(width: width, height: height, tallestAspect: aspect)
            XCTAssertGreaterThanOrEqual(metrics.coverWidth, 110)
            if min(width * 0.6, height * aspect, 440).rounded(.down) >= 110 {
                XCTAssertLessThanOrEqual(metrics.coverHeight, height.rounded(.up), "\(width)×\(height) at \(aspect)")
                XCTAssertLessThanOrEqual(metrics.coverWidth, width * 0.6)
            }
        }
    }

    /// The same sizes always give the same row, however many other sizes were asked for in between (68fd72c keeps each snug-gap answer; the cache must never change one).
    func testFittingDependsOnlyOnItsSizes() {
        forAll(count: 20) { g in
            let width = g.double(320...1400), height = g.double(200...1000)
            let aspect = g.double(0.55...1.4), depth = g.double(0.05...0.16)
            let first = CoverFlow.Metrics.fitting(width: width, height: height, tallestAspect: aspect, deepestBox: depth)
            // Past the cache's 64 answers, so it starts again.
            for _ in 0..<g.int(1...80) { _ = row(&g) }
            XCTAssertEqual(CoverFlow.Metrics.fitting(width: width, height: height, tallestAspect: aspect, deepestBox: depth), first)
        }
    }

    // MARK: Where covers stand (ae1003c, e1102cd, a1daa4e, d5bc06b, 34b6812)

    /// At any scroll position covers keep their order across the screen (no cover ever passes another), and their turn and dimming only grow away from the middle, within their limits.
    func testCoversNeverPassEachOther() {
        forAll { g in
            let metrics = row(&g)
            let a = g.double(-8...8) * metrics.step
            let b = a + g.double(0.001...3) * metrics.step
            let drawnA = a + metrics.pose(distance: a).xShift
            let drawnB = b + metrics.pose(distance: b).xShift
            XCTAssertLessThan(drawnA, drawnB, "distances \(a), \(b)")

            let pa = metrics.pose(distance: a), pb = metrics.pose(distance: b)
            for pose in [pa, pb] {
                XCTAssertTrue((0...CoverFlow.sideAngle + 1e-9).contains(pose.rotation))
                XCTAssertTrue((0...0.45).contains(pose.dimming))
            }
            if abs(a) <= abs(b) {
                XCTAssertLessThanOrEqual(pa.rotation, pb.rotation + 1e-9)
                XCTAssertLessThanOrEqual(pa.dimming, pb.dimming + 1e-12)
            }
        }
    }

    /// For any cover on the left, the layout distance the row lays out for where it is drawn is the distance it stands at (what fills the screen covers what's drawn).
    func testLayoutDistanceInvertsWhereALeftCoverIsDrawn() {
        forAll { g in
            let metrics = row(&g)
            let distance = -g.double(0...12) * metrics.step
            let drawn = distance + metrics.pose(distance: distance).xShift
            XCTAssertEqual(metrics.layoutDistance(forVisual: drawn), -distance, accuracy: 1e-6 * max(1, -distance))
        }
    }

    /// For any row, the first right box's spine, as the one camera draws it, all but touches the middle cover: never over it, and only a sliver away.
    func testRightStackAllButTouchesTheMiddleCoverInAnyRow() {
        forAll(count: 60) { g in
            let metrics = row(&g)
            let stage = CoverFlow.Stage(metrics: metrics)
            let box = CoverFlow.Box(width: metrics.coverWidth, height: metrics.coverHeight, depth: metrics.boxDepth)
            func drawn(distance: Double) -> [(x: Double, y: Double)] {
                let place = stage.place(distance: distance, height: box.height, depth: box.depth)
                let turn = CoverFlow.Stage.turn(yaw: place.yaw)
                var points: [(x: Double, y: Double)] = []
                for x in [-box.width / 2, box.width / 2] {
                    for y in [-box.height / 2, box.height / 2] {
                        for z in [-box.depth / 2, box.depth / 2] {
                            let q = CoverFlow.apply(turn, (x * place.scale, y * place.scale, z * place.scale))
                            points.append(stage.drawn((place.x + q.x, place.y + q.y, place.z + q.z)))
                        }
                    }
                }
                return points
            }
            let gap = CoverFlow.closest(drawn(distance: 0), drawn(distance: metrics.step))
            XCTAssertGreaterThanOrEqual(gap, -0.5, "cover \(metrics.coverWidth)×\(metrics.coverHeight)")
            XCTAssertLessThan(gap, metrics.coverWidth * 0.015, "cover \(metrics.coverWidth)×\(metrics.coverHeight)")
        }
    }

    /// For any row and any turn, no corner of the tallest box reaches past the room left above and below the slot for turned covers (they clear the caption).
    func testTurnedBoxesStayInsideTheirOverhang() {
        forAll(count: 60) { g in
            let metrics = row(&g)
            let box = CoverFlow.Box(width: metrics.coverWidth, height: metrics.coverHeight, depth: metrics.boxDepth)
            let room = metrics.coverHeight / 2 + metrics.overhang + 0.5
            for _ in 0..<8 {
                let yaw = g.double(0...CoverFlow.sideAngle)
                for corner in CoverFlow.corners(box, yaw: yaw, eye: metrics.eye) {
                    XCTAssertLessThanOrEqual(abs(corner.y), room, "yaw \(yaw)")
                }
            }
        }
    }

    // MARK: Taps (2c9e1db)

    /// In any row a tap anywhere on the middle cover's front plays it, the right neighbour's tap area starts where the middle cover's ends, and covers further left reach further left.
    func testTapAreasFollowTheCoversDrawnInAnyRow() {
        forAll(count: 60) { g in
            let metrics = row(&g)
            let middle = metrics.restSpan(offset: 0)
            XCTAssertLessThanOrEqual(middle.left, -metrics.coverWidth / 2 + 1e-6)
            XCTAssertGreaterThanOrEqual(middle.right, metrics.coverWidth / 2 - 1e-6)
            let k = g.int(1...6)
            let right = metrics.restSpan(offset: k)
            XCTAssertGreaterThanOrEqual(Double(k) * metrics.step + right.left, middle.right - 1e-6, "offset \(k)")
            let left = metrics.restSpan(offset: -1), farLeft = metrics.restSpan(offset: -2)
            XCTAssertLessThan(-metrics.step + left.left, middle.left)
            XCTAssertLessThan(-2 * metrics.step + farLeft.left, -metrics.step + left.left)
        }
    }

    // MARK: Swipes

    /// Wherever a scroll is proposed and however it's let go, the row comes to rest on a cover inside the list; a scroll sent to a cover (no velocity) rests on the cover nearest it.
    func testRowAlwaysRestsOnACover() throws {
        try forAll { g in
            let metrics = row(&g)
            let count = g.int(1...200)
            let last = Double(count - 1) * metrics.step
            let proposed = g.double(-2...1.2) * max(last, metrics.step)
            let start = g.double(0...1) * last
            let release = start + g.double(-3...3) * metrics.step
            let velocity = g.bool(0.3) ? 0 : g.double(-12...12) // points per millisecond
            let offset = try XCTUnwrap(metrics.snappedOffset(proposed: proposed, start: start, release: release,
                                                             velocity: velocity, count: count))
            let index = offset / metrics.step
            XCTAssertEqual(index, index.rounded(), accuracy: 1e-9, "not on a cover: \(offset)")
            XCTAssertTrue((-1e-9...last + 1e-6).contains(offset), "outside the list: \(offset)")
            if velocity == 0 {
                XCTAssertLessThanOrEqual(abs(offset - min(max(proposed, 0), last)), metrics.step / 2 + 1e-9)
            }
        }
    }

    /// A swipe let go faster than a nudge always moves at least one game in its direction (unless the list ends there) and never more than the most one swipe may travel or the finger dragged.
    func testSwipesMoveTheirWayAndNeverRunAway() {
        forAll { g in
            let metrics = row(&g)
            let count = g.int(2...300)
            let from = g.int(0..<count)
            let start = (Double(from) + g.double(-0.49...0.49)) * metrics.step
            let release = start + g.double(-4...4) * metrics.step
            let direction: Double = g.bool() ? 1 : -1
            let speed = g.double(CoverFlow.swipeVelocity...12_000)
            let index = metrics.restingIndex(start: start, release: release, velocity: direction * speed, count: count)
            let moved = Double(index - from) * direction
            let end = direction > 0 ? count - 1 : 0
            XCTAssertTrue(moved >= 1 || index == end, "from \(from) at \(direction * speed) pt/s to \(index)")
            let dragged = ((release - Double(from) * metrics.step) / metrics.step * direction).rounded()
            XCTAssertLessThanOrEqual(moved, max(Double(CoverFlow.maxSwipeTravel), dragged))
        }
    }

    /// From the same start and release, a faster flick in the same direction never stops short of a slower one.
    func testFasterFlicksNeverTravelLess() {
        forAll { g in
            let metrics = row(&g)
            let count = g.int(2...300)
            let start = g.double(0...1) * Double(count - 1) * metrics.step
            let release = start + g.double(-2...2) * metrics.step
            let direction: Double = g.bool() ? 1 : -1
            let slow = g.double(CoverFlow.swipeVelocity...8000), fast = slow + g.double(0...6000)
            let a = metrics.restingIndex(start: start, release: release, velocity: direction * slow, count: count)
            let b = metrics.restingIndex(start: start, release: release, velocity: direction * fast, count: count)
            XCTAssertGreaterThanOrEqual(Double(b - a) * direction, 0, "\(slow) → \(a), \(fast) → \(b)")
        }
    }

    // MARK: Page rest under the navigation bar

    /// When the bar is at rest or search is revealed (`end >= 0`), pulls down (`proposed <= end`) pass through untouched so UIKit snaps search cleanly; pushes up cap at `end`; when the bar is collapsed (`end < 0`), the target snaps back to `end`.
    func testPageTargetPreservesPullsDownAndSnapsCollapsedBarToRest() {
        forAll { g in
            let visible = g.double(250...1000)
            let container = visible + g.double(-120...120)
            let content = visible + (g.bool(0.3) ? g.double(0...300) : 0)
            let proposed = g.double(-400...600)
            let target = CoverFlow.PageRest.target(
                proposed: proposed,
                visibleHeight: visible,
                containerHeight: container,
                contentHeight: content
            )
            let end = visible - container + max(0, content - visible)
            if end < 0 {
                XCTAssertEqual(target, end, accuracy: 1e-9, "collapsed bar didn't snap to rest: \(target) vs \(end)")
            } else if proposed <= end {
                XCTAssertEqual(target, proposed, accuracy: 1e-9, "pull down was clamped: \(proposed) → \(target) (end \(end))")
            } else {
                XCTAssertEqual(target, end, accuracy: 1e-9, "push up passed rest: \(target) vs \(end)")
            }
        }
    }

    /// A push up while the bar is collapsed or search is open returns to rest when content fits on screen.
    func testPushUpAlwaysReturnsToRestWhenPageFits() {
        forAll { g in
            let visible = g.double(300...1000)
            let container = visible + g.double(-100...120)
            let push = g.double(0...500) + max(0, visible - container)
            let target = CoverFlow.PageRest.target(
                proposed: push,
                visibleHeight: visible,
                containerHeight: container,
                contentHeight: visible
            )
            XCTAssertEqual(target, visible - container, accuracy: 1e-9)
        }
    }

    /// Only a push up (positive velocity) arms the post-release return to rest; a pull leaves it unarmed.
    func testOnlyAPushUpArmsTheReturnToRest() {
        forAll { g in
            let visible = g.double(300...1000)
            let velocity = g.bool(0.2) ? 0 : g.double(-10...10)
            let armed = CoverFlow.PageRest.pushRest(velocity: velocity, visibleHeight: visible)
            if velocity > 0 {
                XCTAssertEqual(armed, visible)
            } else {
                XCTAssertNil(armed)
            }
        }
    }

    /// A push up that stopped with the bar past rest scrolls on by the shortfall; at or above rest it does nothing.
    func testGoOnAdvancesOnlyWhenStoppedPastRest() {
        forAll { g in
            let rest = g.double(300...1000)
            let delta = g.double(-120...120)
            let container = rest + delta
            let move = CoverFlow.PageRest.goOn(pushRest: rest, container: container)
            if delta < -0.5 {
                XCTAssertEqual(move ?? .nan, -delta, accuracy: 1e-9)
            } else {
                XCTAssertNil(move)
            }
            XCTAssertNil(CoverFlow.PageRest.goOn(pushRest: nil, container: container))
        }
    }

    /// In compact height, any release that would land strictly mid-drawer snaps to fully hidden or
    /// fully shown; scrolling into content, overscrolling past fully open, or non-drawer states
    /// pass through untouched.
    func testCompactSearchTargetSnapsOnlyMidDrawerLandings() {
        forAll { g in
            let visible = g.double(220...450)
            let drawer = g.double(36...80)
            let reveal = g.double(-10...(drawer + 10))
            let container = visible - reveal
            let proposed = g.double(-150...300)
            let target = CoverFlow.PageRest.compactSearchTarget(
                proposed: proposed,
                visibleHeight: visible,
                containerHeight: container,
                drawerHeight: drawer
            )
            let inDrawerBand = reveal >= -1 && reveal <= drawer + 4
            let finalReveal = reveal - proposed
            if inDrawerBand && finalReveal > 1 && finalReveal < drawer - 1 {
                let expected = finalReveal < drawer * 0.5 ? reveal : -(drawer - reveal)
                XCTAssertEqual(target, expected, accuracy: 1e-9)
                let settledReveal = reveal - target
                XCTAssertTrue(abs(settledReveal) < 1e-9 || abs(settledReveal - drawer) < 1e-9)
            } else {
                XCTAssertEqual(target, proposed, accuracy: 1e-9)
            }
        }
    }
}
