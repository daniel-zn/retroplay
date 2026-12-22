// SPDX-License-Identifier: GPL-3.0-or-later
import GameController
import XCTest
@testable import RetroPlayApp

/// Verifies `ControllerNavigator`'s priority scope stack and `ControllerAlertCoordinator`'s
/// action ordering and focus-stepping rules.
@MainActor
final class ControllerNavigatorScopeTests: XCTestCase {
    /// Higher-priority scopes win over lower ones, same-priority scopes resolve LIFO, and
    /// removing a top scope restores the scope beneath it.
    func testScopePriorityAndLIFOStacking() {
        let navigator = ControllerNavigator()
        let libraryID = UUID()
        let settingsID = UUID()
        let keptSavesID = UUID()
        let pickerID = UUID()
        let alertID = UUID()

        XCTAssertNil(navigator.context)
        XCTAssertNil(navigator.activeScopeID)

        navigator.setScope(id: libraryID, priority: .library, context: .library, active: true)
        XCTAssertEqual(navigator.context, .library)
        XCTAssertEqual(navigator.activeScopeID, libraryID)

        // Sheet blocks library.
        navigator.setScope(id: settingsID, priority: .sheet, context: .modal, active: true)
        XCTAssertEqual(navigator.context, .modal)
        XCTAssertEqual(navigator.activeScopeID, settingsID)

        // Pushed screen inside the sheet (same priority) wins LIFO.
        navigator.setScope(id: keptSavesID, priority: .sheet, context: .modal, active: true)
        XCTAssertEqual(navigator.context, .modal)
        XCTAssertEqual(navigator.activeScopeID, keptSavesID)

        // System modal suppresses navigation input (`context == nil`).
        navigator.setScope(id: pickerID, priority: .systemModal, context: nil, active: true)
        XCTAssertNil(navigator.context)
        XCTAssertNil(navigator.activeScopeID)

        // Alert sits above everything and routes to `.alert`.
        navigator.setScope(id: alertID, priority: .alert, context: .alert, active: true)
        XCTAssertEqual(navigator.context, .alert)
        XCTAssertEqual(navigator.activeScopeID, alertID)

        // Unwinding restores each layer cleanly.
        navigator.removeScope(id: alertID)
        XCTAssertNil(navigator.context)

        navigator.removeScope(id: pickerID)
        XCTAssertEqual(navigator.context, .modal)
        XCTAssertEqual(navigator.activeScopeID, keptSavesID)

        navigator.removeScope(id: keptSavesID)
        XCTAssertEqual(navigator.context, .modal)
        XCTAssertEqual(navigator.activeScopeID, settingsID)

        navigator.removeScope(id: settingsID)
        XCTAssertEqual(navigator.context, .library)
        XCTAssertEqual(navigator.activeScopeID, libraryID)
    }

    /// Gameplay suppresses library input, Play overlays take precedence over gameplay, and
    /// alerts over overlays clear held keyboard navigation state instead of leaking to the menu.
    func testPlayScopesAndAlertTransitionClearHeldKeys() {
        let navigator = ControllerNavigator()
        let libraryID = UUID()
        let gameID = UUID()
        let statusID = UUID()
        let pauseID = UUID()
        let alertID = UUID()

        navigator.setScope(id: libraryID, priority: .library, context: .library, active: true)
        navigator.setScope(id: gameID, priority: .game, context: nil, active: true)
        XCTAssertNil(navigator.context, "Active gameplay must suppress library scope")

        // Play loading/failed overlay takes priority over gameplay.
        navigator.setScope(id: statusID, priority: .playOverlay, context: .playStatus, active: true)
        XCTAssertEqual(navigator.context, .playStatus)
        navigator.removeScope(id: statusID)
        XCTAssertNil(navigator.context)

        // Pause menu takes priority over gameplay, and holds a key repeat.
        navigator.setScope(id: pauseID, priority: .playOverlay, context: .pauseMenu, active: true)
        XCTAssertTrue(navigator.handleKey(.downArrow, pressed: true, now: 10))
        XCTAssertEqual(navigator.event?.context, .pauseMenu)
        XCTAssertEqual(navigator.event?.scopeID, pauseID)
        let idBeforeAlert = navigator.event?.id ?? 0

        // Presenting an alert switches scope and clears held pause-menu repeat.
        navigator.setScope(id: alertID, priority: .alert, context: .alert, active: true)
        XCTAssertEqual(navigator.context, .alert)
        navigator.poll(now: 11.0)
        XCTAssertEqual(navigator.event?.id ?? 0, idBeforeAlert, "Held pause-menu arrow must not repeat into alert")

        // Fresh keyboard presses now route to the alert scope, not pause menu.
        XCTAssertTrue(navigator.handleKey(.rightArrow, pressed: true, now: 12))
        XCTAssertEqual(navigator.event?.context, .alert)
        XCTAssertEqual(navigator.event?.scopeID, alertID)
        XCTAssertEqual(navigator.event?.command, .right)
    }

    /// `ControllerAlertCoordinator` orders cancel first, steps focus cleanly with Left/Right/Up/Down,
    /// and picks the cancel action (or only action) for B.
    func testAlertCoordinatorOrderingAndNavigation() {
        let actions = [
            ControllerAlertAction("Delete", role: .destructive),
            ControllerAlertAction("Cancel", role: .cancel),
        ]
        let ordered = ControllerAlertCoordinator.orderedActions(actions)
        XCTAssertEqual(ordered.map(\.title), ["Cancel", "Delete"])
        XCTAssertEqual(ControllerAlertCoordinator.cancelAction(in: ordered)?.title, "Cancel")

        let single = ControllerAlertCoordinator.orderedActions([ControllerAlertAction("OK")])
        XCTAssertEqual(ControllerAlertCoordinator.cancelAction(in: single)?.title, "OK")

        XCTAssertEqual(ControllerAlertCoordinator.nextIndex(from: 0, count: 2, command: .right), 1)
        XCTAssertEqual(ControllerAlertCoordinator.nextIndex(from: 1, count: 2, command: .right), 1)
        XCTAssertEqual(ControllerAlertCoordinator.nextIndex(from: 1, count: 2, command: .left), 0)
        XCTAssertEqual(ControllerAlertCoordinator.nextIndex(from: 0, count: 2, command: .down), 1)
        XCTAssertEqual(ControllerAlertCoordinator.nextIndex(from: 1, count: 2, command: .up), 0)
    }
}
