// SPDX-License-Identifier: GPL-3.0-or-later
#if DEBUG
import Foundation
import GameController
import Observation
import SwiftUI
import UIKit

/// Debug-only virtual game controller driver for UI tests (`-RetroPlayTestVirtualController YES`).
/// Connects a hidden `GCVirtualController` so inputs pass through the real `GCController` stack.
@MainActor
@Observable
final class VirtualControllerHarness {
    static let shared = VirtualControllerHarness()

    private(set) var connected = false
    private(set) var disconnectedForTest = false
    private(set) var seq = 0
    private(set) var lastCommand = ""
    private(set) var connectError = ""

    @ObservationIgnored private var controller: GCVirtualController?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var commandQueue: [String] = []
    @ObservationIgnored private var processing = false

    nonisolated static let notificationPrefix = "com.danielzn.retroplay.vc."
    nonisolated static let ackNotification = "com.danielzn.retroplay.vc.ack"
    private static let pressDuration: Duration = .milliseconds(180)

    private static let directions: [String: (element: String, point: CGPoint)] = [
        "up": (GCInputDirectionPad, CGPoint(x: 0, y: 1)),
        "down": (GCInputDirectionPad, CGPoint(x: 0, y: -1)),
        "left": (GCInputDirectionPad, CGPoint(x: -1, y: 0)),
        "right": (GCInputDirectionPad, CGPoint(x: 1, y: 0)),
        "stickUp": (GCInputLeftThumbstick, CGPoint(x: 0, y: 1)),
        "stickDown": (GCInputLeftThumbstick, CGPoint(x: 0, y: -1)),
        "stickLeft": (GCInputLeftThumbstick, CGPoint(x: -1, y: 0)),
        "stickRight": (GCInputLeftThumbstick, CGPoint(x: 1, y: 0)),
    ]

    private static let buttons: [String: String] = [
        "a": GCInputButtonA, "b": GCInputButtonB, "x": GCInputButtonX, "y": GCInputButtonY,
        "l1": GCInputLeftShoulder, "r1": GCInputRightShoulder,
        "l2": GCInputLeftTrigger, "r2": GCInputRightTrigger,
    ]

    static let commands = Array(directions.keys) + Array(buttons.keys) + ["refresh", "disconnect"]

    private init() {}

    func startIfRequested() {
        guard !started, UserDefaults.standard.bool(forKey: "RetroPlayTestVirtualController") else { return }
        started = true
        registerNotifications()
        NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.controller?.disconnect()
                self?.controller = nil
                self?.connected = false
            }
        }
        Task { await connect() }
    }

    private func connect() async {
        let config = GCVirtualController.Configuration()
        config.elements = [
            GCInputDirectionPad,
            GCInputLeftThumbstick,
            GCInputRightThumbstick,
            GCInputButtonA,
            GCInputButtonB,
            GCInputButtonX,
            GCInputButtonY,
            GCInputLeftShoulder,
            GCInputRightShoulder,
            GCInputLeftTrigger,
            GCInputRightTrigger,
        ]
        config.isHidden = true
        let vc = GCVirtualController(configuration: config)
        self.controller = vc
        do {
            try await vc.connect()
            connected = vc.controller?.extendedGamepad != nil
        } catch {
            connectError = error.localizedDescription
        }
    }

    private func registerNotifications() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        for cmd in Self.commands {
            CFNotificationCenterAddObserver(
                center,
                nil,
                virtualControllerDarwinCallback,
                (Self.notificationPrefix + cmd) as CFString,
                nil,
                .deliverImmediately
            )
        }
    }

    fileprivate func enqueue(_ command: String) {
        commandQueue.append(command)
        guard !processing else { return }
        processing = true
        Task { await drainQueue() }
    }

    private func drainQueue() async {
        while !commandQueue.isEmpty {
            await perform(commandQueue.removeFirst())
        }
        processing = false
    }

    private func perform(_ cmd: String) async {
        lastCommand = cmd
        guard let vc = controller else {
            seq += 1
            postAck()
            return
        }
        if let dir = Self.directions[cmd] {
            await pressDirection(vc, dir.element, dir.point)
        } else if let button = Self.buttons[cmd] {
            await pressButton(vc, button)
        } else if cmd == "disconnect" {
            vc.disconnect()
            controller = nil
            connected = false
            disconnectedForTest = true
        }
        try? await Task.sleep(for: .milliseconds(120))
        seq += 1
        postAck()
    }

    private func postAck() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(Self.ackNotification as CFString),
            nil,
            nil,
            true
        )
    }

    private func pressDirection(_ vc: GCVirtualController, _ element: String, _ point: CGPoint) async {
        vc.setPosition(point, forDirectionPadElement: element)
        try? await Task.sleep(for: Self.pressDuration)
        vc.setPosition(.zero, forDirectionPadElement: element)
    }

    private func pressButton(_ vc: GCVirtualController, _ element: String) async {
        vc.setValue(1.0, forButtonElement: element)
        try? await Task.sleep(for: Self.pressDuration)
        vc.setValue(0.0, forButtonElement: element)
    }
}

private func virtualControllerDarwinCallback(
    _ center: CFNotificationCenter?,
    _ observer: UnsafeMutableRawPointer?,
    _ name: CFNotificationName?,
    _ object: UnsafeRawPointer?,
    _ userInfo: CFDictionary?
) {
    guard let raw = name?.rawValue as String?,
          raw.hasPrefix(VirtualControllerHarness.notificationPrefix) else { return }
    let cmd = String(raw.dropFirst(VirtualControllerHarness.notificationPrefix.count))
    Task { @MainActor in
        VirtualControllerHarness.shared.enqueue(cmd)
    }
}

/// Exposes virtual controller connection and scope state to UI tests as `vc.state`.
struct VirtualControllerProbeOverlay: View {
    @Environment(ControllerNavigator.self) private var navigator
    private let harness = VirtualControllerHarness.shared

    var body: some View {
        let contextName: String = switch navigator.context {
        case .library: "library"
        case .pauseMenu: "pauseMenu"
        case .playStatus: "playStatus"
        case .modal: "modal"
        case .alert: "alert"
        case nil: "none"
        }
        let value = "connected=\(harness.connected ? 1 : 0);navConn=\(navigator.isConnected ? 1 : 0);ctx=\(contextName);seq=\(harness.seq);cmd=\(harness.lastCommand);err=\(harness.connectError)"
        Text(verbatim: "VC")
            .font(.system(size: 1))
            .opacity(0.02)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityIdentifier("vc.state")
            .accessibilityValue(value)
            .task { harness.startIfRequested() }
            .onChange(of: harness.disconnectedForTest) { _, disconnected in
                navigator.suppressHardwareControllersForTesting = disconnected
            }
    }
}
#endif
