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

/// Which screen or modal layer currently owns controller navigation.
enum ControllerNavContext: Equatable, Hashable {
    case library
    case pauseMenu
    case playStatus
    case modal
    case alert
}

/// Stacking priority for controller navigation scopes. Higher priority wins; within the same
/// priority, the most recently pushed scope wins (for example a pushed screen in a sheet).
enum ControllerNavScopePriority: Int, Comparable {
    case library = 10
    case search = 20
    /// Active gameplay (`PlayView`): suppresses lower scopes (`context == nil`).
    case game = 25
    /// Overlays inside `PlayView` (pause menu, loading/failed status).
    case playOverlay = 30
    /// Presented sheets (`Settings`, `SaveImportSheet`) and their pushed sub-screens.
    case sheet = 40
    /// Popovers (`LibraryImportList`) and in-app controller action menus.
    case popover = 50
    /// System UI RetroPlay cannot drive (Files document picker): suppresses lower scopes (`context == nil`).
    case systemModal = 60
    /// Controller alert card driven by `ControllerAlertCoordinator`.
    case alert = 70

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Drives the app's screens from a game controller (and hardware keyboard while in-game overlays
/// are active). It polls the current controller (60 times a second, only while one is connected)
/// instead of installing handlers, so the in-game input (`GameControllerInput`) keeps its own.
/// Active scopes form a priority stack so alerts, sheets, popovers, system pickers, and gameplay
/// never leak input to screens underneath.
@MainActor
@Observable
final class ControllerNavigator {
    struct Event: Equatable {
        let command: ControllerNavCommand
        let context: ControllerNavContext
        let scopeID: UUID
        let id: Int
    }

    private struct ScopeEntry: Equatable {
        let id: UUID
        let priority: ControllerNavScopePriority
        let context: ControllerNavContext?
        let order: Int
    }

    /// The newest move; screens react to it with `onChange`.
    private(set) var event: Event?
    /// A controller is connected: screens show where the cursor is.
    private(set) var isConnected = false
    #if DEBUG
    /// Lets Simulator UI tests exercise the touch-only / no-controller path even though the iOS
    /// Simulator exposes a built-in keyboard gamepad in `GCController.controllers()`.
    var suppressHardwareControllersForTesting = UserDefaults.standard.bool(forKey: "RetroPlayTestNoController") {
        didSet { refreshConnection() }
    }
    #endif

    private var scopes: [ScopeEntry] = []
    @ObservationIgnored private var nextScopeOrder = 0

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

    private var topScope: ScopeEntry? {
        scopes.max { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return lhs.order < rhs.order
        }
    }

    /// The active navigation context, or `nil` when gameplay or a system picker owns input.
    var context: ControllerNavContext? { topScope?.context }

    /// The active scope's token, or `nil` when input is suppressed.
    var activeScopeID: UUID? {
        guard let top = topScope, top.context != nil else { return nil }
        return top.id
    }

    /// Registers, updates, or removes a scope in the priority stack. Pass `context: nil` to
    /// suppress lower scopes (for example during active gameplay or a system picker).
    func setScope(
        id: UUID,
        priority: ControllerNavScopePriority,
        context: ControllerNavContext?,
        active: Bool
    ) {
        let previousTopID = topScope?.id
        let previousContext = topScope?.context
        if active {
            if let index = scopes.firstIndex(where: { $0.id == id }) {
                let existing = scopes[index]
                if existing.priority != priority || existing.context != context {
                    scopes[index] = ScopeEntry(
                        id: id,
                        priority: priority,
                        context: context,
                        order: existing.order
                    )
                }
            } else {
                nextScopeOrder += 1
                scopes.append(ScopeEntry(
                    id: id,
                    priority: priority,
                    context: context,
                    order: nextScopeOrder
                ))
            }
        } else {
            scopes.removeAll { $0.id == id }
        }
        if topScope?.id != previousTopID || topScope?.context != previousContext {
            clearHeldKeys()
            nextRepeat = .infinity
        }
    }

    func removeScope(id: UUID) {
        setScope(id: id, priority: .library, context: nil, active: false)
    }

