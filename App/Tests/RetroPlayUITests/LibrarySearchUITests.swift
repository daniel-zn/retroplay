// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// Native system search button (`.searchable` + `.searchToolbarBehavior(.minimize)`):
/// search stays hidden at rest across gestures, rotation, and returning from a game;
/// tapping the button or pressing Command-F opens search, finds games, saves recent
/// searches, and Cancel returns the library to rest.
final class LibrarySearchUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(_ arguments: [String], glitchTitle: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["-retroplay.touchWithController", "YES"] + (glitchTitle ? [] : ["-RetroPlayTitleGlitchFrame", "-1"])
        app.launchRetroPlay()
        return app
    }

    private struct RestMetrics {
        let navBar: CGRect
        let title: CGRect
        let centreCover: CGRect?
    }

    /// Waits for the library to load and settle. Returns a short query matching a visible game.
    @MainActor
    @discardableResult
    private func waitForLibrary(_ app: XCUIApplication, _ context: String) -> String {
        let settings = app.navigationBars.buttons["library.settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "\(context): no library")
        let game = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", ", ")).firstMatch
        XCTAssertTrue(game.waitForExistence(timeout: 20), "\(context): no game shows")
        XCTAssertTrue(waitFor("isHittable == true", settings, timeout: 10), "\(context): top bar didn't settle")
        waitUntilStill(app.navigationBars.firstMatch, timeout: 3)
        return String(game.label.prefix(3))
    }

    @MainActor
    private func findSearchButton(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Search")).firstMatch
    }

    @MainActor
    private func assertSearchFieldHidden(_ app: XCUIApplication, _ context: String) {
        let window = app.windows.firstMatch.frame
        let fields = app.searchFields.allElementsBoundByIndex
        for field in fields {
            let visible = field.exists && field.isHittable && field.frame.height > 10 && field.frame.intersects(window)
            if visible {
                attachScreen("fail-search-visible-\(context)")
            }
            XCTAssertFalse(visible, "\(context): search field is visible at rest: \(field.frame)")
        }
    }

    @MainActor
    private func captureRest(_ app: XCUIApplication, layout: String, context: String) -> RestMetrics {
        let navBar = app.navigationBars["RetroPlay"].firstMatch
        XCTAssertTrue(navBar.waitForExistence(timeout: 15), "\(context): no RetroPlay navigation bar")
        let titles = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "RetroPlay")).allElementsBoundByIndex
        let title = titles.max { $0.frame.height < $1.frame.height } ?? navBar
        var centreCover: CGRect?
        if layout == "coverFlow" {
            let midX = app.windows.firstMatch.frame.midX
            let covers = app.buttons.allElementsBoundByIndex.filter { $0.label.contains(", ") && $0.frame.height > 80 }
            centreCover = covers.min(by: { abs($0.frame.midX - midX) < abs($1.frame.midX - midX) })?.frame
            XCTAssertNotNil(centreCover, "\(context): no centre cover found")
            if let centreCover {
                XCTAssertEqual(centreCover.midX, midX, accuracy: 2.0,
                               "\(context): centre cover \(centreCover) is off-centre (winMidX=\(midX))")
            }
        }
        print("[rest] \(context): nav=\(navBar.frame) title=\(title.frame) cover=\(centreCover?.debugDescription ?? "nil")")
        return RestMetrics(navBar: navBar.frame, title: title.frame, centreCover: centreCover)
    }

    @MainActor
    private func assertAtRest(_ app: XCUIApplication, layout: String, baseline: RestMetrics, context: String) {
        let now = captureRest(app, layout: layout, context: context)
        XCTAssertEqual(now.navBar.minY, baseline.navBar.minY, accuracy: 2.0, "\(context): navBar minY shifted from \(baseline.navBar) to \(now.navBar)")
        XCTAssertEqual(now.navBar.maxY, baseline.navBar.maxY, accuracy: 2.0, "\(context): navBar maxY shifted from \(baseline.navBar) to \(now.navBar)")
        XCTAssertEqual(now.title.minY, baseline.title.minY, accuracy: 2.0, "\(context): title minY shifted from \(baseline.title) to \(now.title)")
        if let baseCover = baseline.centreCover, let nowCover = now.centreCover {
            XCTAssertEqual(nowCover.midY, baseCover.midY, accuracy: 3.0, "\(context): cover midY shifted from \(baseCover) to \(nowCover)")
            let midX = app.windows.firstMatch.frame.midX
            XCTAssertEqual(nowCover.midX, midX, accuracy: 2.0, "\(context): cover midX \(nowCover.midX) off-centre (winMidX=\(midX))")
        }
    }

    @MainActor
    private func tapFirstGameAndQuit(_ app: XCUIApplication, layout: String, context: String) {
        let midX = app.windows.firstMatch.frame.midX
        let target: XCUIElement
        if layout == "coverFlow" {
            let covers = app.buttons.allElementsBoundByIndex.filter { $0.label.contains(", ") && $0.frame.height > 80 }
            guard let centre = covers.min(by: { abs($0.frame.midX - midX) < abs($1.frame.midX - midX) }) else {
                return XCTFail("\(context): no centre cover to launch")
            }
            target = centre
        } else {
            target = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", ", ")).firstMatch
        }
        target.tap()
        let pauseBtn = app.buttons.labelled("Pause menu")
        XCTAssertTrue(waitFor("isEnabled == true && isHittable == true", pauseBtn, timeout: 25), "\(context): game didn't open (Pause menu not enabled)")
        pauseBtn.tap()
        let quitBtn = app.buttons.labelled("Quit Game")
        if !quitBtn.waitForExistence(timeout: 5) || !quitBtn.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(quitBtn.waitForExistence(timeout: 5) && quitBtn.isHittable, "\(context): no Quit Game button")
        quitBtn.tap()
        waitForLibrary(app, "\(context)-returned")
    }

    /// In one app session, open a game, quit, swipe to a second game, open it, and quit:
    /// verifies fullScreenCover teardown and re-presentation leave the library healthy at rest.
    @MainActor
    func testOpenTwoGamesInOneSession() {
        let app = launch([
            "-retroplay.libraryLayout", "coverFlow",
            "-retroplay.coverFlowFocus", "",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
            "-RetroPlaySmokePortrait", "YES",
        ])
        defer { app.terminate() }
        waitForLibrary(app, "two-games")
        let baseline = captureRest(app, layout: "coverFlow", context: "two-games-baseline")

        let midX = app.windows.firstMatch.frame.midX
        let firstName = app.buttons.allElementsBoundByIndex
            .filter { $0.label.contains(", ") && $0.frame.height > 80 }
            .min(by: { abs($0.frame.midX - midX) < abs($1.frame.midX - midX) })?.label
        tapFirstGameAndQuit(app, layout: "coverFlow", context: "two-games-first")
        assertSearchFieldHidden(app, "two-games-after-first")
        assertAtRest(app, layout: "coverFlow", baseline: baseline, context: "two-games-after-first")

        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.50))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.50)), withVelocity: .slow, thenHoldForDuration: 0.2)
        Thread.sleep(forTimeInterval: 0.8)
        let secondName = app.buttons.allElementsBoundByIndex
            .filter { $0.label.contains(", ") && $0.frame.height > 80 }
            .min(by: { abs($0.frame.midX - midX) < abs($1.frame.midX - midX) })?.label
        XCTAssertNotEqual(secondName, firstName, "swipe didn't move to a second game")

        tapFirstGameAndQuit(app, layout: "coverFlow", context: "two-games-second")
        assertSearchFieldHidden(app, "two-games-after-second")
        assertAtRest(app, layout: "coverFlow", baseline: baseline, context: "two-games-after-second")
    }

    /// From rest, the search field stays hidden after gestures, rotation both ways, and
    /// returning from a game in Cover Flow and Grid at L and AXXXL; Cover Flow's title and
    /// covers stay at their rest positions.
    @MainActor
    func testRestAfterGesturesRotationAndGameReturn() {
        for layout in ["coverFlow", "grid"] {
            for (tag, category) in [
                ("L", "UICTContentSizeCategoryL"),
                ("AXXXL", "UICTContentSizeCategoryAccessibilityXXXL"),
            ] {
                XCUIDevice.shared.orientation = .portrait
                let ctx = "\(layout)-\(tag)"
                let app = launch([
                    "-retroplay.libraryLayout", layout,
                    "-UIPreferredContentSizeCategoryName", category,
                    "-RetroPlaySmokePortrait", "YES",
                ])
                waitForLibrary(app, ctx)
                assertSearchFieldHidden(app, "\(ctx)-initial")
                let searchBtn = findSearchButton(app)
                XCTAssertTrue(searchBtn.waitForExistence(timeout: 5) && searchBtn.isHittable, "\(ctx): no hittable system search button")
                XCTAssertFalse(searchBtn.label.isEmpty, "\(ctx): search button has empty VoiceOver label")

                let baseline = captureRest(app, layout: layout, context: "\(ctx)-baseline")

                if layout == "coverFlow" && tag == "L" {
                    let window = app.windows.firstMatch
                    // Horizontal flick.
                    window.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: 0.50))
                        .press(forDuration: 0.02, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.50)), withVelocity: .fast, thenHoldForDuration: 0)
                    Thread.sleep(forTimeInterval: 1.0)
                    assertSearchFieldHidden(app, "\(ctx)-after-flick")
                    assertAtRest(app, layout: layout, baseline: baseline, context: "\(ctx)-after-flick")

                    // Slightly diagonal swipe.
                    window.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.45))
                        .press(forDuration: 0.03, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.60)), withVelocity: .default, thenHoldForDuration: 0)
                    Thread.sleep(forTimeInterval: 1.0)
                    assertSearchFieldHidden(app, "\(ctx)-after-diagonal")
                    assertAtRest(app, layout: layout, baseline: baseline, context: "\(ctx)-after-diagonal")

                    // Vertical push up and pull down.
                    window.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.70))
                        .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.25)), withVelocity: .default, thenHoldForDuration: 0)
                    Thread.sleep(forTimeInterval: 0.6)
                    window.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.35))
                        .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.80)), withVelocity: .default, thenHoldForDuration: 0)
                    Thread.sleep(forTimeInterval: 0.8)
                    assertSearchFieldHidden(app, "\(ctx)-after-vertical")
                    assertAtRest(app, layout: layout, baseline: baseline, context: "\(ctx)-after-vertical")
                }

                // Rotate portrait -> landscape -> portrait.
                XCUIDevice.shared.orientation = .landscapeLeft
                Thread.sleep(forTimeInterval: 1.0)
                waitUntilStill(app.navigationBars.firstMatch, timeout: 3)
                assertSearchFieldHidden(app, "\(ctx)-landscape")
                let landSearchBtn = findSearchButton(app)
                XCTAssertTrue(landSearchBtn.waitForExistence(timeout: 5) && landSearchBtn.isHittable, "\(ctx)-landscape: no hittable system search button")

                XCUIDevice.shared.orientation = .portrait
                Thread.sleep(forTimeInterval: 1.0)
                waitUntilStill(app.navigationBars.firstMatch, timeout: 3)
                assertSearchFieldHidden(app, "\(ctx)-portrait-back")
                assertAtRest(app, layout: layout, baseline: baseline, context: "\(ctx)-portrait-back")

                // Launch a game and return from it.
                tapFirstGameAndQuit(app, layout: layout, context: ctx)
                assertSearchFieldHidden(app, "\(ctx)-after-game-return")
                attachScreen("evidence-\(ctx)-after-game-return")
                assertAtRest(app, layout: layout, baseline: baseline, context: "\(ctx)-after-game-return")
                app.terminate()
            }
        }
    }

    /// Tapping the system search button opens the field, typing finds matching games as a grid,
    /// opening and returning saves the recent search, and Cancel returns the library to rest.
    @MainActor
    func testSearchButtonFindsGameSavesRecentAndCancelsToRest() {
        for (tag, category) in [
            ("L", "UICTContentSizeCategoryL"),
            ("AXXXL", "UICTContentSizeCategoryAccessibilityXXXL"),
        ] {
            XCUIDevice.shared.orientation = .portrait
            let ctx = "search-\(tag)"
            let app = launch([
                "-retroplay.libraryLayout", "coverFlow",
                "-UIPreferredContentSizeCategoryName", category,
            ])
            let query = waitForLibrary(app, ctx)
            let baseline = captureRest(app, layout: "coverFlow", context: "\(ctx)-baseline")

            let searchBtn = findSearchButton(app)
            XCTAssertTrue(searchBtn.waitForExistence(timeout: 5) && searchBtn.isHittable, "\(ctx): no search button")
            searchBtn.tap()

            let field = app.searchFields.firstMatch
            XCTAssertTrue(waitFor("isHittable == true", field, timeout: 10), "\(ctx): search field didn't open")
            XCTAssertFalse(field.label.isEmpty && field.placeholderValue?.isEmpty != false, "\(ctx): search field has no label/placeholder")
            if tag == "L" {
                let clearRecents = app.buttons.labelled("Clear recent searches")
                if clearRecents.waitForExistence(timeout: 1) {
                    clearRecents.tap()
                    field.tap()
                }
            }
            field.typeText(query)

            let results = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH[c] %@ OR label ENDSWITH[c] %@", "Result", "Results")).firstMatch
            XCTAssertTrue(results.waitForExistence(timeout: 10), "\(ctx): typing '\(query)' showed no results heading")

            if tag == "L" {
                // Tap a result to launch & record recent search, then quit back.
                let firstResult = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", ", ")).firstMatch
                XCTAssertTrue(firstResult.waitForExistence(timeout: 5), "\(ctx): no result button")
                firstResult.tap()
                let pauseBtn = app.buttons.labelled("Pause menu")
                XCTAssertTrue(waitFor("isEnabled == true && isHittable == true", pauseBtn, timeout: 25), "\(ctx): result didn't open game (Pause menu not enabled)")
                pauseBtn.tap()
                let quitBtn = app.buttons.labelled("Quit Game")
                if !quitBtn.waitForExistence(timeout: 5) || !quitBtn.isHittable { app.swipeUp() }
                XCTAssertTrue(quitBtn.waitForExistence(timeout: 5) && quitBtn.isHittable, "\(ctx): no Quit Game")
                quitBtn.tap()
                XCTAssertTrue(results.waitForExistence(timeout: 15), "\(ctx): search results didn't return after quitting")
            }

            let cancel = app.buttons.matching(NSPredicate(format: "label ==[c] %@ OR label ==[c] %@", "Cancel", "Close")).firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 5), "\(ctx): no Cancel/Close button")
            cancel.tap()
            Thread.sleep(forTimeInterval: 0.6)
            assertSearchFieldHidden(app, "\(ctx)-after-cancel")
            if tag == "L" {
                attachScreen("evidence-search-L-after-game-closed")
            }
            assertAtRest(app, layout: "coverFlow", baseline: baseline, context: "\(ctx)-after-cancel")

            if tag == "L" {
                // Re-open search to verify the recent search was saved.
                let searchAgain = findSearchButton(app)
                XCTAssertTrue(searchAgain.waitForExistence(timeout: 5) && searchAgain.isHittable, "\(ctx): no search button to reopen")
                searchAgain.tap()
                let recent = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", query)).firstMatch
                XCTAssertTrue(recent.waitForExistence(timeout: 8), "\(ctx): recent search '\(query)' not listed")
                let cancelAgain = app.buttons.matching(NSPredicate(format: "label ==[c] %@ OR label ==[c] %@", "Cancel", "Close")).firstMatch
                cancelAgain.tap()
                Thread.sleep(forTimeInterval: 0.6)
                assertSearchFieldHidden(app, "\(ctx)-after-recent-cancel")

                // Landscape search + cancel.
                XCUIDevice.shared.orientation = .landscapeLeft
                Thread.sleep(forTimeInterval: 0.8)
                let landBtn = findSearchButton(app)
                XCTAssertTrue(landBtn.waitForExistence(timeout: 5) && landBtn.isHittable, "\(ctx)-land: no search button")
                landBtn.tap()
                let landField = app.searchFields.firstMatch
                XCTAssertTrue(waitFor("isHittable == true", landField, timeout: 10), "\(ctx)-land: search field didn't open")
                landField.typeText(query)
                XCTAssertTrue(results.waitForExistence(timeout: 10), "\(ctx)-land: no results")
                let landCancel = app.buttons.matching(NSPredicate(format: "label ==[c] %@ OR label ==[c] %@", "Cancel", "Close")).firstMatch
                landCancel.tap()
                Thread.sleep(forTimeInterval: 0.6)
                assertSearchFieldHidden(app, "\(ctx)-land-after-cancel")
            }
            app.terminate()
        }
    }

    /// Command-F on a hardware keyboard puts the cursor in the search field, in both layouts.
    @MainActor
    func testCommandFSearchesTheLibrary() {
        let app = launch([])
        let query = waitForLibrary(app, "initial")
        let coverFlowMarker = app.descendants(matching: .any)["coverFlow.position"].firstMatch
        let startsInCoverFlow = coverFlowMarker.exists
        let firstLayout = startsInCoverFlow ? "coverFlow" : "grid"
        let firstTitle = startsInCoverFlow ? "Cover Flow" : "Grid"
        let secondLayout = startsInCoverFlow ? "grid" : "coverFlow"
        let secondTitle = startsInCoverFlow ? "Grid" : "Cover Flow"

        func cancelSearch(_ layout: String) {
            let cancel = app.buttons.matching(NSPredicate(format: "label ==[c] %@ OR label ==[c] %@", "Cancel", "Close")).firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 5), "\(layout): no Cancel button")
            cancel.tap()
            let settings = app.navigationBars.buttons["library.settings"].firstMatch
            XCTAssertTrue(waitFor("isHittable == true", settings, timeout: 10), "\(layout): library didn't return after Cancel")
        }

        func switchLayout(to title: String, expectCoverFlow: Bool) {
            let settings = app.navigationBars.buttons["library.settings"].firstMatch
            settings.tap()
            let settingsBar = app.navigationBars.matching(NSPredicate(format: "identifier ==[c] %@", "Settings")).firstMatch
            XCTAssertTrue(settingsBar.waitForExistence(timeout: 15), "Settings didn't open")
            let choice = app.buttons.labelled(title)
            for _ in 0..<5 where !(choice.exists && choice.isHittable) {
                app.swipeUp()
            }
            XCTAssertTrue(choice.waitForExistence(timeout: 5) && choice.isHittable, "Settings: no \(title) layout choice")
            choice.tap()
            let window = app.windows.firstMatch
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.085))
                .press(forDuration: 0.1, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
            XCTAssertTrue(settingsBar.waitForNonExistence(timeout: 10), "Settings didn't close")
            XCTAssertTrue(waitFor("isHittable == true", settings, timeout: 10), "\(title): library didn't return")
            if expectCoverFlow {
                XCTAssertTrue(coverFlowMarker.waitForExistence(timeout: 10), "layout didn't switch to Cover Flow")
            } else {
                XCTAssertTrue(coverFlowMarker.waitForNonExistence(timeout: 10), "layout didn't switch to Grid")
            }
        }

        expectCommandFSearches(app, query: query, layout: firstLayout)
        cancelSearch(firstLayout)
        switchLayout(to: secondTitle, expectCoverFlow: !startsInCoverFlow)
        expectCommandFSearches(app, query: query, layout: secondLayout)
        cancelSearch(secondLayout)
        switchLayout(to: firstTitle, expectCoverFlow: startsInCoverFlow)
        app.terminate()
    }

    @MainActor
    private func expectCommandFSearches(_ app: XCUIApplication, query: String, layout: String) {
        let field = app.searchFields.firstMatch
        app.typeKey("f", modifierFlags: .command)
        let focused = waitFor("hasKeyboardFocus == true", field, timeout: 5)
        print("[command-f] \(layout) first press: field \(field.exists) focused \(focused)")
        attachScreen("command-f-\(layout)")
        XCTAssertTrue(focused, "\(layout): first Command-F press didn't put the cursor in the search field")
        app.typeText(query)
        let results = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH[c] %@ OR label ENDSWITH[c] %@", "Result", "Results")).firstMatch
        XCTAssertTrue(results.waitForExistence(timeout: 10), "\(layout): typing after Command-F didn't search")
    }
}
