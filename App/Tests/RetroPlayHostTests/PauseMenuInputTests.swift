// SPDX-License-Identifier: GPL-3.0-or-later
import GameController
import XCTest
@testable import RetroPlayApp
@testable import RetroPlayCore

/// Verifies the single keyboard input path (`GameControllerInput` -> `ControllerNavigator`):
/// arrows, Return, Space, Escape, hold-to-repeat, modal gating via `pauseMenuOpen`, and
/// zero held-key leak into the resumed game.
@MainActor
final class PauseMenuInputTests: XCTestCase {
    /// When the pause menu is active, `GameControllerInput` routes arrows and Return/Space
    /// through `ControllerNavigator` without leaking roles or stick values into the game,
    /// supports hold-to-repeat, and respects modal gating via `pauseMenuOpen`.
    func testKeyboardNavRoutesThroughControllerNavigatorWithRepeatAndModalGating() {
        let navigator = ControllerNavigator()
        let controllers = GameControllerInput()
        var states: [PhysicalPadState] = []
        var menuToggles = 0

        controllers.onState = { states.append($0) }
        controllers.onMenu = { menuToggles += 1 }
        controllers.onMenuKey = { key, pressed in
            navigator.handleKey(key, pressed: pressed, now: 100)
        }

        navigator.playing = true
        navigator.pauseMenuOpen = true
        XCTAssertEqual(navigator.context, .pauseMenu)

        // Arrows map to up/down/left/right and never leak into in-game state.
        let directions: [(GCKeyCode, ControllerNavCommand)] = [
            (.upArrow, .up), (.downArrow, .down), (.leftArrow, .left), (.rightArrow, .right),
        ]
        for (key, expected) in directions {
            let beforeID = navigator.event?.id ?? 0
            controllers.handleKey(key, pressed: true)
            XCTAssertEqual(navigator.event?.command, expected)
            XCTAssertEqual(navigator.event?.context, .pauseMenu)
            XCTAssertGreaterThan(navigator.event?.id ?? 0, beforeID)
            XCTAssertTrue(states.isEmpty, "Menu arrow \(key) must not leak into game state")
            controllers.handleKey(key, pressed: false)
        }

        // Hold-to-repeat on a held arrow uses ControllerNavigator's repeat cadence.
        let startID = navigator.event?.id ?? 0
        controllers.handleKey(.downArrow, pressed: true)
        XCTAssertEqual(navigator.event?.id, startID + 1)
        XCTAssertEqual(navigator.event?.command, .down)
        navigator.poll(now: 100.20) // before 0.35 s delay
        XCTAssertEqual(navigator.event?.id, startID + 1)
        navigator.poll(now: 100.36) // first repeat
        XCTAssertEqual(navigator.event?.id, startID + 2)
        XCTAssertEqual(navigator.event?.command, .down)
        navigator.poll(now: 100.49) // second repeat after 0.12 s interval
        XCTAssertEqual(navigator.event?.id, startID + 3)
        controllers.handleKey(.downArrow, pressed: false)
        navigator.poll(now: 101.0) // stopped after release
        XCTAssertEqual(navigator.event?.id, startID + 3)

        // Return and Space confirm without leaking .start into in-game state.
        for key in [GCKeyCode.returnOrEnter, .spacebar] {
            let beforeID = navigator.event?.id ?? 0
            states.removeAll()
            controllers.handleKey(key, pressed: true)
            XCTAssertEqual(navigator.event?.command, .confirm)
            XCTAssertEqual(navigator.event?.context, .pauseMenu)
            XCTAssertGreaterThan(navigator.event?.id ?? 0, beforeID)
            XCTAssertTrue(states.isEmpty, "Menu confirm key \(key) must not leak into game state")
            controllers.handleKey(key, pressed: false)
        }

        // Escape triggers onMenu.
        controllers.handleKey(.escape, pressed: true)
        controllers.handleKey(.escape, pressed: false)
        XCTAssertEqual(menuToggles, 1)

        // Modal gating: when a sheet/alert clears pauseMenuOpen, keys do not drive the menu.
        let gatedID = navigator.event?.id ?? 0
        navigator.pauseMenuOpen = false
        XCTAssertNil(navigator.context)
        controllers.handleKey(.downArrow, pressed: true)
        controllers.handleKey(.returnOrEnter, pressed: true)
        XCTAssertEqual(navigator.event?.id ?? 0, gatedID, "Keys must not drive menu while pauseMenuOpen is false")
        controllers.handleKey(.downArrow, pressed: false)
        controllers.handleKey(.returnOrEnter, pressed: false)
    }

