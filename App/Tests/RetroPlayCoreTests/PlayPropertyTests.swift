// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// Play's input and audio rules checked over generated touches, stick paths, controller
/// presses and audio writes rather than the handful the regression tests pick.
final class PlayPropertyTests: XCTestCase {
    // MARK: The touch stick (f988c9a, baef1b4, 6e65afa, 7f726b8)

    /// For any touch, the stick reads within the unit circle, in the touch's direction (Y up), zero inside the deadzone and full tilt anywhere at or past the rim.
    func testStickReadsInTheTouchsDirectionUpToFullTilt() {
        forAll(count: 500) { g in
            let radius = g.double(10...120), deadzone = g.double(0...0.3)
            let angle = g.double(0...(2 * .pi)), distance = g.double(0...3) * radius
            let dx = cos(angle) * distance, dy = sin(angle) * distance
            let v = PadHitTesting.analogUnit(dx: dx, dy: dy, radius: radius, deadzone: deadzone)
            let magnitude = (v.x * v.x + v.y * v.y).squareRoot()
            XCTAssertLessThanOrEqual(magnitude, 1 + 1e-9)
            if distance <= deadzone * radius {
                XCTAssertEqual(magnitude, 0)
            } else {
                // Same direction, view space (Y down) to stick space (Y up).
                XCTAssertEqual(v.x * -dy - v.y * dx, 0, accuracy: 1e-9 * max(1, distance))
                XCTAssertGreaterThanOrEqual(v.x * dx - v.y * dy, 0)
            }
            if distance >= radius { XCTAssertEqual(magnitude, 1, accuracy: 1e-9) }
        }
    }

    /// Along any direction a longer push never reads less, and a small move from where the thumb landed reads small (true analog, no jump at the deadzone).
    func testStickGrowsSmoothlyWithThePush() {
        forAll(count: 300) { g in
            let radius = g.double(10...120), deadzone = g.double(0...0.3)
            let angle = g.double(0...(2 * .pi))
            let near = g.double(0...1.5) * radius, far = near + g.double(0...radius)
            func tilt(_ d: Double) -> Double {
                let v = PadHitTesting.analogUnit(dx: cos(angle) * d, dy: sin(angle) * d, radius: radius, deadzone: deadzone)
                return (v.x * v.x + v.y * v.y).squareRoot()
            }
            XCTAssertLessThanOrEqual(tilt(near), tilt(far) + 1e-9)
            // Just past the deadzone the reading is just past zero.
            let step = g.double(0...0.05)
            XCTAssertLessThanOrEqual(tilt((deadzone + step) * radius), step / (1 - deadzone) + 1e-9)
        }
    }

    /// The stick's reading depends only on where the thumb is now, whatever path it took: past the rim it holds full tilt, and back over the stick it eases straight back.
    func testStickDependsOnlyOnWhereTheThumbIs() {
        forAll { g in
            let landX = g.double(0...400), landY = g.double(0...400), radius = g.double(20...90)
            var stick = TouchStick(originX: landX, originY: landY, radius: radius)
            for _ in 0..<g.int(0...20) {
                _ = stick.update(x: landX + g.double(-4...4) * radius, y: landY + g.double(-4...4) * radius)
            }
            let x = landX + g.double(-2...2) * radius, y = landY + g.double(-2...2) * radius
            var fresh = TouchStick(originX: landX, originY: landY, radius: radius)
            let a = stick.update(x: x, y: y), b = fresh.update(x: x, y: y)
            XCTAssertEqual(a.x, b.x)
            XCTAssertEqual(a.y, b.y)
            let back = stick.update(x: landX, y: landY)
            XCTAssertEqual(back.x, 0)
            XCTAssertEqual(back.y, 0)
        }
    }

