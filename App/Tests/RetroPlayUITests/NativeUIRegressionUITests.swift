// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// Regression checks and Liquid Glass / Dynamic Type / appearance screenshots for the native UI
/// swaps across onboarding, empty system filters, Settings, Save Import, and the pause menu.
final class NativeUIRegressionUITests: XCTestCase {
    private let looks: [(name: String, appearance: String, size: String)] = [
        ("dark", "dark", "UICTContentSizeCategoryL"),
        ("light", "light", "UICTContentSizeCategoryL"),
        ("dark-ax", "dark", "UICTContentSizeCategoryAccessibilityL"),
    ]

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    /// Empty-library onboarding renders its native prominent glass Import Games button and combined system rows across dark, light, and large Dynamic Type.
    @MainActor
    func testOnboardingPrimaryButtonAndSystemRows() {
        for look in looks {
            let app = XCUIApplication()
            app.launchArguments = [
                "-RetroPlayTestRoot", "native-ui-onboarding-\(look.name)",
                "-RetroPlayTestRootReset", "YES",
                "-RetroPlayTestLibrarySize", "0",
                "-retroplay.appearance", look.appearance,
                "-UIPreferredContentSizeCategoryName", look.size,
                "-RetroPlayTitleGlitchFrame", "-1",
            ]
            app.launchRetroPlay()

            let importButton = app.buttons.labelled("Import Games")
            XCTAssertTrue(importButton.waitForExistence(timeout: 30), "\(look.name): Import Games button missing")
            XCTAssertTrue(importButton.isHittable, "\(look.name): Import Games button not hittable")

            let window = app.windows.firstMatch.frame
            XCTAssertTrue(window.contains(importButton.frame), "\(look.name): Import Games \(importButton.frame) runs outside \(window)")

            let gbaRow = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS[c] %@ AND label CONTAINS[c] %@", "Game Boy Advance", ".gba"))
                .firstMatch
            XCTAssertTrue(gbaRow.waitForExistence(timeout: 5), "\(look.name): combined GBA system row accessibility label missing")

            attachScreen("native-onboarding-\(look.name)")
            app.terminate()
        }
    }

