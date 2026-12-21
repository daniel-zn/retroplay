// SPDX-License-Identifier: GPL-3.0-or-later
import GameController
import Observation
import SwiftUI

/// A move through the app's own screens with a game controller.
enum ControllerNavCommand: Equatable {
    case up, down, left, right
    /// A (Cross on PlayStation pads).
    case confirm
    /// B (Circle).
    case back
    /// L1 / R1.
    case previousPage, nextPage
}

/// Which screen controller moves go to.
enum ControllerNavContext: Equatable {
    case library
    case pauseMenu
}

/// Drives the library and the pause menu from a game controller. It polls the current
/// controller (60 times a second, only while one is connected) instead of installing handlers,
/// so the in-game input (`GameControllerInput`) keeps its own. Nothing is sent while a game is
/// running with its menu closed.
@MainActor
@Observable
final class ControllerNavigator {
    struct Event: Equatable {
        let command: ControllerNavCommand
        let context: ControllerNavContext
        let id: Int
    }

    /// The newest move; screens react to it with `onChange`.
    private(set) var event: Event?
    /// A controller is connected: screens show where the cursor is.
    private(set) var isConnected = false

    /// The library is on screen with nothing over it.
    var libraryVisible = false
    /// A game is on screen (its own input owns the controller unless the menu is open).
    var playing = false
    var pauseMenuOpen = false {
        didSet {
            if !pauseMenuOpen {
                clearHeldKeys()
            }
        }
    }

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var nextID = 0
    @ObservationIgnored private var pressed: Set<Button> = []
    @ObservationIgnored private var heldDirection: ControllerNavCommand?
    @ObservationIgnored private var nextRepeat: TimeInterval = 0
    @ObservationIgnored private var heldKeys: Set<GCKeyCode> = []
    @ObservationIgnored private var heldKeyDirections: [GCKeyCode] = []
    @ObservationIgnored private var heldKeyDirection: ControllerNavCommand?
    @ObservationIgnored private var nextKeyRepeat: TimeInterval = .infinity
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private enum Button: Hashable { case a, b, l1, r1 }

    /// Hold a direction: one move, then repeats after this delay, every `repeatInterval`.
    private static let repeatDelay: TimeInterval = 0.35
    private static let repeatInterval: TimeInterval = 0.12

