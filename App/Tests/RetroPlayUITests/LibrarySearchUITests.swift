// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// Pull-down and Command-F search: search stays hidden at rest across gestures, rotation, and
/// returning from a game; pulling down or pressing Command-F opens the search overlay in place,
/// finds games, saves recent searches, and closing returns the library to rest.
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
    private func searchField(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["library.searchField"].firstMatch
    }

    @MainActor
    private func pullToOpenSearch(_ app: XCUIApplication, _ context: String) -> XCUIElement {
        let w = app.windows.firstMatch
        w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82)), withVelocity: .slow, thenHoldForDuration: 0.15)
        let field = searchField(app)
        XCTAssertTrue(waitFor("isHittable == true", field, timeout: 10), "\(context): search field didn't open on pull-down")
        return field
    }

    @MainActor
    private func closeSearch(_ app: XCUIApplication, _ context: String) {
        let cancel = app.buttons["library.searchClose"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "\(context): no Close button")
        cancel.tap()
        Thread.sleep(forTimeInterval: 0.5)
    }

    @MainActor
    private func assertSearchFieldHidden(_ app: XCUIApplication, _ context: String) {
        let window = app.windows.firstMatch.frame
        let byID = searchField(app)
        if byID.exists && byID.isHittable && byID.frame.height > 10 && byID.frame.intersects(window) {
            attachScreen("fail-search-visible-\(context)")
            XCTFail("\(context): search field is visible at rest: \(byID.frame)")
        }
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
    private func tapGameAndQuit(_ app: XCUIApplication, target: XCUIElement, context: String) {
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
        tapGameAndQuit(app, target: target, context: context)
    }

    /// Drags Cover Flow until the game titled `name` sits centred on screen.
    @MainActor
    private func bringCoverToCentre(_ app: XCUIApplication, named name: String, context: String) -> XCUIElement? {
        let centre = app.windows.firstMatch.frame.midX
        let prefix = name.lowercased() + ","
        var direction: CGFloat = -1
        for _ in 0..<16 {
            let covers = app.buttons.allElementsBoundByIndex.filter { $0.label.contains(", ") && $0.frame.height > 80 }
            guard let middle = covers.min(by: { abs($0.frame.midX - centre) < abs($1.frame.midX - centre) }) else {
                return nil
            }
            if let target = covers.first(where: { $0.label.lowercased().hasPrefix(prefix) }) {
                if abs(target.frame.midX - centre) <= 2.0 { return target }
                let from = middle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                let step = max(-0.8 * centre, min(0.8 * centre, middle.frame.midX - target.frame.midX))
                from.press(forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: step, dy: 0)),
                           withVelocity: .slow, thenHoldForDuration: 0.3)
                Thread.sleep(forTimeInterval: 0.8)
            } else {
                let y = middle.frame.midY
                let origin = app.coordinate(withNormalizedOffset: .zero)
                let start = origin.withOffset(CGVector(dx: centre - direction * 0.7 * centre, dy: y))
                let end = origin.withOffset(CGVector(dx: centre + direction * 0.7 * centre, dy: y))
                let before = middle.label
                start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
                Thread.sleep(forTimeInterval: 0.8)
                let after = app.buttons.allElementsBoundByIndex
                    .filter { $0.label.contains(", ") && $0.frame.height > 80 }
                    .min(by: { abs($0.frame.midX - centre) < abs($1.frame.midX - centre) })?.label
                if after == before { direction = -direction }
            }
        }
        XCTFail("\(context): couldn't bring '\(name)' to centre")
        return nil
    }

    /// In one app session, open two named homebrew games (breakout, sgdk-cube), quitting between them:
    /// verifies fullScreenCover teardown and re-presentation leave the library healthy at rest.
    @MainActor
    func testOpenTwoGamesInOneSession() {
        let app = launch([
            "-RetroPlayTestRoot", "search-two-games",
            "-RetroPlayTestRootReset", "YES",
            "-RetroPlayTestLinkGames", "YES",
            "-retroplay.libraryLayout", "coverFlow",
            "-retroplay.coverFlowFocus", "",
            "-retroplay.librarySort", "name",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
            "-RetroPlaySmokePortrait", "YES",
        ])
        defer { app.terminate() }
        waitForLibrary(app, "two-games")
        let baseline = captureRest(app, layout: "coverFlow", context: "two-games-baseline")

        guard let first = bringCoverToCentre(app, named: "breakout", context: "two-games-first") else { return }
        let firstLabel = first.label
        tapGameAndQuit(app, target: first, context: "two-games-first")
        assertSearchFieldHidden(app, "two-games-after-first")
        assertAtRest(app, layout: "coverFlow", baseline: baseline, context: "two-games-after-first")

        guard let second = bringCoverToCentre(app, named: "sgdk-cube", context: "two-games-second") else { return }
        XCTAssertNotEqual(second.label, firstLabel, "second game must differ from first")
        tapGameAndQuit(app, target: second, context: "two-games-second")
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
                    "-RetroPlayTestRoot", "search-rest-\(ctx)",
                    "-RetroPlayTestRootReset", "YES",
                    "-RetroPlayTestLinkGames", "YES",
                    "-retroplay.libraryLayout", layout,
                    "-retroplay.coverFlowFocus", "",
                    "-retroplay.librarySort", "name",
                    "-UIPreferredContentSizeCategoryName", category,
                    "-RetroPlaySmokePortrait", "YES",
                ])
                waitForLibrary(app, ctx)
                assertSearchFieldHidden(app, "\(ctx)-initial")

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

                    // Vertical push up stays hidden; vertical pull down opens search and closing returns to rest.
                    window.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.70))
                        .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.25)), withVelocity: .default, thenHoldForDuration: 0)
                    Thread.sleep(forTimeInterval: 0.6)
                    assertSearchFieldHidden(app, "\(ctx)-after-push-up")
                    assertAtRest(app, layout: layout, baseline: baseline, context: "\(ctx)-after-push-up")
                    _ = pullToOpenSearch(app, "\(ctx)-vertical-pull")
                    closeSearch(app, "\(ctx)-vertical-pull")
                    assertSearchFieldHidden(app, "\(ctx)-after-vertical")
                    assertAtRest(app, layout: layout, baseline: baseline, context: "\(ctx)-after-vertical")
                }

                // Rotate portrait -> landscape -> portrait.
                XCUIDevice.shared.orientation = .landscapeLeft
                Thread.sleep(forTimeInterval: 1.0)
                waitUntilStill(app.navigationBars.firstMatch, timeout: 3)
                assertSearchFieldHidden(app, "\(ctx)-landscape")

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

    /// Pulling down opens the search overlay, typing finds matching games as a grid,
    /// opening and returning saves the recent search, and Close returns the library to rest.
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

            let field = pullToOpenSearch(app, ctx)
            XCTAssertFalse(field.label.isEmpty && field.placeholderValue?.isEmpty != false, "\(ctx): search field has no label/placeholder")
            if tag == "L" {
                let clearRecents = app.buttons.labelled("Clear recent searches")
                if clearRecents.waitForExistence(timeout: 1) {
                    clearRecents.tap()
                    field.tap()
                }
            }
            if !app.keyboards.firstMatch.exists { field.tap() }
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

            closeSearch(app, ctx)
            assertSearchFieldHidden(app, "\(ctx)-after-cancel")
            if tag == "L" {
                attachScreen("evidence-search-L-after-game-closed")
            }
            assertAtRest(app, layout: "coverFlow", baseline: baseline, context: "\(ctx)-after-cancel")

            if tag == "L" {
                // Re-open search to verify the recent search was saved.
                _ = pullToOpenSearch(app, "\(ctx)-reopen")
                let recent = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", query)).firstMatch
                XCTAssertTrue(recent.waitForExistence(timeout: 8), "\(ctx): recent search '\(query)' not listed")
                closeSearch(app, "\(ctx)-recent")
                assertSearchFieldHidden(app, "\(ctx)-after-recent-cancel")

                // Landscape search + cancel.
                XCUIDevice.shared.orientation = .landscapeLeft
                Thread.sleep(forTimeInterval: 0.8)
                let landField = pullToOpenSearch(app, "\(ctx)-land")
                if !app.keyboards.firstMatch.exists { landField.tap() }
                landField.typeText(query)
                XCTAssertTrue(results.waitForExistence(timeout: 10), "\(ctx)-land: no results")
                closeSearch(app, "\(ctx)-land")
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
        let field = searchField(app)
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