    /// Any round-stick position maps into the PSP's square range in the same direction, its larger axis carrying the whole push: a full push in any direction reads full on that axis.
    func testRoundStickFillsThePSPsSquare() {
        forAll(count: 500) { g in
            let angle = g.double(0...(2 * .pi)), push = g.double(0...1.2)
            let x = cos(angle) * push, y = sin(angle) * push
            let s = PadHitTesting.circleToSquare(x: x, y: y)
            XCTAssertTrue((-1...1).contains(s.x) && (-1...1).contains(s.y))
            XCTAssertEqual(max(abs(s.x), abs(s.y)), min(push, 1), accuracy: 1e-9)
            XCTAssertEqual(s.x * y - s.y * x, 0, accuracy: 1e-9, "direction kept")
            XCTAssertGreaterThanOrEqual(s.x * x + s.y * y, 0)
        }
    }

    /// The N64-style stick never reads past its magnitude on either axis, and reads zero inside the deadzone.
    func testAnalogStaysWithinItsMagnitude() {
        forAll(count: 300) { g in
            let radius = g.double(10...120), magnitude = Int8(g.int(1...127))
            let dx = g.double(-3...3) * radius, dy = g.double(-3...3) * radius
            let v = PadHitTesting.analog(dx: dx, dy: dy, radius: radius, maxMagnitude: magnitude)
            XCTAssertLessThanOrEqual(abs(Int(v.x)), Int(magnitude))
            XCTAssertLessThanOrEqual(abs(Int(v.y)), Int(magnitude))
            if (dx * dx + dy * dy).squareRoot() < 0.12 * radius { XCTAssertTrue(v.x == 0 && v.y == 0) }
        }
    }

    /// For any touch on the D-pad, opposite directions never press together, nothing presses inside the deadzone, and something always does outside it.
    func testDPadNeverPressesOpposites() {
        forAll(count: 500) { g in
            let dx = g.double(-80...80), dy = g.double(-80...80)
            let d = PadHitTesting.dpad(dx: dx, dy: dy)
            XCTAssertFalse(d.up && d.down)
            XCTAssertFalse(d.left && d.right)
            let pressed = d.up || d.down || d.left || d.right
            XCTAssertEqual(pressed, (dx * dx + dy * dy).squareRoot() >= 10, "\(dx), \(dy)")
        }
    }

    /// Any touch, inside the bottom screen or dragged past it, lands on one of the DS's 256×192 pixels.
    func testDSTouchStaysOnTheScreen() {
        forAll { g in
            let width = g.double(1...800), height = g.double(1...600)
            let p = PadHitTesting.ndsTouch(x: g.double(-100...900), y: g.double(-100...700), width: width, height: height)
            XCTAssertLessThanOrEqual(p.x, 255)
            XCTAssertLessThanOrEqual(p.y, 191)
        }
    }

    // MARK: The pause menu and controllers (4f24c21, ed23560)

    private static let roles: [PadRole] = [.south, .east, .west, .north, .leftShoulder, .rightShoulder, .leftTrigger,
                                           .rightTrigger, .start, .select, .up, .down, .left, .right]

    /// Over any run of controller presses and menu opens and closes, the game sees nothing while the menu is open, and after it closes a button sees the game only once it's been let go since (A on Resume never lands as a press), everything else straight away.
    func testMenuPressesNeverReachTheGame() {
        forAll { g in
            var gate = MenuInputGate()
            var open = false
            var heldSinceClose: PadRole = []
            var latest = PhysicalPadState.neutral
            for _ in 0..<g.int(1...40) {
                if g.bool(0.2) {
                    open.toggle()
                    if !open { heldSinceClose = latest.roles }
                    let seen = gate.setMenuOpen(open)
                    XCTAssertEqual(seen, open ? .neutral : { var p = latest; p.roles.subtract(heldSinceClose); return p }())
                    continue
                }
                var pad = PhysicalPadState(roles: PadRole(g.subset(Self.roles)),
                                           leftStickX: Float(g.double(-1...1)), leftStickY: Float(g.double(-1...1)))
                if g.bool(0.5) { pad.roles.formUnion(latest.roles) } // keep holding what was held
                latest = pad
                heldSinceClose.formIntersection(pad.roles)
                let seen = gate.filter(pad)
                if open {
                    XCTAssertEqual(seen, .neutral)
                } else {
                    XCTAssertEqual(seen.roles, pad.roles.subtracting(heldSinceClose))
                    XCTAssertEqual(seen.leftStickX, pad.leftStickX)
                    XCTAssertEqual(seen.leftStickY, pad.leftStickY)
                }
            }
        }
    }

