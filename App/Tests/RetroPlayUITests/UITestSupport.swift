// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

// How every RetroPlay UI test launches, finds, waits and takes screenshots, so a waiting bug
// is fixed in one place.

extension XCUIApplication {
    /// Launches with the test runner's DYLD_* paths cleared: they point at the build folder,
    /// where the emulator cores sit unsigned; the app's own signed copies are the ones to load.
    func launchRetroPlay() {
        launchEnvironment["DYLD_FRAMEWORK_PATH"] = ""
        launchEnvironment["DYLD_LIBRARY_PATH"] = ""
        // The iOS Simulator exposes a built-in MFi gamepad in GCController.controllers() even
        // when no controller is attached. Suppress it by default so touch/keyboard UI tests
        // exercise the touch-only path; controller tests opt in with -RetroPlayTestVirtualController.
        if !launchArguments.contains("-RetroPlayTestVirtualController")
            && !launchArguments.contains("-RetroPlayTestNoController") {
            launchArguments += ["-RetroPlayTestNoController", "YES"]
        }
        launch()
    }
}

extension XCUIElementQuery {
    /// The first element with this label, in any case (the app capitalises some labels).
    func labelled(_ label: String) -> XCUIElement {
        matching(NSPredicate(format: "label ==[c] %@", label)).firstMatch
    }
}

extension XCTestCase {
    /// A screenshot kept with the results. The screen, not the app: in landscape
    /// `app.screenshot()` comes out rotated twice.
    func attachScreen(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Waits until `format` (a predicate on the element, "isHittable == true") holds.
    /// Polls in a plain loop rather than `XCTNSPredicateExpectation`, which under load can
    /// spend 7–10 s capturing element debug descriptions on a false poll and burn the wait.
    func waitFor(_ format: String, _ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: format)
        return waitUntil(timeout: timeout) {
            element.exists && predicate.evaluate(with: element)
        }
    }

    /// Polls `condition` until it holds or `timeout` elapses.
    func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline { return false }
            usleep(150_000)
        }
        return true
    }

    /// Waits until `element` stops moving (a drag's scroll or an animation has settled): the
    /// same frame on two looks 0.1 s apart, or gone. False if it still moves after `timeout`.
    @MainActor
    @discardableResult
    func waitUntilStill(_ element: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var last = element.exists ? element.frame : .null
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
            let now = element.exists ? element.frame : .null
            if now == last { return true }
            last = now
        }
        return false
    }
}
