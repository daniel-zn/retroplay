// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import GameController
import Observation
import RetroPlayCore

/// Feeds MFi / Xbox / PlayStation / Switch controllers and hardware keyboards into a
/// `PadInputModel`. Buttons are mapped by position (see `ControllerMapping`).
///
/// Keyboard: arrows = D-pad · Z/X/A/S = south/east/west/north face ·
/// Q/W = L/R · E/R = L2/R2 (N64 Z) · Return = Start · Right Shift / Delete = Select ·
/// I/J/K/L = right stick (N64 C buttons) · Esc = menu.
@MainActor
@Observable
final class GameControllerInput {
    private(set) var controllerName: String?
    var hasController: Bool { controllerName != nil }

    @ObservationIgnored var onState: ((PhysicalPadState) -> Void)?
    @ObservationIgnored var onMenu: (() -> Void)?
    /// Routes menu-navigation keys (arrows, Return, Space) to `ControllerNavigator` while the
    /// pause menu is active. Returning `true` on key-down consumes the press so it doesn't also
    /// enter the in-game keyboard state.
    @ObservationIgnored var onMenuKey: ((GCKeyCode, Bool) -> Bool)?
    /// Fired when keyboard state is cleared (disconnect, rebind, or `stop()`) so the menu
    /// navigator drops any held-key repeat state whose key-up event will never arrive.
    @ObservationIgnored var onKeyboardReset: (() -> Void)?

    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var gamepadState = PhysicalPadState.neutral
    @ObservationIgnored private var keyboardState = PhysicalPadState.neutral
    @ObservationIgnored private var keyboardRoleKeys: Set<GCKeyCode> = []
    @ObservationIgnored private var keyboardRight: Set<GCKeyCode> = []
    /// Home was down on the previous gamepad event; the menu fires on the press edge only.
    @ObservationIgnored private var homeHeld = false

