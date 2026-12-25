// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

@MainActor
private enum ActiveControllerSession {
    static var app: XCUIApplication?
    static var vc: VirtualControllerTestDriver?

    static func close() {
        vc?.disconnect()
        app?.terminate()
        vc = nil
        app = nil
    }
}

/// Verifies `ControllerNavigator`'s scope stack, the controller alert card in portrait and
/// landscape, modal sheet gating, and `PlayView` loading/failed overlays using `GCVirtualController`.
final class ControllerScopeAndAlertUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    private func closeActiveApp() {
        ActiveControllerSession.close()
    }

    override func tearDown() {
        MainActor.assumeIsolated {
            ActiveControllerSession.close()
        }
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    private func launchWithController(_ extraArgs: [String] = []) -> (XCUIApplication, VirtualControllerTestDriver) {
        ActiveControllerSession.close()
        let app = XCUIApplication()
        app.launchArguments = [
            "-RetroPlayTestVirtualController", "YES",
            "-RetroPlayTitleGlitchFrame", "-1",
        ] + extraArgs
        app.launchRetroPlay()
        let vc = VirtualControllerTestDriver(app: app)
        ActiveControllerSession.app = app
        ActiveControllerSession.vc = vc
        XCTAssertTrue(vc.waitUntilConnected(timeout: 20), "Virtual controller did not connect: \(vc.stateValue())")
        return (app, vc)
    }

    @MainActor
    private func openDeleteAction(in app: XCUIApplication) -> String {
        let tile = app.buttons.matching(NSPredicate(format: "label CONTAINS ', '")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 15), "No library game tile found")
        let label = tile.label
        tile.press(forDuration: 1.2)
        let deleteButton = app.buttons.labelled("Delete")
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 5), "Context menu Delete missing")
        deleteButton.tap()
        return label
    }

    @MainActor
    private func openDeleteAlert(in app: XCUIApplication) -> (alertCard: XCUIElement, gameLabel: String) {
        let label = openDeleteAction(in: app)
        let card = app.descendants(matching: .any)["controllerAlert"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5), "Controller alert card did not appear")
        return (card, label)
    }

    /// `Delete Game?` shows the controller card in portrait and landscape, starts focus safely on
    /// Cancel (A without moving keeps the game), moves focus to Delete on Right, cancels on B,
    /// stays put if the controller disconnects mid-alert, and uses the native system alert when
    /// no controller is connected.
    @MainActor
    func testDeleteAlertBlocksLibraryStartsSafeAndDismissesWithAAndB() {
        let (app, vc) = launchWithController(["-retroplay.libraryLayout", "grid"])
        defer { closeActiveApp() }

        XCTAssertTrue(vc.waitForField("ctx", equals: "library"), "Expected library context: \(vc.stateValue())")

        // Portrait: initial focus is Cancel so pressing A immediately cancels safely.
        let (card1, gameLabel) = openDeleteAlert(in: app)
        XCTAssertTrue(vc.waitForField("ctx", equals: "alert"), "Alert did not claim scope: \(vc.stateValue())")
        print("[VC] delete card state: \(vc.stateValue()) alerts=\(app.alerts.count)")
        XCTAssertTrue(card1.buttons["Cancel"].exists, "Cancel button missing from controller alert card")
        XCTAssertTrue(card1.buttons["Delete"].exists, "Delete button missing from controller alert card")
        waitUntilStill(card1)
        attachScreen("alert-delete-portrait-cancel")

        _ = vc.send("a")
        XCTAssertTrue(card1.waitForNonExistence(timeout: 5), "A on initial Cancel did not dismiss alert")
        XCTAssertTrue(vc.waitForField("ctx", equals: "library"), "Library scope not restored: \(vc.stateValue())")
        XCTAssertTrue(app.buttons[gameLabel].waitForExistence(timeout: 5), "Initial A must not delete the game")

        // Portrait: Right moves focus to Delete; B cancels without deleting.
        let (card2, _) = openDeleteAlert(in: app)
        XCTAssertTrue(vc.waitForField("ctx", equals: "alert"))
        _ = vc.send("right")
        waitUntilStill(card2)
        attachScreen("alert-delete-portrait-delete")

        _ = vc.send("b")
        XCTAssertTrue(card2.waitForNonExistence(timeout: 5), "B did not dismiss Delete Game? card")
        XCTAssertTrue(vc.waitForField("ctx", equals: "library"))
        XCTAssertTrue(app.buttons[gameLabel].waitForExistence(timeout: 5), "B dismissal deleted the game")

        // Landscape: card renders unclipped with Cancel -> Delete focus and dismisses on B.
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitUntil(timeout: 5) {
            let f = app.windows.firstMatch.frame
            return f.width > f.height
        }, "Window did not rotate to landscape")

        let (card3, _) = openDeleteAlert(in: app)
        XCTAssertTrue(vc.waitForField("ctx", equals: "alert"))
        waitUntilStill(card3)
        attachScreen("alert-delete-landscape-cancel")
        XCTAssertTrue(app.windows.firstMatch.frame.insetBy(dx: -1, dy: -1).contains(card3.frame),
                      "Landscape Delete card \(card3.frame) runs outside window")

        _ = vc.send("right")
        waitUntilStill(card3)
        attachScreen("alert-delete-landscape-delete")

        _ = vc.send("b")
        XCTAssertTrue(card3.waitForNonExistence(timeout: 5),
                      "B did not dismiss landscape Delete Game? card: \(vc.stateValue())")
        XCTAssertTrue(vc.waitForField("ctx", equals: "library"))

        // Mid-alert disconnect keeps the controller card put until dismissed; next alert without a
        // controller uses the native system UIAlertController.
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(waitUntil(timeout: 5) {
            let f = app.windows.firstMatch.frame
            return f.height > f.width
        }, "Window did not rotate back to portrait")

        let (card4, _) = openDeleteAlert(in: app)
        XCTAssertTrue(vc.disconnect(), "Virtual controller did not disconnect: \(vc.stateValue())")
        XCTAssertTrue(card4.exists, "Controller alert card should stay put after disconnect until dismissed")
        card4.buttons["Cancel"].tap()
        XCTAssertTrue(card4.waitForNonExistence(timeout: 5), "Cancel tap did not dismiss card after disconnect")

        _ = openDeleteAction(in: app)
        let systemAlert = app.alerts["Delete Game?"].firstMatch
        XCTAssertTrue(systemAlert.waitForExistence(timeout: 5), "Native system alert did not appear without controller")
        XCTAssertFalse(app.descendants(matching: .any)["controllerAlert"].exists,
                       "Controller card must not appear when no controller is connected")
        attachScreen("alert-delete-native-no-controller")
        systemAlert.buttons["Cancel"].tap()
        XCTAssertTrue(systemAlert.waitForNonExistence(timeout: 5))
    }

    /// Presenting `SaveImportSheet`, `SettingsView`, the imports popover, or Search blocks library
    /// controller input so `A` never leaks behind them, and `B` dismisses each one back to `.library`.
    @MainActor
    func testModalSheetsAndOverlaysBlockLibraryAndDismissWithB() {
        // 1. SaveImportSheet blocks library input and closes on B.
        do {
            let (app, vc) = launchWithController(["-RetroPlaySmokeSaveImport", "YES", "-RetroPlaySmokePortrait", "YES"])
            defer { closeActiveApp() }

            let heading = app.staticTexts["Import Saves"].firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 10), "SaveImportSheet did not appear")
            XCTAssertTrue(vc.waitForField("ctx", equals: "modal"),
                          "SaveImportSheet should claim modal scope: \(vc.stateValue())")
            _ = vc.send("a")
            XCTAssertTrue(heading.exists, "A leaked past SaveImportSheet and changed screen")
            _ = vc.send("b")
            XCTAssertTrue(heading.waitForNonExistence(timeout: 5), "B did not dismiss SaveImportSheet")
            XCTAssertTrue(vc.waitForField("ctx", equals: "library"),
                          "Library scope not restored after closing SaveImportSheet: \(vc.stateValue())")
        }

        // 2. SettingsView blocks library input and closes on B.
        do {
            let (app, vc) = launchWithController(["-RetroPlaySmokeSettings", "YES", "-RetroPlaySmokePortrait", "YES"])
            defer { closeActiveApp() }

            let navTitle = app.navigationBars["Settings"].firstMatch
            XCTAssertTrue(navTitle.waitForExistence(timeout: 10), "Settings sheet did not appear")
            XCTAssertTrue(vc.waitForField("ctx", equals: "modal"),
                          "Settings should claim modal scope: \(vc.stateValue())")
            _ = vc.send("a")
            XCTAssertTrue(navTitle.exists, "A leaked past Settings and changed screen")
            _ = vc.send("b")
            XCTAssertTrue(navTitle.waitForNonExistence(timeout: 5), "B did not dismiss Settings")
            XCTAssertTrue(vc.waitForField("ctx", equals: "library"),
                          "Library scope not restored after closing Settings: \(vc.stateValue())")
        }

        // 3. Imports popover blocks library input and closes on B.
        do {
            let (app, vc) = launchWithController([
                "-RetroPlayTestRoot", "ctrl-import-stall",
                "-RetroPlayTestRootReset", "YES",
                "-RetroPlayTestLibrarySize", "4",
                "-RetroPlayTestImportStall", "YES",
                "-RetroPlaySmokePortrait", "YES",
            ])
            defer { closeActiveApp() }

            let importsButton = app.navigationBars.buttons["library.imports"].firstMatch
            XCTAssertTrue(importsButton.waitForExistence(timeout: 15), "Imports button did not appear")
            importsButton.tap()
            let row = app.descendants(matching: .any)["library.imports.item"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "Imports popover did not appear")
            XCTAssertTrue(vc.waitForField("ctx", equals: "modal"),
                          "Imports popover should claim modal scope: \(vc.stateValue())")
            _ = vc.send("a")
            XCTAssertTrue(row.exists, "A leaked past imports popover")
            _ = vc.send("b")
            XCTAssertTrue(row.waitForNonExistence(timeout: 5), "B did not dismiss imports popover")
            XCTAssertTrue(vc.waitForField("ctx", equals: "library"),
                          "Library scope not restored after closing imports popover: \(vc.stateValue())")
        }

        // 4. Search stays closed on rotation from rest, claims modal scope when opened, and closes on B.
        do {
            let (app, vc) = launchWithController(["-retroplay.libraryLayout", "grid"])
            defer { closeActiveApp() }

            XCTAssertTrue(vc.waitForField("ctx", equals: "library"))
            XCUIDevice.shared.orientation = .landscapeLeft
            XCTAssertTrue(waitUntil(timeout: 5) {
                let f = app.windows.firstMatch.frame
                return f.width > f.height
            })
            let field = app.descendants(matching: .any)["library.searchField"].firstMatch
            XCTAssertFalse(field.exists && field.isHittable, "Search field opened by itself after rotation from rest")
            let window = app.windows.firstMatch
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)), withVelocity: .slow, thenHoldForDuration: 0.15)
            XCTAssertTrue(field.waitForExistence(timeout: 5), "Search field did not open after pulling down")
            XCTAssertTrue(vc.waitForField("ctx", equals: "modal"),
                          "Search should claim modal scope: \(vc.stateValue())")
            _ = vc.send("b")
            XCTAssertTrue(vc.waitForField("ctx", equals: "library"),
                          "B did not dismiss Search back to library: \(vc.stateValue())")
        }
    }

    /// A long alert message at large Dynamic Type in landscape scrolls inside the card while
    /// keeping the card and its action buttons completely visible inside the window and dismissible on B.
    @MainActor
    func testLongMessageLargeTypeLandscapeButtonsStayVisible() {
        let (app, vc) = launchWithController([
            "-retroplay.libraryLayout", "grid",
            "-RetroPlayTestLongAlert", "YES",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityExtraExtraLarge",
        ])
        defer { closeActiveApp() }

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitUntil(timeout: 5) {
            let f = app.windows.firstMatch.frame
            return f.width > f.height
        }, "Window did not rotate to landscape")

        let card = app.descendants(matching: .any)["controllerAlert"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "Long controller alert card did not appear")
        XCTAssertTrue(vc.waitForField("ctx", equals: "alert"), "Alert did not claim scope: \(vc.stateValue())")
        waitUntilStill(card)

        let windowFrame = app.windows.firstMatch.frame.insetBy(dx: -1, dy: -1)
        XCTAssertTrue(windowFrame.contains(card.frame),
                      "Long landscape card \(card.frame) runs outside window \(windowFrame)")

        let okButton = card.buttons["OK"].firstMatch
        XCTAssertTrue(okButton.exists, "OK button missing from long alert card")
        XCTAssertTrue(okButton.isHittable, "OK button not hittable in long large-type landscape alert")
        XCTAssertTrue(windowFrame.contains(okButton.frame),
                      "OK button \(okButton.frame) pushed outside window \(windowFrame)")
        attachScreen("alert-long-large-type-landscape")

        _ = vc.send("b")
        XCTAssertTrue(card.waitForNonExistence(timeout: 5), "B did not dismiss long alert card")
        XCTAssertTrue(vc.waitForField("ctx", equals: "library"))
    }

    /// A root library alert raised while the Settings sheet is open stays deferred instead of
    /// hiding under the sheet and stealing input, then appears visibly once Settings closes.
    @MainActor
    func testRootAlertDefersWhileSettingsSheetIsOpen() {
        let (app, vc) = launchWithController([
            "-RetroPlaySmokeSettings", "YES",
            "-RetroPlayTestDeferredImportNotice", "YES",
            "-RetroPlaySmokePortrait", "YES",
        ])
        defer { closeActiveApp() }

        let navTitle = app.navigationBars["Settings"].firstMatch
        XCTAssertTrue(navTitle.waitForExistence(timeout: 10), "Settings sheet did not appear")
        XCTAssertTrue(vc.waitForField("ctx", equals: "modal"),
                      "Settings should own scope while root alert is deferred: \(vc.stateValue())")
        let card = app.descendants(matching: .any)["controllerAlert"].firstMatch
        XCTAssertFalse(card.exists, "Root alert must not present hidden underneath Settings")

        _ = vc.send("b")
        XCTAssertTrue(navTitle.waitForNonExistence(timeout: 5), "B did not close Settings")
        XCTAssertTrue(card.waitForExistence(timeout: 5), "Deferred root alert did not appear after Settings closed")
        XCTAssertTrue(vc.waitForField("ctx", equals: "alert"),
                      "Deferred root alert did not claim alert scope: \(vc.stateValue())")
        XCTAssertTrue(card.buttons["OK"].isHittable, "Deferred root alert OK button not visible/hittable")

        _ = vc.send("b")
        XCTAssertTrue(card.waitForNonExistence(timeout: 5), "B did not dismiss deferred root alert")
        XCTAssertTrue(vc.waitForField("ctx", equals: "library"))
    }

    /// `Reset Game?` over the pause menu shows the controller card in portrait and landscape,
    /// dismisses back into `.pauseMenu` on B, and confirms Reset on deliberate Right + A.
    @MainActor
    func testPauseMenuResetAlertPortraitLandscapeAndConfirm() {
        let (app, vc) = launchWithController([
            "-RetroPlayTestRoot", "ctrl-pause-reset",
            "-RetroPlayTestRootReset", "YES",
            "-RetroPlayTestLinkGames", "YES",
            "-RetroPlaySmokeSystem", "nes",
            "-RetroPlaySmokeMenu", "YES",
            "-retroplay.touchWithController", "YES",
        ])
        defer { closeActiveApp() }

        let resume = app.buttons.labelled("Resume")
        XCTAssertTrue(resume.waitForExistence(timeout: 45), "Pause menu did not appear")
        XCTAssertTrue(vc.waitForField("ctx", equals: "pauseMenu"), "Expected pauseMenu context: \(vc.stateValue())")

        // Expand Saves via controller (Resume -> Save State [-> Quick Load] -> Saves -> A).
        let quickLoadSteps = app.buttons.labelled("Quick Load").isEnabled ? 3 : 2
        for _ in 0..<quickLoadSteps {
            _ = vc.send("down")
        }
        _ = vc.send("a")

        let resetButton = app.buttons.labelled("Reset")
        XCTAssertTrue(resetButton.waitForExistence(timeout: 5), "Saves did not expand via controller")
        let openedViaController = app.staticTexts["No saves yet"].exists
        if openedViaController {
            _ = vc.send("down")
            _ = vc.send("right")
            _ = vc.send("a")
        } else {
            resetButton.tap()
        }

        // Portrait: card appears, starts on Cancel, moves to Reset on Right, dismisses to pauseMenu on B.
        let card = app.descendants(matching: .any)["controllerAlert"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5), "Reset Game? controller card did not appear")
        XCTAssertTrue(vc.waitForField("ctx", equals: "alert"), "Reset alert did not claim scope: \(vc.stateValue())")
        waitUntilStill(card)
        attachScreen("alert-reset-portrait-cancel")

        _ = vc.send("right")
        waitUntilStill(card)
        attachScreen("alert-reset-portrait-reset")

        _ = vc.send("b")
        XCTAssertTrue(card.waitForNonExistence(timeout: 5), "B did not dismiss Reset Game? card")
        XCTAssertTrue(vc.waitForField("ctx", equals: "pauseMenu"),
                      "Pause menu scope not restored after Reset alert: \(vc.stateValue())")
        XCTAssertTrue(resume.exists, "Pause menu closed unexpectedly when dismissing Reset alert")

        // Landscape: re-open Reset Game? (focus stayed on Reset), verify layout, then confirm with Right + A.
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitUntil(timeout: 5) {
            let f = app.windows.firstMatch.frame
            return f.width > f.height
        }, "Window did not rotate to landscape")

        if openedViaController {
            _ = vc.send("a")
        } else {
            XCTAssertTrue(resetButton.waitForExistence(timeout: 5))
            resetButton.tap()
        }
        XCTAssertTrue(card.waitForExistence(timeout: 5), "Landscape Reset Game? card did not appear")
        XCTAssertTrue(vc.waitForField("ctx", equals: "alert"))
        waitUntilStill(card)
        attachScreen("alert-reset-landscape-cancel")
        XCTAssertTrue(app.windows.firstMatch.frame.insetBy(dx: -1, dy: -1).contains(card.frame),
                      "Landscape Reset card \(card.frame) runs outside window")

        _ = vc.send("right")
        waitUntilStill(card)
        attachScreen("alert-reset-landscape-reset")

        _ = vc.send("a")
        XCTAssertTrue(card.waitForNonExistence(timeout: 5), "Right + A did not confirm Reset")
        XCTAssertTrue(resume.waitForNonExistence(timeout: 10), "Confirmed Reset did not close pause menu")
    }

    /// `PlayView` loading cancels back to the library on B, and `PlayView` failed displays a focus
    /// ring on Back to Library and returns to the library on A.
    @MainActor
    func testPlayLoadingCancelsWithBAndFailedReturnsToLibraryWithA() {
        // 1. Loading overlay cancels on B.
        do {
            let (app, vc) = launchWithController([
                "-RetroPlaySmokeSystem", "nes",
                "-RetroPlayTestPlayStallLoad", "YES",
                "-RetroPlaySmokePortrait", "YES",
            ])
            defer { closeActiveApp() }

            let cancelLoading = app.buttons["play.cancelLoading"].firstMatch
            XCTAssertTrue(cancelLoading.waitForExistence(timeout: 25), "Loading overlay did not appear")
            XCTAssertTrue(vc.waitForField("ctx", equals: "playStatus"),
                          "Loading overlay did not claim playStatus scope: \(vc.stateValue())")

            _ = vc.send("b")
            let settings = app.buttons["library.settings"].firstMatch
            XCTAssertTrue(settings.waitForExistence(timeout: 15),
                          "B on loading overlay did not return to library")
            XCTAssertTrue(vc.waitForField("ctx", equals: "library"),
                          "Library scope not restored after cancelling load: \(vc.stateValue())")
        }

        // 2. Failed overlay returns to library on A.
        do {
            let (app, vc) = launchWithController([
                "-RetroPlaySmokeSystem", "nes",
                "-RetroPlayTestPlayBootFail", "YES",
                "-RetroPlaySmokePortrait", "YES",
            ])
            defer { closeActiveApp() }

            let backButton = app.buttons.labelled("Back to Library")
            XCTAssertTrue(backButton.waitForExistence(timeout: 25), "Failed overlay did not appear")
            XCTAssertTrue(vc.waitForField("ctx", equals: "playStatus"),
                          "Failed overlay did not claim playStatus scope: \(vc.stateValue())")
            attachScreen("play-failed-focus-ring")

            _ = vc.send("a")
            let settings = app.buttons["library.settings"].firstMatch
            XCTAssertTrue(settings.waitForExistence(timeout: 15),
                          "A on failed overlay did not return to library")
            XCTAssertTrue(vc.waitForField("ctx", equals: "library"),
                          "Library scope not restored after dismissing failed overlay: \(vc.stateValue())")
        }
    }
}
