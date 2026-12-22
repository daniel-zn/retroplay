// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest

private final class VirtualControllerAckBox {
    var received = false
}

private func virtualControllerAckCallback(
    _ center: CFNotificationCenter?,
    _ observer: UnsafeMutableRawPointer?,
    _ name: CFNotificationName?,
    _ object: UnsafeRawPointer?,
    _ userInfo: CFDictionary?
) {
    guard let observer else { return }
    Unmanaged<VirtualControllerAckBox>.fromOpaque(observer).takeUnretainedValue().received = true
}

/// Drives the app's `#if DEBUG` `GCVirtualController` harness (`-RetroPlayTestVirtualController YES`)
/// over Darwin notifications and reads its `vc.state` telemetry.
@MainActor
struct VirtualControllerTestDriver {
    let app: XCUIApplication

    private static let notificationPrefix = "com.danielzn.retroplay.vc."
    private static let ackNotification = "com.danielzn.retroplay.vc.ack"

    var stateElement: XCUIElement {
        app.descendants(matching: .any)["vc.state"].firstMatch
    }

    func stateValue() -> String {
        (stateElement.value as? String) ?? ""
    }

    func field(_ name: String, in raw: String? = nil) -> String? {
        let source = raw ?? stateValue()
        for part in source.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1)
            if pair.count == 2, pair[0] == name {
                return String(pair[1])
            }
        }
        return nil
    }

    func waitUntilConnected(timeout: TimeInterval = 20) -> Bool {
        guard stateElement.waitForExistence(timeout: timeout) else { return false }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let value = stateValue()
            if value.contains("connected=1"), value.contains("navConn=1") {
                return true
            }
            usleep(150_000)
        }
        return false
    }

    @discardableResult
    func waitForField(_ name: String, equals expected: String, timeout: TimeInterval = 6) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if field(name) == expected { return true }
            usleep(120_000)
        }
        return field(name) == expected
    }

    @discardableResult
    func disconnect(timeout: TimeInterval = 5) -> Bool {
        guard app.state == .runningForeground, stateElement.exists else { return false }
        _ = send("disconnect", timeout: timeout)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let value = stateValue()
            if value.contains("connected=0"), value.contains("navConn=0") {
                return true
            }
            usleep(120_000)
        }
        return false
    }

    @discardableResult
    func send(_ command: String, timeout: TimeInterval = 6) -> String {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let ackName = Self.ackNotification as CFString
        let box = VirtualControllerAckBox()
        let observer = Unmanaged.passUnretained(box).toOpaque()
        CFNotificationCenterAddObserver(
            center,
            observer,
            virtualControllerAckCallback,
            ackName,
            nil,
            .deliverImmediately
        )
        defer {
            withExtendedLifetime(box) {
                CFNotificationCenterRemoveObserver(center, observer, CFNotificationName(ackName), nil)
            }
        }

        CFNotificationCenterPostNotification(
            center,
            CFNotificationName((Self.notificationPrefix + command) as CFString),
            nil,
            nil,
            true
        )

        let deadline = Date().addingTimeInterval(timeout)
        while !box.received {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            CFRunLoopRunInMode(.defaultMode, min(remaining, 0.2), true)
        }
        return stateValue()
    }
}