    private var keyboardNavTarget: ScopeEntry? {
        guard let top = topScope, let ctx = top.context else { return nil }
        switch ctx {
        case .pauseMenu, .alert, .playStatus: return top
        default: return nil
        }
    }

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshConnection() }
            })
        }
        refreshConnection()
    }

    /// A pad came or went (or the app started with one connected): poll only while there's one
    /// (or while a keyboard direction key is held for repeat).
    private func refreshConnection() {
        #if DEBUG
        if suppressHardwareControllersForTesting {
            isConnected = false
            pressed = []
            heldDirection = nil
            stopTimerIfIdle()
            return
        }
        #endif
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

    /// Handles a hardware-keyboard key edge from `GameControllerInput` while an in-game overlay
    /// (pause menu, alert, or play status) is the active navigation scope. Returns `true` when the
    /// key was handled as menu navigation.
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
            return keyboardNavTarget != nil
        }

        guard let target = keyboardNavTarget, let targetContext = target.context else { return false }
        guard heldKeys.insert(key).inserted else { return true }

        if let direction {
            heldKeyDirections.removeAll { $0 == key }
            heldKeyDirections.append(key)
            heldKeyDirection = direction
            send(direction, context: targetContext, scopeID: target.id)
            nextKeyRepeat = now + Self.repeatDelay
            ensureTimer()
        } else {
            send(.confirm, context: targetContext, scopeID: target.id)
        }
        return true
    }

    private func poll() {
        poll(now: Date.timeIntervalSinceReferenceDate)
    }

    func poll(now: TimeInterval) {
        if let target = keyboardNavTarget, let targetContext = target.context,
           let keyDir = heldKeyDirection, now >= nextKeyRepeat {
            send(keyDir, context: targetContext, scopeID: target.id)
            nextKeyRepeat = now + Self.repeatInterval
        } else if keyboardNavTarget == nil, heldKeyDirection != nil {
            clearHeldKeys()
        }

        #if DEBUG
        let pads: [GCExtendedGamepad] = suppressHardwareControllersForTesting
            ? []
            : GCController.controllers().compactMap(\.extendedGamepad)
        #else
        let pads = GCController.controllers().compactMap(\.extendedGamepad)
        #endif
        guard !pads.isEmpty else {
            pressed = []
            heldDirection = nil
            return
        }
        let buttons = currentButtons(pads)
        let dir = direction(pads)
        guard let target = topScope, let context = target.context else {
            // Remember what's held, so a button still down when a menu opens doesn't fire.
            pressed = buttons
            heldDirection = dir
            nextRepeat = .infinity
            return
        }

        for button in buttons.subtracting(pressed) {
            switch button {
            case .a: send(.confirm, context: context, scopeID: target.id)
            case .b: send(.back, context: context, scopeID: target.id)
            case .l1: send(.previousPage, context: context, scopeID: target.id)
            case .r1: send(.nextPage, context: context, scopeID: target.id)
            }
        }
        pressed = buttons

        if dir != heldDirection {
            heldDirection = dir
            if let dir {
                send(dir, context: context, scopeID: target.id)
                nextRepeat = now + Self.repeatDelay
            }
        } else if let dir, now >= nextRepeat {
            send(dir, context: context, scopeID: target.id)
            nextRepeat = now + Self.repeatInterval
        }
    }

    private func currentButtons(_ pads: [GCExtendedGamepad]) -> Set<Button> {
        var buttons: Set<Button> = []
        for pad in pads {
            if pad.buttonA.isPressed { buttons.insert(.a) }
            if pad.buttonB.isPressed { buttons.insert(.b) }
            if pad.leftShoulder.isPressed { buttons.insert(.l1) }
            if pad.rightShoulder.isPressed { buttons.insert(.r1) }
        }
        return buttons
    }

    private func direction(_ pads: [GCExtendedGamepad]) -> ControllerNavCommand? {
        if let current = GCController.current?.extendedGamepad, let dir = direction(current) {
            return dir
        }
        for pad in pads {
            if let dir = direction(pad) { return dir }
        }
        return nil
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

    private func send(_ command: ControllerNavCommand, context: ControllerNavContext, scopeID: UUID) {
        nextID += 1
        event = Event(command: command, context: context, scopeID: scopeID, id: nextID)
    }
}

private struct ControllerScopeModifier: ViewModifier {
    @Environment(ControllerNavigator.self) private var navigator
    let explicitID: UUID?
    let priority: ControllerNavScopePriority
    let context: ControllerNavContext?
    let active: Bool
    @State private var generatedID = UUID()

    private var scopeID: UUID { explicitID ?? generatedID }

    func body(content: Content) -> some View {
        content
            .onAppear {
                if active {
                    navigator.setScope(id: scopeID, priority: priority, context: context, active: true)
                }
            }
            .onChange(of: active) { _, now in
                navigator.setScope(id: scopeID, priority: priority, context: context, active: now)
            }
            .onChange(of: context) { _, now in
                if active {
                    navigator.setScope(id: scopeID, priority: priority, context: now, active: true)
                }
            }
            .onDisappear {
                navigator.removeScope(id: scopeID)
            }
    }
}

private struct ControllerDismissScopeModifier: ViewModifier {
    @Environment(ControllerNavigator.self) private var navigator
    let priority: ControllerNavScopePriority
    let active: Bool
    let onBack: () -> Void

    @State private var scopeID = UUID()

    func body(content: Content) -> some View {
        content
            .controllerScope(priority, context: .modal, active: active, id: scopeID)
            .onChange(of: navigator.event) { _, event in
                guard active, let event,
                      event.scopeID == scopeID,
                      event.command == .back else { return }
                onBack()
            }
    }
}

extension View {
    /// Registers a controller navigation scope while `active` is true and this view is mounted.
    /// Pass `context: nil` to suppress lower scopes (for example during gameplay or a system picker).
    func controllerScope(
        _ priority: ControllerNavScopePriority,
        context: ControllerNavContext?,
        active: Bool = true,
        id: UUID? = nil
    ) -> some View {
        modifier(ControllerScopeModifier(explicitID: id, priority: priority, context: context, active: active))
    }

    /// Blocks lower scopes while `active` is true and runs `onBack` when `B` is pressed, so a
    /// controller player can never be trapped on a dismissible modal, popover, or search overlay.
    func controllerDismissScope(
        _ priority: ControllerNavScopePriority,
        active: Bool,
        onBack: @escaping () -> Void
    ) -> some View {
        modifier(ControllerDismissScopeModifier(priority: priority, active: active, onBack: onBack))
    }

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
