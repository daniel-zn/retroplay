// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

final class CoverFlowTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID(), d = UUID()

    // MARK: Focus after the list changes

    /// Keeps the centred game in place when the list is re-sorted and it is still present.
    func testKeepsTheCentredGameWhileItIsListed() {
        XCTAssertEqual(CoverFlow.focus(in: [c, a, b], current: a, currentIndex: 0, remembered: b), a)
    }

    /// Replaces a deleted middle game with the game that moved into its slot.
    func testDeletedGameIsReplacedByTheOneThatTookItsPlace() {
        XCTAssertEqual(CoverFlow.focus(in: [a, c, d], current: b, currentIndex: 1), c)
    }

    /// Centres the new last game when the old last game is deleted.
    func testDeletingTheLastGameCentresTheNewLast() {
        XCTAssertEqual(CoverFlow.focus(in: [a, b], current: c, currentIndex: 2), b)
    }

    /// Restores the game last centred in a filter when switching back to it.
    func testSwitchingFilterReturnsToTheGameLastCentredThere() {
        XCTAssertEqual(CoverFlow.focus(in: [a, b, c], current: d, remembered: c), c)
    }

    /// Prefers a filter's remembered game over carrying the previous filter's centred game.
    func testSwitchingBackToAFilterBeatsKeepingTheCentredGame() {
        XCTAssertEqual(CoverFlow.focus(in: [a, b, c], current: b, remembered: c), c)
    }

    /// Keeps the centred game on first visit to a filter that contains it.
    func testFirstVisitToAFilterKeepsTheCentredGameWhenItHasIt() {
        XCTAssertEqual(CoverFlow.focus(in: [a, b, c], current: b, remembered: nil), b)
        XCTAssertEqual(CoverFlow.focus(in: [a, b, c], current: b, remembered: d), b)
    }

    /// Falls back to the first game when neither the remembered nor current game is listed.
    func testFallsBackToTheFirstGame() {
        XCTAssertEqual(CoverFlow.focus(in: [a, b], current: d, remembered: c), a)
        XCTAssertEqual(CoverFlow.focus(in: [a, b], current: nil), a)
    }

    /// Returns no focus for an empty list.
    func testEmptyListHasNoFocus() {
        XCTAssertNil(CoverFlow.focus(in: [], current: a, currentIndex: 0, remembered: a))
    }

    // MARK: Remembered position

    /// Round-trips per-filter focus memory through its serialized string.
    func testMemoryRoundTrips() {
        var memory = CoverFlow.Memory(raw: "")
        memory["all"] = a
        memory["gba"] = b
        let restored = CoverFlow.Memory(raw: memory.raw)
        XCTAssertEqual(restored, memory)
        XCTAssertEqual(restored["all"], a)
        XCTAssertEqual(restored["gba"], b)
        XCTAssertNil(restored["n64"])
    }

    /// Overwrites and removes individual filter entries in focus memory.
    func testMemoryOverwritesAndClears() {
        var memory = CoverFlow.Memory(raw: "all=\(a.uuidString)")
        memory["all"] = c
        XCTAssertEqual(CoverFlow.Memory(raw: memory.raw)["all"], c)
        memory["all"] = nil
        XCTAssertEqual(memory.raw, "")
    }

    /// Ignores malformed entries when decoding persisted focus memory.
    func testMemorySkipsDamagedEntries() {
        let memory = CoverFlow.Memory(raw: "all=nonsense;;gba;nds=\(d.uuidString)")
        XCTAssertEqual(memory.games, ["nds": d])
    }

    // MARK: Geometry

    /// Draws every cover shape at the row's width without stretching and fits overly tall art to the slot height.
    func testEveryCoverSharesOneWidth() {
        let metrics = CoverFlow.Metrics.fitting(width: 402, height: 560, tallestAspect: 0.58)
        for aspect in [0.58, 0.71, 1.0, 1.1, 1.37, 1.4] {
            let size = metrics.coverSize(aspect: aspect)
            XCTAssertEqual(size.width, metrics.coverWidth, "for \(aspect)")
            XCTAssertEqual(size.width / size.height, aspect, accuracy: 1e-9, "for \(aspect)")
            XCTAssertLessThanOrEqual(size.height, metrics.coverHeight + 0.5)
        }
        let taller = metrics.coverSize(aspect: 0.5)
        XCTAssertEqual(taller.height, metrics.coverHeight)
        XCTAssertLessThan(taller.width, metrics.coverWidth)
    }

    /// Limits cover width from the tallest system aspect in height-constrained landscape layouts.
    func testTheTallestCoverSetsTheWidth() {
        let upright = CoverFlow.Metrics.fitting(width: 874, height: 280, tallestAspect: 0.71)
        XCTAssertEqual(upright.coverWidth, (280 * 0.71).rounded(.down))
        XCTAssertLessThanOrEqual(upright.coverHeight, 280)
        let psp = CoverFlow.Metrics.fitting(width: 874, height: 280, tallestAspect: 0.58)
        XCTAssertLessThan(psp.coverWidth, upright.coverWidth)
        XCTAssertLessThanOrEqual(psp.coverHeight, 280)
        let wide = CoverFlow.Metrics.fitting(width: 874, height: 280, tallestAspect: 1.37)
        XCTAssertEqual(wide.coverWidth, 383)
        XCTAssertEqual(CoverFlow.Metrics.fitting(width: 750, height: 40).coverWidth, 110)
    }

    /// Sizes portrait covers to 60% of the screen width while keeping the tallest box inside the available height.
    func testPortraitCoverFillsMostOfTheScreen() {
        let metrics = CoverFlow.Metrics.fitting(width: 440, height: 560, tallestAspect: 0.71)
        XCTAssertEqual(metrics.coverWidth, (440 * 0.6).rounded(.down))
        XCTAssertLessThan(metrics.coverWidth, 440 * 0.62)
        XCTAssertLessThanOrEqual(metrics.coverHeight, 560)
        XCTAssertEqual(CoverFlow.Metrics.fitting(width: 375, height: 500).coverWidth, 225)
        let squeezed = CoverFlow.Metrics.fitting(width: 402, height: 240)
        XCTAssertEqual(squeezed.coverWidth, (240 * 0.71).rounded(.down))
        XCTAssertLessThanOrEqual(squeezed.coverHeight, 240)
    }

    /// Uses a controlled scroll step wider than stacked spacing and at least 120 points.
    func testOneGameIsAFullDragAway() {
        let metrics = CoverFlow.Metrics(coverSide: 300)
        XCTAssertGreaterThan(metrics.step, metrics.stackSpacing * 2)
        XCTAssertGreaterThanOrEqual(metrics.step, 120)
        XCTAssertEqual(CoverFlow.Metrics.fitting(width: 874, height: 190).step, 120)
    }

    /// Keeps the spine projection equal to the turned spine's horizontal width (`depth * sin(sideAngle)`).
    func testSpineProjectionUsesPerpendicularAngle() {
        let expected = 26 * sin(CoverFlow.sideAngle * .pi / 180)
        XCTAssertEqual(CoverFlow.Metrics.spineProjection(depth: 26), expected, accuracy: 1e-9)
        XCTAssertGreaterThan(CoverFlow.Metrics.spineProjection(depth: 26), 26 * cos(CoverFlow.sideAngle * .pi / 180))
    }

    /// Places the first right spine cleanly past the centre cover's right edge by `rightAir`.
    func testFirstRightSpineClearsCentreCoverWithAir() {
        let metrics = CoverFlow.Metrics.fitting(width: 393, height: 560, tallestAspect: 0.71, deepestBox: 0.13)
        let centerRight = metrics.coverWidth / 2
        let firstRightHinge = metrics.hingeX(steps: 1)
        let firstRightSpineLeft = firstRightHinge - CoverFlow.Metrics.spineProjection(depth: metrics.boxDepth)
        XCTAssertEqual(firstRightSpineLeft - centerRight, metrics.rightAir, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(metrics.rightAir, 2)
    }

    /// Places the first left hinge `firstLeftHingeGap` outside the centre cover's left edge with its spine visible inside a 393 pt screen.
    func testFirstLeftCoverShowsInsidePhoneEdge() {
        let metrics = CoverFlow.Metrics.fitting(width: 393, height: 560, tallestAspect: 0.71, deepestBox: 0.13)
        let centerHinge = -metrics.coverWidth / 2
        let firstLeftHinge = metrics.hingeX(steps: -1)
        XCTAssertEqual(centerHinge - firstLeftHinge, metrics.firstLeftHingeGap, accuracy: 1e-9)
        let spineLeftScreenX = 393 / 2 + firstLeftHinge - CoverFlow.Metrics.spineProjection(depth: metrics.boxDepth)
        XCTAssertGreaterThan(spineLeftScreenX, 0)
    }

    /// Spaces covers past the first by `stackSpacing` on both sides while keeping the right stack balanced.
    func testCoversPastTheFirstKeepStackSpacing() {
        let metrics = CoverFlow.Metrics(coverWidth: 235, coverHeight: 331, boxDepth: 26)
        XCTAssertEqual(metrics.hingeX(steps: -1) - metrics.hingeX(steps: -2), metrics.stackSpacing, accuracy: 1e-9)
        XCTAssertEqual(metrics.hingeX(steps: -2) - metrics.hingeX(steps: -3), metrics.stackSpacing, accuracy: 1e-9)
        XCTAssertEqual(metrics.hingeX(steps: 2) - metrics.hingeX(steps: 1), metrics.stackSpacing, accuracy: 1e-9)
        XCTAssertEqual(metrics.hingeX(steps: 3) - metrics.hingeX(steps: 2), metrics.stackSpacing, accuracy: 1e-9)
    }

    /// Draws the middle cover flat, unshifted, and undimmed.
    func testMiddleCoverFacesFront() {
        let pose = CoverFlow.Metrics(coverSide: 200).pose(distance: 0)
        XCTAssertEqual(pose.rotation, 0)
        XCTAssertEqual(pose.xShift, 0)
        XCTAssertEqual(pose.dimming, 0)
    }

    /// Turns both side stacks to the same positive yaw angle like a fanned deck.
    func testAllSideCoversFaceRight() {
        let metrics = CoverFlow.Metrics(coverSide: 200)
        for fraction in [0.25, 0.5, 1, 3] {
            let right = metrics.pose(distance: metrics.step * fraction)
            let left = metrics.pose(distance: -metrics.step * fraction)
            XCTAssertGreaterThan(right.rotation, 0)
            XCTAssertEqual(left.rotation, right.rotation, accuracy: 1e-9)
        }
    }

    /// Eases rotation smoothly from zero to `sideAngle` without reversing.
    func testTurnEasesInAndOut() {
        let metrics = CoverFlow.Metrics(coverSide: 200)
        func turn(_ fraction: Double) -> Double { abs(metrics.pose(distance: metrics.step * fraction).rotation) }
        XCTAssertLessThan(turn(0.1), CoverFlow.sideAngle * 0.05)
        XCTAssertEqual(turn(0.5), CoverFlow.sideAngle / 2, accuracy: 1e-9)
        XCTAssertGreaterThan(turn(0.9), CoverFlow.sideAngle * 0.95)
        XCTAssertLessThan(abs(metrics.pose(distance: 1).rotation), 0.1)
        var last = 0.0
        for i in 1...100 {
            let now = turn(Double(i) / 100)
            XCTAssertGreaterThanOrEqual(now, last)
            last = now
        }
    }

    /// Keeps cardboard cartridge boxes deeper than disc and card cases.
    func testCardboardBoxesAreDeeperThanCases() {
        for box in [SystemID.nes, .snes, .n64, .gba, .atari7800] {
            for disc in [SystemID.psp, .nds, .ps1] {
                XCTAssertGreaterThan(CoverFlow.boxDepth(box), CoverFlow.boxDepth(disc))
            }
        }
    }

    /// Places the centred cover strictly on top with both stacks descending outward behind it.
    func testCentredCoverAlwaysSitsOnTop() {
        XCTAssertEqual(CoverFlow.layer(index: 5, centeredAt: 5), 0)
        XCTAssertLessThan(CoverFlow.layer(index: 4, centeredAt: 5), CoverFlow.layer(index: 5, centeredAt: 5))
        XCTAssertLessThan(CoverFlow.layer(index: 6, centeredAt: 5), CoverFlow.layer(index: 5, centeredAt: 5))
        XCTAssertLessThan(CoverFlow.layer(index: 3, centeredAt: 5), CoverFlow.layer(index: 4, centeredAt: 5))
        XCTAssertLessThan(CoverFlow.layer(index: 7, centeredAt: 5), CoverFlow.layer(index: 6, centeredAt: 5))
        XCTAssertEqual(CoverFlow.layer(index: 4, centeredAt: 5), CoverFlow.layer(index: 6, centeredAt: 5))
    }

    /// Gives the centre cover its full front width as its tap span and keeps side covers outside that band.
    func testRestTapSpanProtectsCentreCover() {
        let metrics = CoverFlow.Metrics(coverWidth: 235, coverHeight: 331, boxDepth: 26)
        let center = metrics.restTapSpan(offset: 0)
        XCTAssertEqual(center.left, -metrics.coverWidth / 2, accuracy: 1e-9)
        XCTAssertEqual(center.right, metrics.coverWidth / 2, accuracy: 1e-9)
        let left = metrics.restTapSpan(offset: -1)
        XCTAssertLessThanOrEqual(-metrics.step + left.right, center.left + 1e-9)
        let right = metrics.restTapSpan(offset: 1)
        XCTAssertGreaterThanOrEqual(metrics.step + right.left, center.right - 1e-9)
    }

    /// Uses a cover's own spine depth for its tap span so shallow cases in a mixed library match their drawn edges.
    func testRestTapSpanUsesCoverSpineDepthInMixedLibrary() {
        let metrics = CoverFlow.Metrics.fitting(
            width: 393,
            height: 560,
            tallestAspect: 0.71,
            deepestBox: CoverFlow.boxDepth(.atari7800)
        )
        let ps1Depth = (metrics.coverWidth * CoverFlow.boxDepth(.ps1)).rounded()
        let leftSpan = metrics.restTapSpan(offset: -1, spineDepth: ps1Depth)
        let expectedLeftEdge = metrics.hingeX(steps: -1, spineDepth: ps1Depth) - CoverFlow.Metrics.spineProjection(depth: ps1Depth)
        XCTAssertEqual(-metrics.step + leftSpan.left, expectedLeftEdge, accuracy: 1e-9)
        let rightSpan = metrics.restTapSpan(offset: 1, spineDepth: ps1Depth)
        let expectedRightEdge = metrics.hingeX(steps: 1, spineDepth: ps1Depth) + metrics.coverWidth * cos(CoverFlow.sideAngle * .pi / 180)
        XCTAssertEqual(metrics.step + rightSpan.right, expectedRightEdge, accuracy: 1e-9)
        XCTAssertGreaterThan(leftSpan.left, metrics.restTapSpan(offset: -1).left)
        XCTAssertLessThan(rightSpan.right, metrics.restTapSpan(offset: 1).right)
    }

    /// Rounds horizontal scroll offsets to the nearest cover index and clamps to the list bounds.
    func testIndexForOffsetRoundsAndClamps() {
        let metrics = CoverFlow.Metrics(coverSide: 200)
        XCTAssertEqual(metrics.index(forOffset: 0, count: 10), 0)
        XCTAssertEqual(metrics.index(forOffset: metrics.step * 2.4, count: 10), 2)
        XCTAssertEqual(metrics.index(forOffset: metrics.step * 2.6, count: 10), 3)
        XCTAssertEqual(metrics.index(forOffset: -50, count: 10), 0)
        XCTAssertEqual(metrics.index(forOffset: metrics.step * 40, count: 10), 9)
        XCTAssertEqual(metrics.index(forOffset: 100, count: 0), 0)
    }

    // MARK: Smoothness invariants

    /// Ensures position, rotation, and dimming change continuously without sudden speed jumps
    /// every 0.5 pt across portrait, landscape, mixed cover shapes, and depths.
    func testPoseSpeedIsContinuousEveryHalfPoint() {
        let rows: [(name: String, metrics: CoverFlow.Metrics)] = [
            ("393 portrait GBA", CoverFlow.Metrics.fitting(width: 393, height: 560, tallestAspect: 0.71, deepestBox: CoverFlow.boxDepth(.gba))),
            ("440 portrait ProMax", CoverFlow.Metrics.fitting(width: 440, height: 620, tallestAspect: 0.71, deepestBox: CoverFlow.boxDepth(.gba))),
            ("852 landscape GBA", CoverFlow.Metrics.fitting(width: 852, height: 210, tallestAspect: 0.71, deepestBox: CoverFlow.boxDepth(.gba), minimum: 64)),
            ("852 landscape PSP", CoverFlow.Metrics.fitting(width: 852, height: 210, tallestAspect: 0.58, deepestBox: CoverFlow.boxDepth(.psp), minimum: 64)),
            ("956 landscape mixed", CoverFlow.Metrics.fitting(width: 956, height: 260, tallestAspect: 0.58, deepestBox: CoverFlow.boxDepth(.atari7800), minimum: 64)),
            ("1024 iPad wide", CoverFlow.Metrics.fitting(width: 1024, height: 600, tallestAspect: 1.37, deepestBox: CoverFlow.boxDepth(.ps1))),
        ]
        let dx = 0.5
        for (name, m) in rows {
            for depthRatio in [CoverFlow.boxDepth(.ps1), CoverFlow.boxDepth(.gba), CoverFlow.boxDepth(.atari7800)] {
                let depth = (m.coverWidth * depthRatio).rounded()
                let span = 4.5 * m.step
                let count = Int((2 * span) / dx)
                var prevXSpeed: Double?
                var prevRotSpeed: Double?
                var prevDimSpeed: Double?
                var prevHinge = -Double.infinity
                for i in 0..<count {
                    let d0 = -span + Double(i) * dx
                    let d1 = d0 + dx
                    let p0 = m.pose(distance: d0, spineDepth: depth)
                    let p1 = m.pose(distance: d1, spineDepth: depth)
                    let h0 = d0 + p0.xShift
                    let h1 = d1 + p1.xShift
                    XCTAssertGreaterThan(h1, h0, "\(name) d=\(depthRatio) at \(d0): non-monotonic hinge")
                    prevHinge = h1
                    let xSpeed = (h1 - h0) / dx
                    let rotSpeed = (p1.rotation - p0.rotation) / dx
                    let dimSpeed = (p1.dimming - p0.dimming) / dx
                    if let px = prevXSpeed {
                        // Continuous first derivative: over 0.5 pt, speed changes gently (< 0.15 pt/pt).
                        XCTAssertLessThan(abs(xSpeed - px), 0.15, "\(name) d=\(depthRatio) at \(d0): xSpeed jumped \(px) -> \(xSpeed)")
                    }
                    if let pr = prevRotSpeed {
                        XCTAssertLessThan(abs(rotSpeed - pr), 0.15, "\(name) d=\(depthRatio) at \(d0): rotSpeed jumped \(pr) -> \(rotSpeed)")
                    }
                    if let pd = prevDimSpeed {
                        XCTAssertLessThan(abs(dimSpeed - pd), 0.005, "\(name) d=\(depthRatio) at \(d0): dimSpeed jumped \(pd) -> \(dimSpeed)")
                    }
                    prevXSpeed = xSpeed
                    prevRotSpeed = rotSpeed
                    prevDimSpeed = dimSpeed
                }
                _ = prevHinge
            }
        }
    }

    /// Adjacent covers must not visibly overlap at the distance where their layer order swaps.
    func testLayerOrderNeverFlipsWhileOverlapping() {
        let rows: [(name: String, width: Double, height: Double, aspect: Double, minW: Double)] = [
            ("393 portrait", 393, 560, 0.71, 110),
            ("440 portrait", 440, 620, 0.71, 110),
            ("852 landscape GBA", 852, 210, 0.71, 64),
            ("852 landscape PSP", 852, 210, 0.58, 64),
            ("956 landscape wide", 956, 260, 1.37, 64),
        ]
        let depths = [CoverFlow.boxDepth(.ps1), CoverFlow.boxDepth(.nds), CoverFlow.boxDepth(.gba), CoverFlow.boxDepth(.atari7800)]
        for row in rows {
            let m = CoverFlow.Metrics.fitting(width: row.width, height: row.height, tallestAspect: row.aspect, deepestBox: CoverFlow.boxDepth(.atari7800), minimum: row.minW)
            for da in depths {
                let depthA = (m.coverWidth * da).rounded()
                for db in depths {
                    let depthB = (m.coverWidth * db).rounded()
                    var prevOrder: Bool?
                    let dx = 0.5
                    let steps = Int((m.step * 2) / dx)
                    for i in 0...steps {
                        let offset = Double(i) * dx
                        // Evaluate cover 0 vs cover 1 around offset in [0, 2 * step].
                        let centered = m.layerIndex(forOffset: offset, count: 4)
                        let aInFront = CoverFlow.layer(index: 0, centeredAt: centered) > CoverFlow.layer(index: 1, centeredAt: centered)
                        if let prev = prevOrder, prev != aInFront {
                            let dA = -offset
                            let dB = m.step - offset
                            let pA = m.pose(distance: dA, spineDepth: depthA)
                            let pB = m.pose(distance: dB, spineDepth: depthB)
                            let hA = m.hingeX(steps: dA / m.step, spineDepth: depthA)
                            let hB = m.hingeX(steps: dB / m.step, spineDepth: depthB)
                            let rightA = hA + m.coverWidth * cos(pA.rotation * .pi / 180)
                            let leftB = hB - depthB * sin(pB.rotation * .pi / 180)
                            XCTAssertLessThanOrEqual(rightA, leftB + 0.01,
                                "\(row.name) (\(da),\(db)): layer flipped at offset=\(offset) while overlapping by \(rightA - leftB) pt")
                        }
                        prevOrder = aInFront
                    }
                }
            }
        }
    }

    /// Every cover with drawn pixels inside the viewport stays inside `visibleReach(viewportWidth:)`,
    /// keeping the live cover count bounded regardless of library size.
    func testVisibleReachCoversEveryOnScreenPixel() {
        let rows: [(name: String, width: Double, height: Double, aspect: Double, minW: Double)] = [
            ("393 portrait GBA", 393, 560, 0.71, 110),
            ("440 portrait ProMax", 440, 620, 0.71, 110),
            ("852 landscape GBA", 852, 210, 0.71, 64),
            ("852 landscape PSP", 852, 210, 0.58, 64),
            ("956 landscape ProMax", 956, 260, 0.71, 64),
            ("1024 iPad GBA", 1024, 600, 0.71, 110),
        ]
        for row in rows {
            let m = CoverFlow.Metrics.fitting(width: row.width, height: row.height, tallestAspect: row.aspect, deepestBox: CoverFlow.boxDepth(.atari7800), minimum: row.minW)
            let reach = m.visibleReach(viewportWidth: row.width)
            let half = row.width / 2
            // One step beyond the reach on both sides must be strictly off screen for any sub-step offset.
            for sub in [0.0, 0.5, 0.99] {
                let leftT = -Double(reach.left) - sub
                let leftHinge = m.hingeX(steps: leftT)
                let leftFrontRight = leftHinge + m.coverWidth * cos(CoverFlow.sideAngle * .pi / 180)
                XCTAssertLessThanOrEqual(leftFrontRight, -half,
                    "\(row.name): left cover at t=\(leftT) still drawn up to \(leftFrontRight) (screen \(-half)) beyond reach \(reach.left)")
                let rightT = Double(reach.right) + sub
                let rightHinge = m.hingeX(steps: rightT)
                let rightSpineLeft = rightHinge - CoverFlow.Metrics.spineProjection(depth: m.boxDepth)
                XCTAssertGreaterThanOrEqual(rightSpineLeft, half,
                    "\(row.name): right cover at t=\(rightT) still drawn from \(rightSpineLeft) (screen \(half)) beyond reach \(reach.right)")
            }
            // Reach stays bounded for large libraries (never keeps hundreds of covers alive).
            XCTAssertLessThanOrEqual(reach.left + reach.right + 1, 40, "\(row.name): reach too wide \(reach)")
        }
    }
}