    var context: ControllerNavContext? {
        if pauseMenuOpen { return .pauseMenu }
        if playing { return nil }
        return libraryVisible ? .library : nil
    }

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshConnection() }
            })
        }
        observers.append(center.addObserver(forName: .GCKeyboardDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.clearHeldKeys() }
        })
        refreshConnection()
    }

    /// A pad came or went (or the app started with one connected): poll only while there's one
    /// (or while a keyboard direction key is held for repeat).
    private func refreshConnection() {
        isConnected = GCController.controllers().contains { $0.extendedGamepad != nil }
        if isConnected {
            ensureTimer()
        } else {
            pressed = []
            heldDirection = nil
            stopTimerIfIdle()
        }
    }

    private func ensureTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimerIfIdle() {
        guard !isConnected, heldKeyDirection == nil else { return }
        timer?.invalidate()
        timer = nil
    }

    /// Drops any held keyboard navigation state (for example on keyboard disconnect or input stop).
    func clearHeldKeys() {
        heldKeys = []
        heldKeyDirections = []
        heldKeyDirection = nil
        nextKeyRepeat = .infinity
        stopTimerIfIdle()
    }

    private static func keyDirection(_ key: GCKeyCode) -> ControllerNavCommand? {
        switch key {
        case .upArrow: return .up
        case .downArrow: return .down
        case .leftArrow: return .left
        case .rightArrow: return .right
        default: return nil
        }
    }

    /// Handles a hardware-keyboard key edge from `GameControllerInput` while the pause menu is
    /// the active navigation context. Returns `true` when the key was handled as menu navigation.
    @discardableResult
    func handleKey(
        _ key: GCKeyCode,
        pressed: Bool,
        now: TimeInterval = Date.timeIntervalSinceReferenceDate
    ) -> Bool {
        let direction = Self.keyDirection(key)
        let isConfirm = key == .returnOrEnter || key == .keypadEnter || key == .spacebar
        guard direction != nil || isConfirm else { return false }

        if !pressed {
            heldKeys.remove(key)
            if direction != nil {
                heldKeyDirections.removeAll { $0 == key }
                heldKeyDirection = heldKeyDirections.last.flatMap(Self.keyDirection)
                if heldKeyDirection == nil {
                    nextKeyRepeat = .infinity
                    stopTimerIfIdle()
                } else {
                    nextKeyRepeat = now + Self.repeatDelay
                }
            }
            return context == .pauseMenu
        }

        guard context == .pauseMenu else { return false }
        guard heldKeys.insert(key).inserted else { return true }

        if let direction {
            heldKeyDirections.removeAll { $0 == key }
            heldKeyDirections.append(key)
            heldKeyDirection = direction
            send(direction, .pauseMenu)
            nextKeyRepeat = now + Self.repeatDelay
            ensureTimer()
        } else {
            send(.confirm, .pauseMenu)
        }
        return true
    }

    private func poll() {
        poll(now: Date.timeIntervalSinceReferenceDate)
    }

    func poll(now: TimeInterval) {
        if context == .pauseMenu, let keyDir = heldKeyDirection, now >= nextKeyRepeat {
            send(keyDir, .pauseMenu)
            nextKeyRepeat = now + Self.repeatInterval
        } else if context != .pauseMenu, heldKeyDirection != nil {
            clearHeldKeys()
        }

        guard let pad = GCController.current?.extendedGamepad
                ?? GCController.controllers().lazy.compactMap(\.extendedGamepad).first
        else {
            pressed = []
            heldDirection = nil
            return
        }
        guard let context else {
            // Remember what's held, so a button still down when the menu opens doesn't fire.
            pressed = currentButtons(pad)
            heldDirection = direction(pad)
            nextRepeat = .infinity
            return
        }

        let buttons = currentButtons(pad)
        for button in buttons.subtracting(pressed) {
            switch button {
            case .a: send(.confirm, context)
            case .b: send(.back, context)
            case .l1: send(.previousPage, context)
            case .r1: send(.nextPage, context)
            }
        }
        pressed = buttons

        let direction = direction(pad)
        if direction != heldDirection {
            heldDirection = direction
            if let direction {
                send(direction, context)
                nextRepeat = now + Self.repeatDelay
            }
        } else if let direction, now >= nextRepeat {
            send(direction, context)
            nextRepeat = now + Self.repeatInterval
        }
    }

    private func currentButtons(_ pad: GCExtendedGamepad) -> Set<Button> {
        var buttons: Set<Button> = []
        if pad.buttonA.isPressed { buttons.insert(.a) }
        if pad.buttonB.isPressed { buttons.insert(.b) }
        if pad.leftShoulder.isPressed { buttons.insert(.l1) }
        if pad.rightShoulder.isPressed { buttons.insert(.r1) }
        return buttons
    }

    /// D-pad first, else the left stick past half tilt; the stronger axis wins.
    private func direction(_ pad: GCExtendedGamepad) -> ControllerNavCommand? {
        let dpad = pad.dpad
        if dpad.up.isPressed { return .up }
        if dpad.down.isPressed { return .down }
        if dpad.left.isPressed { return .left }
        if dpad.right.isPressed { return .right }
        let x = pad.leftThumbstick.xAxis.value, y = pad.leftThumbstick.yAxis.value
        guard max(abs(x), abs(y)) > 0.5 else { return nil }
        if abs(x) > abs(y) { return x > 0 ? .right : .left }
        return y > 0 ? .up : .down
    }

    private func send(_ command: ControllerNavCommand, _ context: ControllerNavContext) {
        nextID += 1
        event = Event(command: command, context: context, id: nextID)
    }
}

extension View {
    /// The controller cursor: a ring around the focused control.
    func controllerFocusRing(_ focused: Bool, cornerRadius: CGFloat = 14) -> some View {
        controllerFocusRing(
            focused,
            in: RoundedRectangle(cornerRadius: cornerRadius + 4, style: .continuous)
        )
    }

    /// The controller cursor in a shape matching the focused control (for example `Capsule()` or `Circle()`).
    func controllerFocusRing<S: InsettableShape>(_ focused: Bool, in shape: S) -> some View {
        overlay {
            if focused {
                shape
                    .strokeBorder(RetroPlayTheme.accent, lineWidth: 3)
                    .padding(-5)
                    .allowsHitTesting(false)
            }
        }
    }
}
