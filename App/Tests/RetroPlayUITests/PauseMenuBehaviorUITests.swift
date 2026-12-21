// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// Behaviour and layout checks for the pause menu across orientations, Dynamic Type,
/// light/dark appearance, destructive-action ordering, keyboard navigation, rotation,
/// Home/return, and Quit.
final class PauseMenuBehaviorUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    private func launchPaused(
        orientation: UIDeviceOrientation = .portrait,
        size: String = "UICTContentSizeCategoryL",
        appearance: String = "dark"
    ) -> XCUIApplication {
        XCUIDevice.shared.orientation = orientation
        let app = XCUIApplication()
        app.launchArguments = [
            "-UIPreferredContentSizeCategoryName", size,
            "-retroplay.appearance", appearance,
            "-RetroPlaySmokeSystem", "nes",
            "-RetroPlaySmokeMenu", "YES",
            "-retroplay.touchWithController", "YES",
            "-RetroPlayTitleGlitchFrame", "-1",
        ]
        app.launchRetroPlay()
        let resume = app.buttons.labelled("Resume")
        XCTAssertTrue(resume.waitForExistence(timeout: 45), "Pause menu did not appear")
        let menu = app.descendants(matching: .any)["playMenu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10), "playMenu container missing")
        waitUntilStill(menu)
        return app
    }

    @MainActor
    private func menuItem(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label ==[c] %@ OR label BEGINSWITH[c] %@", label, label + ","))
            .firstMatch
    }

    @MainActor
    private func waitForCondition(timeout: TimeInterval = 5, _ check: @escaping @MainActor () -> Bool) -> Bool {
        let predicate = NSPredicate { _, _ in MainActor.assumeIsolated { check() } }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    /// With Saves and Options collapsed, every top-level action from Resume to Quit Game fits inside the card without scrolling, stays centred clear of the notch/Dynamic Island, keeps quick-action circles symmetric, and aligns Saves and Options across portrait and landscape at default and large Dynamic Type.
    @MainActor
    func testClosedMenuFitsWithoutScrollingInPortraitAndLandscape() {
        let cases: [(UIDeviceOrientation, String, String)] = [
            (.portrait, "UICTContentSizeCategoryL", "portrait-default"),
            (.portrait, "UICTContentSizeCategoryAccessibilityXXXL", "portrait-ax5"),
            (.landscapeLeft, "UICTContentSizeCategoryL", "landscape-default"),
            (.landscapeLeft, "UICTContentSizeCategoryAccessibilityXXXL", "landscape-ax5"),
        ]
        for (orientation, size, name) in cases {
            let app = launchPaused(orientation: orientation, size: size)
            defer { app.terminate() }

            let window = app.windows.firstMatch.frame
            let menu = app.descendants(matching: .any)["playMenu"].firstMatch
            let card = menu.frame
            attachScreen("behavior-\(name)-closed")

            XCTAssertTrue(window.insetBy(dx: -1, dy: -1).contains(card),
                          "\(name): menu \(card) runs outside window \(window)")
            XCTAssertEqual(card.midX, window.midX, accuracy: 6,
                           "\(name): menu \(card) is not horizontally centred in \(window)")
            if orientation.isLandscape {
                // Keep clear of the leading/trailing notch or Dynamic Island safe area.
                XCTAssertGreaterThanOrEqual(card.minX, window.minX + 40,
                                            "\(name): menu \(card) encroaches on leading safe area of \(window)")
                XCTAssertLessThanOrEqual(card.maxX, window.maxX - 40,
                                         "\(name): menu \(card) encroaches on trailing safe area of \(window)")
            } else {
                XCTAssertGreaterThanOrEqual(card.minY, window.minY + 44,
                                            "\(name): menu \(card) encroaches on top safe area of \(window)")
            }

            let visible = card.intersection(window).insetBy(dx: 4, dy: 4)
            for label in ["Resume", "Save State", "Saves", "Options", "Quit Game"] {
                let item = menuItem(app, label)
                XCTAssertTrue(item.exists, "\(name): “\(label)” missing")
                XCTAssertTrue(visible.contains(item.frame),
                              "\(name): “\(label)” \(item.frame) is clipped or scrolled out of closed card \(visible)")
            }

            // Quick-action circles match size and sit symmetrically around the card's centre line.
            let saveButton = app.buttons.labelled("Save State")
            let airPlay = app.descendants(matching: .any).labelled("AirPlay display")
            XCTAssertTrue(saveButton.exists && airPlay.exists, "\(name): quick-action circles missing")
            XCTAssertEqual(saveButton.frame.width, airPlay.frame.width, accuracy: 3,
                           "\(name): Save State (\(saveButton.frame.size)) and AirPlay (\(airPlay.frame.size)) widths diverge")
            XCTAssertEqual(saveButton.frame.height, airPlay.frame.height, accuracy: 3,
                           "\(name): Save State (\(saveButton.frame.size)) and AirPlay (\(airPlay.frame.size)) heights diverge")
            let pairMidX = (saveButton.frame.midX + airPlay.frame.midX) / 2
            XCTAssertEqual(pairMidX, card.midX, accuracy: 3,
                           "\(name): quick-action pair midX \(pairMidX) not centred on card midX \(card.midX)")

            // Saves and Options disclosure rows align on both leading and trailing edges.
            let saves = menuItem(app, "Saves")
            let options = menuItem(app, "Options")
            XCTAssertEqual(saves.frame.minX, options.frame.minX, accuracy: 2,
                           "\(name): Saves (\(saves.frame)) and Options (\(options.frame)) leading edges diverge")
            XCTAssertEqual(saves.frame.maxX, options.frame.maxX, accuracy: 2,
                           "\(name): Saves (\(saves.frame)) and Options (\(options.frame)) trailing edges diverge")
        }
    }

    /// Inside Saves, non-destructive Import precedes destructive Reset in layout and reading order.
    @MainActor
    func testSavesDestructiveResetIsLast() {
        let app = launchPaused(orientation: .portrait)
        defer { app.terminate() }

        let saves = menuItem(app, "Saves")
        saves.tap()
        let importButton = app.buttons.labelled("Import Battery Save…")
        let resetButton = app.buttons.labelled("Reset")
        XCTAssertTrue(importButton.waitForExistence(timeout: 5), "Import button missing in Saves")
        XCTAssertTrue(resetButton.waitForExistence(timeout: 5), "Reset button missing in Saves")
        waitUntilStill(resetButton)
        attachScreen("behavior-saves-order")

        let importBeforeReset = importButton.frame.maxX <= resetButton.frame.minX + 1
            || importButton.frame.maxY <= resetButton.frame.minY + 1
        XCTAssertTrue(importBeforeReset,
                      "Destructive Reset (\(resetButton.frame)) should come after Import (\(importButton.frame))")
    }

    /// Hardware keyboard navigation moves focus through the pause menu in order (including Left/Right across Import and Reset), activates items, and resumes via Resume.
    @MainActor
    func testKeyboardNavigation() {
        let app = launchPaused(orientation: .portrait)
        defer { app.terminate() }

        let resume = app.buttons.labelled("Resume")
        let reset = app.buttons.labelled("Reset")

        // Up normalizes focus to Resume whether or not a virtual controller is connected;
        // Down -> Save State -> Saves; Space activates Saves (PlayMenuView binds both
        // Return and Space; XCUITest on iOS drops bare .return without a text field).
        app.typeKey(.upArrow, modifierFlags: [])
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(reset.waitForExistence(timeout: 5),
                      "Keyboard Down/Down/Space did not expand Saves")
        attachScreen("behavior-keyboard-saves-open")

        // Step past any existing save-state rows to Import, then Right -> Reset, Space -> Reset Game? alert.
        let saveRowCount = app.buttons.matching(
            NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@", "Latest save", "Previous save")
        ).count
        for _ in 0..<(saveRowCount + 1) {
            app.typeKey(.downArrow, modifierFlags: [])
        }
        attachScreen("behavior-keyboard-import-focused")
        app.typeKey(.rightArrow, modifierFlags: [])
        attachScreen("behavior-keyboard-reset-focused")
        app.typeKey(.space, modifierFlags: [])
        let alert = app.alerts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Reset Game")).firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5),
                      "Keyboard Down/Right/Space did not trigger Reset Game confirmation alert")
        alert.buttons.labelled("Cancel").tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5), "Reset Game alert did not dismiss")

        // Left returns focus from Reset to Import after alert dismissal, then Up back to Resume + Space resumes.
        app.typeKey(.leftArrow, modifierFlags: [])
        attachScreen("behavior-keyboard-after-alert-left")
        for _ in 0..<(saveRowCount + 3) {
            app.typeKey(.upArrow, modifierFlags: [])
        }
        app.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(resume.waitForNonExistence(timeout: 5),
                      "Keyboard Up to Resume + Space did not dismiss the pause menu")
    }

    /// Rotating between portrait and landscape while the pause menu is open keeps it centred, clear of safe areas, unclipped, and responsive.
    @MainActor
    func testRotationWhileOpenStaysCenteredAndUnclipped() {
        let app = launchPaused(orientation: .portrait)
        defer { app.terminate() }

        let menu = app.descendants(matching: .any)["playMenu"].firstMatch
        let resume = app.buttons.labelled("Resume")
        let quit = app.buttons.labelled("Quit Game")
        attachScreen("behavior-rotate-1-portrait")

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitForCondition(timeout: 5) {
            let f = app.windows.firstMatch.frame
            return f.width > f.height
        }, "Window did not rotate to landscape")
        waitUntilStill(menu)
        attachScreen("behavior-rotate-2-landscape")

        let landscapeWindow = app.windows.firstMatch.frame
        let landscapeCard = menu.frame
        XCTAssertEqual(landscapeCard.midX, landscapeWindow.midX, accuracy: 6,
                       "Rotated landscape menu \(landscapeCard) is off-centre in \(landscapeWindow)")
        XCTAssertTrue(landscapeCard.insetBy(dx: 4, dy: 4).contains(resume.frame),
                      "Resume \(resume.frame) clipped after rotating to landscape \(landscapeCard)")
        XCTAssertTrue(landscapeCard.insetBy(dx: 4, dy: 4).contains(quit.frame),
                      "Quit Game \(quit.frame) clipped after rotating to landscape \(landscapeCard)")

        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(waitForCondition(timeout: 5) {
            let f = app.windows.firstMatch.frame
            return f.height > f.width
        }, "Window did not rotate back to portrait")
        waitUntilStill(menu)
        attachScreen("behavior-rotate-3-portrait-again")

        let portraitCard = menu.frame
        XCTAssertTrue(portraitCard.insetBy(dx: 4, dy: 4).contains(quit.frame),
                      "Quit Game \(quit.frame) clipped after rotating back to portrait \(portraitCard)")

        resume.tap()
        XCTAssertTrue(resume.waitForNonExistence(timeout: 5),
                      "Resume did not close the pause menu after rotation")
    }

    /// Pause menu stays readable and properly styled in both light and dark app appearance.
    @MainActor
    func testLightAndDarkModeAppearance() {
        for appearance in ["light", "dark"] {
            let app = launchPaused(orientation: .portrait, appearance: appearance)
            defer { app.terminate() }
            attachScreen("behavior-appearance-\(appearance)-closed")

            menuItem(app, "Saves").tap()
            let reset = app.buttons.labelled("Reset")
            XCTAssertTrue(reset.waitForExistence(timeout: 5), "\(appearance): Saves did not open")
            let options = menuItem(app, "Options")
            waitUntilStill(options)
            options.tap()
            let haptics = app.switches["Haptics"].firstMatch
            XCTAssertTrue(haptics.waitForExistence(timeout: 5), "\(appearance): Options did not open")
            waitUntilStill(haptics)
            attachScreen("behavior-appearance-\(appearance)-open")
        }
    }

    /// Going to the Home screen and returning keeps the pause menu open; tapping Quit Game returns cleanly to the library.
    @MainActor
    func testHomeAndReturnKeepsMenuOpenAndQuitReturnsToLibrary() {
        let app = launchPaused(orientation: .portrait)
        defer { app.terminate() }

        let resume = app.buttons.labelled("Resume")
        let quit = app.buttons.labelled("Quit Game")
        XCTAssertTrue(quit.exists && quit.isHittable)

        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertTrue(springboard.wait(for: .runningForeground, timeout: 10), "Did not reach Home screen")

        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "RetroPlay did not return to foreground")
        XCTAssertTrue(resume.waitForExistence(timeout: 10) && resume.isHittable,
                      "Pause menu did not remain open after returning from Home")
        XCTAssertTrue(quit.exists && quit.isHittable,
                      "Quit Game not hittable after returning from Home")
        attachScreen("behavior-after-home-return")

        quit.tap()
        let settings = app.buttons["library.settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 20),
                      "Quit Game did not return to the library")
        attachScreen("behavior-after-quit")

        // Put the smoke ROM back to its clean no-saves state so subsequent tests see "No saves yet".
        let cleanup = launchPaused(orientation: .portrait)
        defer { cleanup.terminate() }
        menuItem(cleanup, "Saves").tap()
        let reset = cleanup.buttons.labelled("Reset")
        if reset.waitForExistence(timeout: 5) {
            reset.tap()
            let confirm = cleanup.alerts.firstMatch.buttons.labelled("Reset")
            if confirm.waitForExistence(timeout: 5) {
                confirm.tap()
                _ = cleanup.buttons.labelled("Resume").waitForNonExistence(timeout: 10)
            }
        }
    }
}
