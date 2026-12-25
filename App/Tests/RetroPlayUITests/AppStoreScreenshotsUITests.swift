// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// The App Store screenshots: the library (Cover Flow and grid), a game playing, its pause
/// menu and Settings, in the dark look at the default text size, portrait. Each attachment is
/// named after its file in docs/app-store/screenshots. `Scripts/app-store-screenshots.sh` runs
/// this with a library of free homebrew games only and the status bar at 9:41, and copies the
/// shots there; the on-request "screenshots" integration check runs it for review as well.
/// The titles' glitch is held off (`-RetroPlayTitleGlitchFrame -1`) so no shot catches a burst.
final class AppStoreScreenshotsUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    private func launch(_ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-retroplay.appearance", "dark", "-RetroPlayTitleGlitchFrame", "-1"] + extra
        app.launchRetroPlay()
        return app
    }


    @MainActor
    private func text(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label ==[c] %@ OR label BEGINSWITH[c] %@", label, label)).firstMatch
    }

    /// Drags the Cover Flow row until the game titled `title` is the middle cover (its button,
    /// labelled "Title, System", nearest the screen's centre). Sweeps the row when `title` lies
    /// outside Cover Flow's lazy window (e.g. under `app-tests.sh screenshots` with extra games).
    @MainActor
    private func bringToMiddle(_ app: XCUIApplication, _ title: String) -> Bool {
        XCTAssertTrue(app.descendants(matching: .any)["coverFlow.position"].waitForExistence(timeout: 30), "no Cover Flow")
        Thread.sleep(forTimeInterval: 1)
        let centre = app.windows.firstMatch.frame.midX
        var direction: CGFloat = -1
        for _ in 0..<16 {
            let covers = app.buttons.allElementsBoundByIndex.filter { $0.label.contains(", ") && $0.frame.height > 100 }
            guard let middle = covers.min(by: { abs($0.frame.midX - centre) < abs($1.frame.midX - centre) }) else {
                return false
            }
            if let target = covers.first(where: { $0.label.lowercased().hasPrefix(title.lowercased() + ",") }) {
                if target.label == middle.label { return true }
                // Dragged the distance between their slots and held (no fling), kept on screen.
                let from = middle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                let step = max(-0.8 * centre, min(0.8 * centre, middle.frame.midX - target.frame.midX))
                from.press(forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: step, dy: 0)),
                           withVelocity: .slow, thenHoldForDuration: 0.3)
                Thread.sleep(forTimeInterval: 1.5)
            } else {
                let y = middle.frame.midY
                let origin = app.coordinate(withNormalizedOffset: .zero)
                let start = origin.withOffset(CGVector(dx: centre - direction * 0.7 * centre, dy: y))
                let end = origin.withOffset(CGVector(dx: centre + direction * 0.7 * centre, dy: y))
                let before = middle.label
                start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
                Thread.sleep(forTimeInterval: 1.5)
                let after = app.buttons.allElementsBoundByIndex
                    .filter { $0.label.contains(", ") && $0.frame.height > 100 }
                    .min(by: { abs($0.frame.midX - centre) < abs($1.frame.midX - centre) })?.label
                if after == before { direction = -direction }
            }
        }
        return false
    }

    @MainActor
    func testLibrary() {
        for (layout, name) in [("coverFlow", "1-library"), ("grid", "2-library-grid")] {
            let app = launch(["-retroplay.libraryLayout", layout])
            XCTAssertTrue(text(app, "RetroPlay").waitForExistence(timeout: 30), "\(name): no title")
            XCTAssertTrue(app.buttons["library.settings"].firstMatch.waitForExistence(timeout: 10), "\(name): no top bar")
            if layout == "coverFlow" {
                // A new library opens on its first game, at the row's end: the shot leads with
                // KleleAtoms in the middle, games on either side.
                XCTAssertTrue(bringToMiddle(app, "KleleAtoms"), "\(name): KleleAtoms not in the middle")
            }
            Thread.sleep(forTimeInterval: 2)
            attachScreen("appstore-\(name)")
            app.terminate()
        }
    }

    /// A game running (the smoke run presses Start, then A), then its pause menu. The touch
    /// controls stay on with a controller (the Simulator's keyboard counts as one).
    @MainActor
    func testPlayingAndPauseMenu() {
        // Breakout is the homebrew game that looks best mid-game (the Genesis and NES ones show a
        // debug readout and a "You died." screen).
        do {
            let app = launch(["-RetroPlaySmokeSystem", "snes", "-RetroPlaySmokeGame", "breakout", "-retroplay.touchWithController", "YES"])
            let start = app.descendants(matching: .any).labelled("Start")
            XCTAssertTrue(start.waitForExistence(timeout: 45), "playing: no controls")
            Thread.sleep(forTimeInterval: 8)
            // Breakout is already running when the smoke run's Start lands, so that press pauses
            // it ("PAUSE" over the field): Start once more plays on.
            start.tap()
            Thread.sleep(forTimeInterval: 1.2)
            attachScreen("appstore-3-playing")
            app.terminate()
        }

        let app = launch([
            "-RetroPlayTestRoot", "appstore-pause-menu",
            "-RetroPlayTestRootReset", "YES",
            "-RetroPlayTestLinkGames", "YES",
            "-RetroPlaySmokeSystem", "snes",
            "-RetroPlaySmokeGame", "breakout",
            "-RetroPlaySmokeMenu", "YES",
            "-retroplay.touchWithController", "YES",
        ])
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Resume")).firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 45), "pause menu: no Resume")
        // Save once and reopen so Quick Load is shown enabled alongside Save State and AirPlay.
        let save = app.buttons.labelled("Save State")
        if save.waitForExistence(timeout: 5), save.isEnabled {
            save.tap()
            _ = resume.waitForNonExistence(timeout: 10)
            let pause = app.buttons.labelled("Pause menu")
            if pause.waitForExistence(timeout: 10) {
                pause.tap()
                XCTAssertTrue(resume.waitForExistence(timeout: 10), "pause menu: did not reopen after Save State")
            }
        }
        Thread.sleep(forTimeInterval: 1.5)
        attachScreen("appstore-4-pause-menu")
        app.terminate()
    }

    @MainActor
    func testSettings() {
        let app = launch(["-retroplay.libraryLayout", "coverFlow", "-RetroPlaySmokeSettings", "YES"])
        XCTAssertTrue(text(app, "Settings").waitForExistence(timeout: 30), "settings: no title")
        Thread.sleep(forTimeInterval: 1.5)
        attachScreen("appstore-5-settings")
        app.terminate()
    }
}
