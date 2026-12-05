// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Geometry helpers for on-screen pads. UI views map gestures through these so
/// D-pad / stick / DS touch behavior stays testable without SwiftUI.
public enum PadHitTesting {
    /// Four-way (+ optional diagonals) from a touch offset in view space (Y down).
    /// `diagonalRatio` is how much the weaker axis must match the stronger to count
    /// (0.38 ≈ generous diagonals, still ignores near-axis jitter).
    public static func dpad(
        dx: Double,
        dy: Double,
        deadzone: Double = 10,
        diagonalRatio: Double = 0.38
    ) -> (up: Bool, down: Bool, left: Bool, right: Bool) {
        guard dx.isFinite, dy.isFinite, deadzone.isFinite, diagonalRatio.isFinite else {
            return (false, false, false, false)
        }
        let mag = hypot(dx, dy)
        if !mag.isFinite || mag < deadzone {
            return (false, false, false, false)
        }
        let ax = abs(dx)
        let ay = abs(dy)
        let up = dy < 0 && ay >= ax * diagonalRatio
        let down = dy > 0 && ay >= ax * diagonalRatio
        let left = dx < 0 && ax >= ay * diagonalRatio
        let right = dx > 0 && ax >= ay * diagonalRatio
        return (up, down, left, right)
    }

    /// Analog stick sample. View space (Y down) → stick space (Y up).
    /// Clamped to a unit circle, then scaled to `maxMagnitude` (N64 digital scaffold used ±80).
    public static func analog(
        dx: Double,
        dy: Double,
        radius: Double,
        maxMagnitude: Int8 = 80,
        deadzone: Double = 0.12
    ) -> (x: Int8, y: Int8) {
        guard dx.isFinite, dy.isFinite, radius.isFinite, radius > 0,
              deadzone.isFinite, deadzone >= 0
        else { return (0, 0) }
        var nx = dx / radius
        var ny = -dy / radius
        let mag = hypot(nx, ny)
        if !mag.isFinite || mag < deadzone {
            return (0, 0)
        }
        if mag > 1 {
            nx /= mag
            ny /= mag
        }
        let scale = Double(maxMagnitude)
        return (
            Int8(clamping: Int((nx * scale).rounded())),
            Int8(clamping: Int((ny * scale).rounded()))
        )
    }

    /// A round stick position (inside the unit circle) as the square range a PSP nub reports:
    /// the larger axis carries the full push, so a full diagonal is (1, 1), not (0.71, 0.71).
    /// Games that read speed from the larger axis otherwise walk on every diagonal. Same
    /// conversion as PPSSPP's own frontends for circular sticks (`ConvertAnalogStick`).
    public static func circleToSquare(x: Double, y: Double) -> (x: Double, y: Double) {
        guard x.isFinite, y.isFinite else { return (0, 0) }
        let largest = max(abs(x), abs(y))
        guard largest > 0 else { return (0, 0) }
        let push = min(hypot(x, y), 1)
        let scale = push / largest
        return (min(max(x * scale, -1), 1), min(max(y * scale, -1), 1))
    }

    /// Analog stick as −1…1 per axis (Y up-positive), clamped to the unit circle.
    /// The deadzone is rescaled away so small deflections still start from zero smoothly.
    public static func analogUnit(
        dx: Double,
        dy: Double,
        radius: Double,
        deadzone: Double = 0.1
    ) -> (x: Double, y: Double) {
        guard dx.isFinite, dy.isFinite, radius.isFinite, radius > 0,
              deadzone.isFinite, deadzone >= 0, deadzone < 1
        else { return (0, 0) }
        let nx = dx / radius
        let ny = -dy / radius
        let mag = hypot(nx, ny)
        guard mag.isFinite, mag > deadzone else { return (0, 0) }
        let clamped = min(mag, 1)
        let scaled = (clamped - deadzone) / (1 - deadzone)
        return (nx / mag * scaled, ny / mag * scaled)
    }

    /// Map a point inside a view to NDS bottom-screen pixels (256×192).
    public static func ndsTouch(
        x: Double,
        y: Double,
        width: Double,
        height: Double
    ) -> (x: UInt16, y: UInt16) {
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite,
              width > 0, height > 0
        else { return (0, 0) }
        let nx = min(1, max(0, x / width))
        let ny = min(1, max(0, y / height))
        return (UInt16((nx * 255).rounded(.down)), UInt16((ny * 191).rounded(.down)))
    }
}

/// On-screen analog stick that measures from where the thumb *landed*, not from the
/// centre of the graphic. A thumb that lands off-centre therefore starts at zero, and
/// small movements give small deflections (true analog). If the thumb overshoots the
/// travel radius, the origin is dragged along behind it, so reversing direction takes
/// one radius of movement instead of crossing the whole well.
public struct TouchStick: Sendable, Equatable {
    public let originX: Double
    public let originY: Double
    /// Thumb travel for full deflection, in points.
    public let radius: Double
    /// Fraction of `radius` that reads as zero (thumb wobble).
    public let deadzone: Double

    public init(originX: Double, originY: Double, radius: Double, deadzone: Double = 0.08) {
        self.originX = originX
        self.originY = originY
        self.radius = max(1, radius)
        self.deadzone = min(max(deadzone, 0), 0.9)
    }

    /// Feed the current touch point (view space, Y down). Returns −1…1, Y up-positive.
    /// The centre stays where the thumb landed: past the rim the stick holds full tilt toward
    /// the thumb, and it only eases back once the thumb is back over the stick's travel.
    public mutating func update(x: Double, y: Double) -> (x: Double, y: Double) {
        PadHitTesting.analogUnit(dx: x - originX, dy: y - originY, radius: radius, deadzone: deadzone)
    }
}

