// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// Cover Flow's geometry, layering, and tap-span invariants checked over arbitrary row sizes
/// and scroll offsets.
final class CoverFlowPropertyTests: XCTestCase {
    // MARK: Generators

    private func row(_ g: inout PropertyGenerator) -> CoverFlow.Metrics {
        CoverFlow.Metrics.fitting(
            width: g.double(320...1400),
            height: g.double(200...1000),
            tallestAspect: g.double(0.55...1.4),
            deepestBox: g.double(0.05...0.16)
        )
    }

    // MARK: Fitting the row

    /// For any space and tallest shape, every cover at least as wide as the tallest keeps the row width and stays inside the slot height.
    func testEveryCoverAtLeastAsWideAsTheTallestKeepsTheRowWidth() {
        forAll { g in
            let tallest = g.double(0.3...2)
            let metrics = CoverFlow.Metrics.fitting(
                width: g.double(100...1600),
                height: g.double(20...1200),
                tallestAspect: tallest,
                deepestBox: g.double(0...0.2)
            )
            for aspect in [tallest, g.double(tallest...3), g.double(tallest...3)] {
                let size = metrics.coverSize(aspect: aspect)
                XCTAssertEqual(size.width, metrics.coverWidth, "aspect \(aspect), tallest \(tallest)")
                XCTAssertLessThanOrEqual(size.height, metrics.coverHeight + 0.5, "aspect \(aspect)")
            }
        }
    }

    /// Any cover shape is drawn whole without stretching inside the slot bounds.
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

    /// Fitting never drops below the minimum width and stays inside the given height whenever the minimum fits.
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

    // MARK: Fan ordering, clearance, layering

    /// Covers keep monotonic horizontal order across any scroll distance, while rotation and dimming grow outward within their bounds.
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
                XCTAssertTrue((0...0.40 + 1e-9).contains(pose.dimming))
            }
            if abs(a) <= abs(b) {
                XCTAssertLessThanOrEqual(pa.rotation, pb.rotation + 1e-9)
                XCTAssertLessThanOrEqual(pa.dimming, pb.dimming + 1e-12)
            }
        }
    }

    /// The first right cover's projected spine clears the centre cover's right edge by `rightAir` in every row size.
    func testRightSpineClearsCentreCoverInAnyRow() {
        forAll { g in
            let metrics = row(&g)
            let centerRight = metrics.coverWidth / 2
            let firstRightSpineLeft = metrics.hingeX(steps: 1) - CoverFlow.Metrics.spineProjection(depth: metrics.boxDepth)
            XCTAssertEqual(firstRightSpineLeft - centerRight, metrics.rightAir, accuracy: 1e-9)
            XCTAssertGreaterThanOrEqual(firstRightSpineLeft, centerRight + 2 - 1e-9)
        }
    }

    /// The active cover always has the strictly highest z-layer, and layers fall monotonically away on both sides.
    func testCentredCoverAlwaysHasHighestLayer() {
        forAll { g in
            let centered = g.int(0...500)
            let other = g.int(0...500)
            guard other != centered else { return }
            XCTAssertLessThan(CoverFlow.layer(index: other, centeredAt: centered),
                              CoverFlow.layer(index: centered, centeredAt: centered))
            let farther = other + (other > centered ? 1 : -1)
            XCTAssertLessThan(CoverFlow.layer(index: farther, centeredAt: centered),
                              CoverFlow.layer(index: other, centeredAt: centered))
        }
    }

    // MARK: Taps

    /// In any row, the centre cover owns its full front width and side covers yield that band so tapping the centre always plays it.
    func testTapAreasFollowTheCoversDrawnInAnyRow() {
        forAll(count: 60) { g in
            let metrics = row(&g)
            let middle = metrics.restTapSpan(offset: 0)
            XCTAssertLessThanOrEqual(middle.left, -metrics.coverWidth / 2 + 1e-6)
            XCTAssertGreaterThanOrEqual(middle.right, metrics.coverWidth / 2 - 1e-6)
            let k = g.int(1...6)
            let right = metrics.restTapSpan(offset: k)
            XCTAssertGreaterThanOrEqual(Double(k) * metrics.step + right.left, middle.right - 1e-6, "offset \(k)")
            let left = metrics.restTapSpan(offset: -k)
            XCTAssertLessThanOrEqual(-Double(k) * metrics.step + left.right, middle.left + 1e-6, "offset \(-k)")
        }
    }
}