    /// Pressing Return on Resume closes the pause menu without leaking Start into the resumed
    /// game, and holding Return from before the menu opened stays masked until released.
    func testReturnOnResumeNeverLeaksStartIntoResumedGame() {
        let navigator = ControllerNavigator()
        let controllers = GameControllerInput()
        var gate = MenuInputGate()
        let input = PadInputModel(system: .nes)
        var coreInputs: [EmulatorInputState] = []
        input.onChange = { coreInputs.append($0) }

        controllers.onState = { pad in
            input.applyPhysical(gate.filter(pad))
        }
        controllers.onMenuKey = { key, pressed in
            navigator.handleKey(key, pressed: pressed)
        }

        // Case 1: Menu open, user presses Return on Resume (still held after menu closes).
        navigator.playing = true
        navigator.pauseMenuOpen = true
        input.applyPhysical(gate.setMenuOpen(true))
        coreInputs.removeAll()

        controllers.handleKey(.returnOrEnter, pressed: true)
        XCTAssertEqual(navigator.event?.command, .confirm)
        // Resume runs while Return is still held down.
        navigator.pauseMenuOpen = false
        _ = gate.filter(controllers.currentSnapshot())
        input.applyPhysical(gate.setMenuOpen(false))
        XCTAssertEqual(input.state.buttons, 0, "Return confirming Resume must not leave Start held in game")

        // Release Return, then press Return in-game: now Start reaches the game.
        controllers.handleKey(.returnOrEnter, pressed: false)
        XCTAssertEqual(input.state.buttons, 0)
        controllers.handleKey(.returnOrEnter, pressed: true)
        XCTAssertEqual(input.state.buttons, RetroPadInput.start.rawValue)

        // Case 2: Return was ALREADY held in-game when the menu opened, and stays held on close.
        navigator.pauseMenuOpen = true
        input.applyPhysical(gate.setMenuOpen(true))
        XCTAssertEqual(input.state.buttons, 0)

        navigator.pauseMenuOpen = false
        _ = gate.filter(controllers.currentSnapshot())
        input.applyPhysical(gate.setMenuOpen(false))
        XCTAssertEqual(input.state.buttons, 0, "Pre-held Return must stay masked on menu close until released")

        controllers.handleKey(.returnOrEnter, pressed: false)
        controllers.handleKey(.returnOrEnter, pressed: true)
        XCTAssertEqual(input.state.buttons, RetroPadInput.start.rawValue)
    }

    /// Disconnecting a keyboard or stopping `GameControllerInput` while a menu key is held
    /// drops held-key state so arrows stop repeating and confirm presses are not swallowed.
    func testKeyboardDisconnectAndStopClearHeldMenuKeys() {
        let navigator = ControllerNavigator()
        let controllers = GameControllerInput()
        controllers.onMenuKey = { key, pressed in
            navigator.handleKey(key, pressed: pressed, now: 200)
        }
        controllers.onKeyboardReset = {
            navigator.clearHeldKeys()
        }

        navigator.playing = true
        navigator.pauseMenuOpen = true

        // 1. GameControllerInput.stop() notifies ControllerNavigator to clear held arrow & confirm.
        controllers.handleKey(.downArrow, pressed: true)
        controllers.handleKey(.returnOrEnter, pressed: true)
        let afterPressID = navigator.event?.id ?? 0
        controllers.stop()

        navigator.poll(now: 201.0)
        XCTAssertEqual(navigator.event?.id ?? 0, afterPressID, "stop() must stop held arrow repeat")
        controllers.handleKey(.returnOrEnter, pressed: true)
        XCTAssertEqual(navigator.event?.id ?? 0, afterPressID + 1, "stop() must clear held confirm so next press fires")
        XCTAssertEqual(navigator.event?.command, .confirm)
        controllers.handleKey(.returnOrEnter, pressed: false)

        // 2. GCKeyboardDidDisconnect clears ControllerNavigator held keys even without stop().
        navigator.start()
        controllers.handleKey(.downArrow, pressed: true)
        controllers.handleKey(.returnOrEnter, pressed: true)
        let beforeDisconnectID = navigator.event?.id ?? 0

        NotificationCenter.default.post(name: .GCKeyboardDidDisconnect, object: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        navigator.poll(now: 202.0)
        XCTAssertEqual(navigator.event?.id ?? 0, beforeDisconnectID, "GCKeyboardDidDisconnect must stop held arrow repeat")
        controllers.handleKey(.returnOrEnter, pressed: true)
        XCTAssertEqual(navigator.event?.id ?? 0, beforeDisconnectID + 1, "GCKeyboardDidDisconnect must clear held confirm")
        XCTAssertEqual(navigator.event?.command, .confirm)
    }
}