    /// An emptied system filter renders EmptyFilterView as a native ContentUnavailableView whose Show All button restores all games.
    @MainActor
    func testEmptyFilterUnavailableViewAndShowAll() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-RetroPlayTestRoot", "native-ui-empty-filter",
            "-RetroPlayTestRootReset", "YES",
            "-RetroPlayTestLibrarySize", "2",
            "-retroplay.libraryLayout", "grid",
            "-retroplay.appearance", "dark",
            "-RetroPlayTitleGlitchFrame", "-1",
        ]
        app.launchRetroPlay()

        let filter = app.navigationBars.buttons["library.filter"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 30), "Filter button missing")
        filter.tap()

        // Pick a system filter that has 1 game (not "All Games").
        let oneGameFilter = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND NOT (label BEGINSWITH[c] %@)", "1 game", "All Games")).firstMatch
        XCTAssertTrue(oneGameFilter.waitForExistence(timeout: 5), "No 1-game system filter in menu")
        oneGameFilter.tap()

        let tile = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", ", ")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 10), "Filtered game tile missing")
        tile.press(forDuration: 1.2)

        let deleteAction = app.buttons.labelled("Delete")
        XCTAssertTrue(deleteAction.waitForExistence(timeout: 5), "Delete context menu action missing")
        deleteAction.tap()

        let confirmDelete = app.alerts.buttons.labelled("Delete")
        XCTAssertTrue(confirmDelete.waitForExistence(timeout: 5), "Delete confirmation alert missing")
        confirmDelete.tap()

        let showAll = app.buttons.labelled("Show All")
        XCTAssertTrue(showAll.waitForExistence(timeout: 10), "Show All button missing in EmptyFilterView")
        let importButton = app.buttons.labelled("Import")
        XCTAssertTrue(importButton.exists && importButton.isHittable, "Import button missing in EmptyFilterView")
        attachScreen("native-empty-filter-dark")

        showAll.tap()
        XCTAssertTrue(showAll.waitForNonExistence(timeout: 5), "Show All did not return to All Games")
        let remainingTile = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", ", ")).firstMatch
        XCTAssertTrue(remainingTile.waitForExistence(timeout: 10), "Remaining game tile not shown after Show All")
        app.terminate()
    }

    /// Settings rows using native Label preserve VoiceOver labels and interactive toggles across dark, light, and large Dynamic Type.
    @MainActor
    func testSettingsNativeLabelsAndAccessibility() {
        for look in looks {
            let app = XCUIApplication()
            app.launchArguments = [
                "-RetroPlaySmokeSettings", "YES",
                "-retroplay.appearance", look.appearance,
                "-UIPreferredContentSizeCategoryName", look.size,
                "-RetroPlayTitleGlitchFrame", "-1",
            ]
            app.launchRetroPlay()

            let list = app.collectionViews.firstMatch
            XCTAssertTrue(list.waitForExistence(timeout: 30), "\(look.name): Settings list missing")

            let soundToggle = app.switches.matching(NSPredicate(format: "label CONTAINS[c] %@", "Game Sound")).firstMatch
            XCTAssertTrue(soundToggle.waitForExistence(timeout: 5), "\(look.name): Game Sound toggle missing")

            let interfaceSounds = app.switches.matching(NSPredicate(format: "label CONTAINS[c] %@", "Interface Sounds")).firstMatch
            XCTAssertTrue(interfaceSounds.waitForExistence(timeout: 5), "\(look.name): Interface Sounds toggle missing")
            attachScreen("native-settings-\(look.name)")

            let licenses = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Open Source Licenses")).firstMatch
            for _ in 0..<8 where !(licenses.exists && licenses.isHittable) {
                list.swipeUp()
            }
            XCTAssertTrue(licenses.exists, "\(look.name): Open Source Licenses row missing")
            attachScreen("native-settings-bottom-\(look.name)")
            app.terminate()
        }
    }

    /// SaveImportSheet uses native inset-grouped List styling and non-overlapping Liquid Glass action buttons across dark, light, and large Dynamic Type.
    @MainActor
    func testSaveImportNativeListAndGlassActions() {
        for look in looks {
            let app = XCUIApplication()
            app.launchArguments = [
                "-RetroPlaySmokeSaveImport", "YES",
                "-retroplay.appearance", look.appearance,
                "-UIPreferredContentSizeCategoryName", look.size,
                "-RetroPlayTitleGlitchFrame", "-1",
            ]
            app.launchRetroPlay()

            let summary = app.staticTexts["saveImport.summary"].firstMatch
            XCTAssertTrue(summary.waitForExistence(timeout: 30), "\(look.name): SaveImportSheet summary missing")

            let importAll = app.buttons["saveImport.import"].firstMatch
            let keepExisting = app.buttons["saveImport.keepExisting"].firstMatch
            XCTAssertTrue(importAll.waitForExistence(timeout: 5) && importAll.isHittable, "\(look.name): primary import button not hittable")
            XCTAssertTrue(keepExisting.exists && keepExisting.isHittable, "\(look.name): secondary keep-existing button not hittable")
            XCTAssertFalse(importAll.frame.intersects(keepExisting.frame), "\(look.name): save import action buttons overlap")

            let window = app.windows.firstMatch.frame
            XCTAssertTrue(window.contains(importAll.frame), "\(look.name): primary import button outside window")
            XCTAssertTrue(window.contains(keepExisting.frame), "\(look.name): secondary button outside window")

            attachScreen("native-save-import-\(look.name)")
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.4)
            attachScreen("native-save-import-scrolled-\(look.name)")
            app.terminate()
        }
    }

    /// Pause menu native Liquid Glass buttons preserve accessibility labels, circular quick actions, save rows, quick-save dismissal, and Reset cleanup.
    @MainActor
    func testPauseMenuNativeGlassButtonsAndAccessibility() {
        for (name, size) in [("default", "UICTContentSizeCategoryL"), ("ax", "UICTContentSizeCategoryAccessibilityL")] {
            let app = XCUIApplication()
            app.launchArguments = [
                "-RetroPlayTestRoot", "native-ui-pause-\(name)",
                "-RetroPlayTestRootReset", "YES",
                "-RetroPlayTestLinkGames", "YES",
                "-RetroPlaySmokeSystem", "nes",
                "-RetroPlaySmokeMenu", "YES",
                "-retroplay.touchWithController", "YES",
                "-UIPreferredContentSizeCategoryName", size,
                "-RetroPlayTitleGlitchFrame", "-1",
            ]
            app.launchRetroPlay()

            let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Resume")).firstMatch
            XCTAssertTrue(resume.waitForExistence(timeout: 45), "\(name): Pause menu Resume button missing")
            Thread.sleep(forTimeInterval: 0.8)

            let saveButton = app.buttons.labelled("Save state")
            let airPlay = app.descendants(matching: .any).labelled("AirPlay display")
            let quit = app.buttons.labelled("Quit Game")
            XCTAssertTrue(saveButton.exists && saveButton.isHittable, "\(name): Save state button missing")
            XCTAssertTrue(airPlay.exists, "\(name): AirPlay display button missing")
            XCTAssertTrue(quit.exists, "\(name): Quit Game button missing")
            // Save state circular glass button should match the 52 pt AirPlay circle beside it.
            XCTAssertEqual(saveButton.frame.width, airPlay.frame.width, accuracy: 3, "\(name): Save state (\(saveButton.frame.size)) and AirPlay (\(airPlay.frame.size)) circle widths diverge")
            XCTAssertEqual(saveButton.frame.height, airPlay.frame.height, accuracy: 3, "\(name): Save state (\(saveButton.frame.size)) and AirPlay (\(airPlay.frame.size)) circle heights diverge")
            attachScreen("native-pause-menu-\(name)")

            if name == "default" {
                // Tapping Save state saves immediately and dismisses the pause menu.
                saveButton.tap()
                XCTAssertTrue(resume.waitForNonExistence(timeout: 5), "Pause menu did not dismiss after Save state")
                attachScreen("native-pause-menu-after-save")

                // Reopen the pause menu so we can verify the native glass save row and then Reset back to a clean state.
                let pauseChrome = app.buttons.labelled("Pause menu")
                XCTAssertTrue(pauseChrome.waitForExistence(timeout: 5), "Pause menu chrome button missing after quick save")
                pauseChrome.tap()
                XCTAssertTrue(resume.waitForExistence(timeout: 10), "Pause menu did not reopen")

                let saves = app.descendants(matching: .any)
                    .matching(NSPredicate(format: "label ==[c] %@ OR label BEGINSWITH[c] %@", "Saves", "Saves,"))
                    .firstMatch
                XCTAssertTrue(saves.exists, "Saves disclosure missing")
                saves.tap()
                Thread.sleep(forTimeInterval: 0.6)

                let latestSave = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Latest save")).firstMatch
                let reset = app.buttons.labelled("Reset")
                let importSave = app.buttons.labelled("Import Battery Save…")
                XCTAssertTrue(latestSave.waitForExistence(timeout: 5), "Latest save glass row missing after Save state")
                XCTAssertTrue(reset.exists, "Reset button missing in Saves group")
                XCTAssertTrue(importSave.exists, "Import Battery Save button missing in Saves group")
                attachScreen("native-pause-menu-saves-open")

                // Confirm Reset: verifies the destructive alert and deletes the save state we created so later tests start clean.
                reset.tap()
                let alert = app.alerts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Reset Game")).firstMatch
                XCTAssertTrue(alert.waitForExistence(timeout: 5), "Reset Game confirmation alert did not appear")
                alert.buttons.labelled("Reset").tap()
                XCTAssertTrue(resume.waitForNonExistence(timeout: 10), "Pause menu did not close after confirming Reset")

                // Reopen once more to confirm all save states were cleared before terminating.
                XCTAssertTrue(pauseChrome.waitForExistence(timeout: 15), "Pause menu chrome button missing after Reset")
                pauseChrome.tap()
                XCTAssertTrue(resume.waitForExistence(timeout: 10), "Pause menu did not reopen after Reset")
                saves.tap()
                let noSaves = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "No saves yet")).firstMatch
                XCTAssertTrue(noSaves.waitForExistence(timeout: 5), "Reset did not clear the created save state")
            }

            app.terminate()
        }
    }
}
