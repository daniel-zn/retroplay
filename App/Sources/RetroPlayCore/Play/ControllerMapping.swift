// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Physical-controller buttons by *position* (Xbox/MFi naming: south = bottom face button).
/// Keyboard keys map onto the same roles, so one table per system covers both.
public struct PadRole: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let south     = PadRole(rawValue: 1 << 0)
    public static let east      = PadRole(rawValue: 1 << 1)
    public static let west      = PadRole(rawValue: 1 << 2)
    public static let north     = PadRole(rawValue: 1 << 3)
    public static let leftShoulder  = PadRole(rawValue: 1 << 4)
    public static let rightShoulder = PadRole(rawValue: 1 << 5)
    public static let leftTrigger   = PadRole(rawValue: 1 << 6)
    public static let rightTrigger  = PadRole(rawValue: 1 << 7)
    public static let start     = PadRole(rawValue: 1 << 8)
    public static let select    = PadRole(rawValue: 1 << 9)
    public static let up        = PadRole(rawValue: 1 << 10)
    public static let down      = PadRole(rawValue: 1 << 11)
    public static let left      = PadRole(rawValue: 1 << 12)
    public static let right     = PadRole(rawValue: 1 << 13)
}

/// Snapshot of a physical controller (or keyboard) in role terms.
public struct PhysicalPadState: Sendable, Equatable {
    public var roles: PadRole
    /// −1…1, Y up-positive.
    public var leftStickX: Float
    public var leftStickY: Float
    public var rightStickX: Float
    public var rightStickY: Float

    public init(
        roles: PadRole = [],
        leftStickX: Float = 0,
        leftStickY: Float = 0,
        rightStickX: Float = 0,
        rightStickY: Float = 0
    ) {
        self.roles = roles
        self.leftStickX = leftStickX
        self.leftStickY = leftStickY
        self.rightStickX = rightStickX
        self.rightStickY = rightStickY
    }

    public static let neutral = PhysicalPadState()
}

/// Maps a physical pad onto a system. Face buttons follow the console's *positions*
/// (e.g. GBA A is the right-hand button, so it sits on `east`).
public enum ControllerMapping {
    /// Stick deflection that counts as a digital press (stick-as-D-pad, N64 C buttons).
    public static let digitalThreshold: Float = 0.5

    public static func map(_ pad: PhysicalPadState, for system: SystemID) -> (buttons: UInt32, analogX: Float, analogY: Float) {
        let r = pad.roles
        let d = r.union(directions(x: pad.leftStickX, y: pad.leftStickY))
        switch system {
        case .gba:
            let b = pack(GBAInput.self,
                (r, [(.east, .a), (.south, .b), (.leftShoulder, .l), (.leftTrigger, .l), (.rightShoulder, .r), (.rightTrigger, .r), (.start, .start), (.select, .select)]),
                (d, [(.up, .up), (.down, .down), (.left, .left), (.right, .right)]))
            return (UInt32(b.rawValue), 0, 0)
        case .nds:
            let b = pack(NDSInput.self,
                (r, [(.east, .a), (.south, .b), (.north, .x), (.west, .y), (.leftShoulder, .l), (.leftTrigger, .l), (.rightShoulder, .r), (.rightTrigger, .r), (.start, .start), (.select, .select)]),
                (d, [(.up, .up), (.down, .down), (.left, .left), (.right, .right)]))
            return (b.rawValue, 0, 0)
        case .psp:
            let b = pack(PSPInput.self,
                (r, [(.south, .cross), (.east, .circle), (.west, .square), (.north, .triangle), (.leftShoulder, .l), (.leftTrigger, .l), (.rightShoulder, .r), (.rightTrigger, .r), (.start, .start), (.select, .select), (.up, .up), (.down, .down), (.left, .left), (.right, .right)]))
            return (b.rawValue, pad.leftStickX, pad.leftStickY)
        case .n64:
            // Spare face buttons reach the two most-used C buttons; right stick maps to all four.
            let c = directions(x: pad.rightStickX, y: pad.rightStickY)
            let b = pack(N64Input.self,
                (r, [(.south, .a), (.west, .b), (.east, .cDown), (.north, .cLeft), (.leftTrigger, .z), (.leftShoulder, .l), (.rightShoulder, .r), (.rightTrigger, .r), (.start, .start), (.up, .dpadUp), (.down, .dpadDown), (.left, .dpadLeft), (.right, .dpadRight)]),
                (c, [(.up, .cUp), (.down, .cDown), (.left, .cLeft), (.right, .cRight)]))
            return (b.rawValue, pad.leftStickX, pad.leftStickY)
        case .nes, .snes, .genesis, .atari7800, .ps1:
            let b = retroPadFace(r, for: system).union(pack(RetroPadInput.self,
                (r, [(.start, .start), (.select, .select)]),
                (d, [(.up, .up), (.down, .down), (.left, .left), (.right, .right)])))
            return (b.rawValue, 0, 0)
        }
    }

    private static func pack<T: OptionSet>(_ type: T.Type = T.self, _ sets: (PadRole, [(PadRole, T)])...) -> T {
        sets.reduce(into: T()) { acc, set in
            for (role, bit) in set.1 where set.0.contains(role) { acc.formUnion(bit) }
        }
    }

    /// Face and shoulder buttons for the libretro systems, by position on the pad.
    static func retroPadFace(_ r: PadRole, for system: SystemID) -> RetroPadInput {
        typealias R = RetroPadInput
        switch system {
        case .nes:
            return pack(R.self, (r, [(.east, R.NES.a), (.south, R.NES.b), (.north, R.NES.a), (.west, R.NES.b)]))
        case .snes:
            return pack(R.self, (r, [(.east, R.SNES.a), (.south, R.SNES.b), (.north, R.SNES.x), (.west, R.SNES.y), (.leftShoulder, .l), (.leftTrigger, .l), (.rightShoulder, .r), (.rightTrigger, .r)]))
        case .genesis:
            // A B C along the bottom row as on the pad; X Y Z on the shoulders and top button.
            return pack(R.self, (r, [(.west, R.Genesis.a), (.south, R.Genesis.b), (.east, R.Genesis.c), (.leftShoulder, R.Genesis.x), (.north, R.Genesis.y), (.rightShoulder, R.Genesis.z)]))
        case .atari7800:
            return pack(R.self, (r, [(.south, R.Atari7800.button1), (.east, R.Atari7800.button2), (.west, R.Atari7800.button1), (.north, R.Atari7800.button2)]))
        case .ps1:
            return pack(R.self, (r, [(.south, R.PS1.cross), (.east, R.PS1.circle), (.west, R.PS1.square), (.north, R.PS1.triangle), (.leftShoulder, R.PS1.l1), (.rightShoulder, R.PS1.r1), (.leftTrigger, R.PS1.l2), (.rightTrigger, R.PS1.r2)]))
        case .gba, .n64, .nds, .psp:
            return []
        }
    }

    /// Stick → digital directions (8-way, threshold on each axis).
    public static func directions(x: Float, y: Float) -> PadRole {
        var d: PadRole = []
        if y > digitalThreshold { d.insert(.up) }
        if y < -digitalThreshold { d.insert(.down) }
        if x < -digitalThreshold { d.insert(.left) }
        if x > digitalThreshold { d.insert(.right) }
        return d
    }
}