    /// The touch controls show whenever there's no controller, whatever the setting.
    func testNoControllerAlwaysShowsTheTouchControls() {
        for touch in [false, true] {
            XCTAssertTrue(ControllerHandover.showsTouchControls(hasController: false, touchWithController: touch))
        }
        XCTAssertFalse(ControllerHandover.pausesOnDisconnect)
    }

    // MARK: The landscape row (d8ddc29, d62d9e2)

    /// Any system's small buttons split either side of the row in their order, the extra one on the right; the gap and the picture's reserve are never negative.
    func testTheCentreRowSplitsInOrder() {
        forAll { g in
            let buttons = Array(0..<g.int(0...6))
            let split = LandscapeCentreRow.split(buttons)
            XCTAssertEqual(split.left + split.right, buttons)
            XCTAssertTrue([0, 1].contains(split.right.count - split.left.count))
            XCTAssertGreaterThanOrEqual(LandscapeCentreRow.gap(width: g.double(0...1400), columnWidth: g.double(0...400),
                                                               edgeInset: g.double(0...60)), 0)
            XCTAssertGreaterThanOrEqual(LandscapeCentreRow.pictureReserve(bottomSafeArea: g.double(0...80)), 0)
        }
    }

    /// Each fallback style of the row is no wider than the one before it, so the first that fits is the roomiest that does.
    func testRowStylesOnlyGetSmaller() {
        for (wider, narrower) in zip(LandscapeCentreRow.styles, LandscapeCentreRow.styles.dropFirst()) {
            XCTAssertLessThanOrEqual(narrower.buttonWidth, wider.buttonWidth)
            XCTAssertLessThanOrEqual(narrower.buttonSpacing, wider.buttonSpacing)
            XCTAssertLessThanOrEqual(narrower.sideSpacing, wider.sideSpacing)
            XCTAssertLessThanOrEqual(narrower.buttonScale, wider.buttonScale)
            XCTAssertNotEqual(narrower, wider)
        }
    }

    // MARK: Audio (5028062)

    /// Over any run of writes and reads, the ring hands out exactly the frames written, in order, dropping only what didn't fit when it was full.
    func testAudioRingIsAFirstInFirstOutQueue() {
        forAll { g in
            let ring = AudioRingBuffer(capacity: g.int(1...300))
            var model: [Int16] = [] // interleaved, as the ring holds them
            var next: Int16 = 1
            for _ in 0..<g.int(1...60) {
                if g.bool() {
                    let count = g.int(0...200)
                    let frames: [Int16] = (0..<count * 2).map { _ in defer { next &+= 1 }; return next }
                    // One spare frame, so even an empty write has a pointer to pass.
                    let written = (frames + [0, 0]).withUnsafeBufferPointer { buffer in
                        buffer.baseAddress.map { ring.write($0, count: count) } ?? 0
                    }
                    let fits = min(count, ring.capacity - model.count / 2)
                    XCTAssertEqual(written, fits)
                    model += frames.prefix(fits * 2)
                } else {
                    XCTAssertEqual(ring.availableFrames, model.count / 2)
                    for offset in 0..<ring.availableFrames {
                        let frame = ring.peek(offset)
                        XCTAssertEqual([frame.left, frame.right], Array(model[offset * 2..<offset * 2 + 2]))
                    }
                    let take = g.int(-5...(ring.availableFrames + 5))
                    ring.consume(take)
                    model.removeFirst(min(max(take, 0), model.count / 2) * 2)
                }
                XCTAssertEqual(ring.availableFrames, model.count / 2)
            }
        }
    }
}