    init() {}

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect, .GCControllerDidBecomeCurrent] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshControllers() }
            })
        }
        for name in [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshKeyboard() }
            })
        }
        GCController.shouldMonitorBackgroundEvents = false
        refreshControllers()
        refreshKeyboard()
    }

    func stop() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        for controller in GCController.controllers() {
            controller.extendedGamepad?.valueChangedHandler = nil
            controller.microGamepad?.valueChangedHandler = nil
        }
        GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = nil
        homeHeld = false
        keyboardRoleKeys = []
        keyboardRight = []
        gamepadState = .neutral
        keyboardState = .neutral
        onKeyboardReset?()
        publish()
    }

    // MARK: Controllers

    private func refreshControllers() {
        let pads = GCController.controllers().filter { $0.extendedGamepad != nil }
        let current = GCController.current.flatMap { $0.extendedGamepad != nil ? $0 : nil } ?? pads.first
        controllerName = current.map { $0.vendorName ?? "Controller" }
        for pad in pads {
            pad.extendedGamepad?.valueChangedHandler = nil
        }
        guard let current, let gamepad = current.extendedGamepad else {
            // The game carries on: the touch controls fade back in for the player.
            gamepadState = .neutral
            homeHeld = false
            publish()
            return
        }
        // valueChangedHandler fires for every stick and trigger change, so a held Home
        // would toggle the menu many times; only released -> pressed opens it.
        // Home is RetroPlay's pause button; without this iOS keeps it for its own overlay.
        current.handlerQueue = .main
        gamepad.buttonHome?.preferredSystemGestureState = .alwaysReceive
        homeHeld = gamepad.buttonHome?.isPressed ?? false
        gamepad.valueChangedHandler = { [weak self] gamepad, _ in
            let snapshot = Self.read(gamepad)
            let home = gamepad.buttonHome?.isPressed ?? false
            MainActor.assumeIsolated {
                guard let self else { return }
                let pressedNow = home && !self.homeHeld
                self.homeHeld = home
                self.gamepadState = snapshot
                self.publish()
                if pressedNow { self.onMenu?() }
            }
        }
        gamepadState = Self.read(gamepad)
        publish()
    }

    private nonisolated static func read(_ g: GCExtendedGamepad) -> PhysicalPadState {
        var roles: PadRole = []
        if g.buttonA.isPressed { roles.insert(.south) }
        if g.buttonB.isPressed { roles.insert(.east) }
        if g.buttonX.isPressed { roles.insert(.west) }
        if g.buttonY.isPressed { roles.insert(.north) }
        if g.leftShoulder.isPressed { roles.insert(.leftShoulder) }
        if g.rightShoulder.isPressed { roles.insert(.rightShoulder) }
        if g.leftTrigger.isPressed { roles.insert(.leftTrigger) }
        if g.rightTrigger.isPressed { roles.insert(.rightTrigger) }
        if g.buttonMenu.isPressed { roles.insert(.start) }
        if g.buttonOptions?.isPressed == true { roles.insert(.select) }
        if g.dpad.up.isPressed { roles.insert(.up) }
        if g.dpad.down.isPressed { roles.insert(.down) }
        if g.dpad.left.isPressed { roles.insert(.left) }
        if g.dpad.right.isPressed { roles.insert(.right) }
        return PhysicalPadState(
            roles: roles,
            leftStickX: g.leftThumbstick.xAxis.value,
            leftStickY: g.leftThumbstick.yAxis.value,
            rightStickX: g.rightThumbstick.xAxis.value,
            rightStickY: g.rightThumbstick.yAxis.value
        )
    }

    // MARK: Keyboard

    private func refreshKeyboard() {
        keyboardRoleKeys = []
        keyboardRight = []
        keyboardState = .neutral
        onKeyboardReset?()
        guard let keyboard = GCKeyboard.coalesced, let input = keyboard.keyboardInput else {
            publish()
            return
        }
        keyboard.handlerQueue = .main
        input.keyChangedHandler = { [weak self] _, _, key, pressed in
            MainActor.assumeIsolated {
                self?.handleKey(key, pressed: pressed)
            }
        }
        publish()
    }

    private static let keyRoles: [GCKeyCode: PadRole] = [
        .upArrow: .up, .downArrow: .down, .leftArrow: .left, .rightArrow: .right,
        .keyZ: .south, .keyX: .east, .keyA: .west, .keyS: .north,
        .keyQ: .leftShoulder, .keyW: .rightShoulder,
        .keyE: .leftTrigger, .keyR: .rightTrigger,
        .returnOrEnter: .start, .rightShift: .select, .deleteOrBackspace: .select,
    ]

    private static let rightStickKeys: Set<GCKeyCode> = [.keyI, .keyJ, .keyK, .keyL]

    func handleKey(_ key: GCKeyCode, pressed: Bool) {
        if key == .escape {
            if pressed { onMenu?() }
            return
        }
        let consumed = onMenuKey?(key, pressed) ?? false
        if pressed, consumed {
            return
        }
        if Self.keyRoles[key] != nil {
            if pressed {
                guard keyboardRoleKeys.insert(key).inserted else { return }
            } else {
                guard keyboardRoleKeys.remove(key) != nil else { return }
            }
        } else if Self.rightStickKeys.contains(key) {
            if pressed {
                guard keyboardRight.insert(key).inserted else { return }
            } else {
                guard keyboardRight.remove(key) != nil else { return }
            }
        } else {
            return
        }
        var roles: PadRole = []
        for held in keyboardRoleKeys {
            if let role = Self.keyRoles[held] { roles.insert(role) }
        }
        var state = PhysicalPadState(roles: roles)
        state.rightStickX = (keyboardRight.contains(.keyL) ? 1 : 0) - (keyboardRight.contains(.keyJ) ? 1 : 0)
        state.rightStickY = (keyboardRight.contains(.keyI) ? 1 : 0) - (keyboardRight.contains(.keyK) ? 1 : 0)
        // Arrows double as the analog stick on PSP/N64 so keyboard players can move.
        state.leftStickX = (roles.contains(.right) ? 1 : 0) - (roles.contains(.left) ? 1 : 0)
        state.leftStickY = (roles.contains(.up) ? 1 : 0) - (roles.contains(.down) ? 1 : 0)
        keyboardState = state
        publish()
    }

    /// Reads the live hardware pad (when connected) merged with the current keyboard state.
    /// Called when the pause menu closes so held buttons are masked even if a poll timer beat
    /// `valueChangedHandler`.
    func currentSnapshot() -> PhysicalPadState {
        let pads = GCController.controllers().filter { $0.extendedGamepad != nil }
        let current = GCController.current.flatMap { $0.extendedGamepad != nil ? $0 : nil } ?? pads.first
        let livePad = current?.extendedGamepad.map(Self.read) ?? gamepadState
        return Self.merge(gamepad: livePad, keyboard: keyboardState)
    }

    // MARK: Merge

    private static func merge(gamepad: PhysicalPadState, keyboard: PhysicalPadState) -> PhysicalPadState {
        var merged = gamepad
        merged.roles.formUnion(keyboard.roles)
        func pick(_ a: Float, _ b: Float) -> Float { abs(a) >= abs(b) ? a : b }
        merged.leftStickX = pick(gamepad.leftStickX, keyboard.leftStickX)
        merged.leftStickY = pick(gamepad.leftStickY, keyboard.leftStickY)
        merged.rightStickX = pick(gamepad.rightStickX, keyboard.rightStickX)
        merged.rightStickY = pick(gamepad.rightStickY, keyboard.rightStickY)
        return merged
    }

    private func publish() {
        onState?(Self.merge(gamepad: gamepadState, keyboard: keyboardState))
    }
}
