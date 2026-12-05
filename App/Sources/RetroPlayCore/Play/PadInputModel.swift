// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// What the multi-touch surface is holding right now.
public struct PadTouchOutput: Equatable, Sendable {
    public var buttons: UInt32 = 0
    /// −1…1, Y up-positive.
    public var stickX: Float = 0
    public var stickY: Float = 0
    public var touchX: UInt16 = 0
    public var touchY: UInt16 = 0
    public var touching = false

    public static let idle = PadTouchOutput()

    public init(
        buttons: UInt32 = 0,
        stickX: Float = 0,
        stickY: Float = 0,
        touchX: UInt16 = 0,
        touchY: UInt16 = 0,
        touching: Bool = false
    ) {
        self.buttons = buttons
        self.stickX = stickX
        self.stickY = stickY
        self.touchX = touchX
        self.touchY = touchY
        self.touching = touching
    }
}

/// Merges on-screen touch, physical controllers and keyboard into one
/// `EmulatorInputState` for the core, and exposes held state for the pad visuals.
///
/// Pad visuals observe only `buttons`, `stick` and `releaseCount`, each set only when it
/// changes: a button press re-renders the buttons, not the whole Play screen, and a stick or
/// DS-screen move doesn't re-render the buttons.
@MainActor
@Observable
public final class PadInputModel {
    public let system: SystemID

    @ObservationIgnored private var touch = PadTouchOutput.idle
    @ObservationIgnored private var physical = PhysicalPadState.neutral
    /// Union of every source, for button highlights.
    public private(set) var buttons: UInt32 = 0
    /// Stick position for the on-screen nub (touch wins while a finger is on it).
    public private(set) var stick = SIMD2<Float>.zero
    /// Bumped by `releaseAll()` so the touch surface can re-apply fingers still held.
    public private(set) var releaseCount = 0

    /// Called with the merged state whenever anything changes.
    @ObservationIgnored public var onChange: ((EmulatorInputState) -> Void)?
    @ObservationIgnored private var lastSent = EmulatorInputState.neutral

    public init(system: SystemID) {
        self.system = system
    }

    private var physicalMapped: (buttons: UInt32, analogX: Float, analogY: Float) {
        ControllerMapping.map(physical, for: system)
    }

    public func isHeld(_ bits: UInt32) -> Bool {
        bits != 0 && buttons & bits == bits
    }

    public var state: EmulatorInputState {
        let mapped = physicalMapped
        let useTouchStick = touch.stickX != 0 || touch.stickY != 0
        return EmulatorInputState(
            buttons: touch.buttons | mapped.buttons,
            analogX: useTouchStick ? touch.stickX : mapped.analogX,
            analogY: useTouchStick ? touch.stickY : mapped.analogY,
            touchX: touch.touchX,
            touchY: touch.touchY,
            touching: touch.touching
        )
    }

    public func applyTouch(_ output: PadTouchOutput) {
        guard output != touch else { return }
        touch = output
        publish()
    }

    public func applyPhysical(_ pad: PhysicalPadState) {
        guard pad != physical else { return }
        physical = pad
        publish()
    }

    /// Drop everything (menu opened, app backgrounded) so nothing stays stuck down.
    public func releaseAll() {
        touch = .idle
        physical = .neutral
        releaseCount &+= 1
        publish()
    }

    /// Hold `bits` for `duration` (accessibility / smoke tests).
    public func pulse(_ bits: UInt32, duration: Duration = .milliseconds(150)) {
        var down = touch
        down.buttons |= bits
        applyTouch(down)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard let self else { return }
            var up = self.touch
            up.buttons &= ~bits
            self.applyTouch(up)
        }
    }

    private func publish() {
        let next = state
        if next.buttons != buttons { buttons = next.buttons }
        let nub = SIMD2(next.analogX, next.analogY)
        if nub != stick { stick = nub }
        guard next != lastSent else { return }
        lastSent = next
        onChange?(next)
    }
}
