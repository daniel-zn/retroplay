// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// Pull-down search contract: no Search button at rest, pulling down opens search (including
/// from a cover and in 1-to-2000-game libraries), short pulls and diagonal swipes keep it
/// hidden, search never appears by itself, and alerts from search results stay on top.
/// Return-from-game rest and Command-F are covered by `LibrarySearchUITests`; Cover Flow
/// relaunch centering is covered by `CoverFlowCaptionUITests`.
final class PullToSearchUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(_ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = extra + ["-retroplay.touchWithController", "YES", "-RetroPlayTitleGlitchFrame", "-1"]
        app.launchRetroPlay()
        return app
    }

    @MainActor
    private func waitForLibrary(_ app: XCUIApplication, _ context: String) {
        let settings = app.navigationBars.buttons["library.settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "\(context): no library top bar")
        XCTAssertTrue(waitFor("isHittable == true", settings, timeout: 10), "\(context): top bar not hittable")
        waitUntilStill(app.navigationBars.firstMatch, timeout: 3)
    }

    @MainActor
    private func visibleSearchField(_ app: XCUIApplication) -> XCUIElement? {
        let window = app.windows.firstMatch.frame
        let byID = app.descendants(matching: .any)["library.searchField"].firstMatch
        if byID.exists && byID.frame.height > 10 && byID.frame.intersects(window) {
            return byID
        }
        return app.searchFields.allElementsBoundByIndex.first {
            $0.exists && $0.frame.height > 10 && $0.frame.intersects(window)
        }
    }

    @MainActor
    private func assertSearchHidden(_ app: XCUIApplication, _ context: String) {
        if let field = visibleSearchField(app) {
            attachScreen("fail-search-shown-\(context)")
            XCTFail("\(context): search field visible when hidden expected: \(field.frame) hittable=\(field.isHittable)")
        }
    }

    @MainActor
    private func assertSearchShown(_ app: XCUIApplication, _ context: String) -> XCUIElement? {
        guard waitUntil(timeout: 5, {
            guard let field = self.visibleSearchField(app) else { return false }
            return field.isHittable && field.frame.height >= 28
        }), let field = visibleSearchField(app) else {
            attachScreen("fail-search-hidden-\(context)")
            XCTFail("\(context): search field did not appear fully shown")
            return nil
        }
        return field
    }

    @MainActor
    private func drag(_ app: XCUIApplication, from: CGVector, to: CGVector, velocity: XCUIGestureVelocity = .default, hold: TimeInterval = 0.05) {
        let w = app.windows.firstMatch
        w.coordinate(withNormalizedOffset: from)
            .press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: to), withVelocity: velocity, thenHoldForDuration: hold)
    }

    @MainActor
    private func openSearch(_ app: XCUIApplication, _ context: String) -> XCUIElement? {
        drag(app, from: CGVector(dx: 0.5, dy: 0.45), to: CGVector(dx: 0.5, dy: 0.78), velocity: .slow, hold: 0.15)
        return assertSearchShown(app, context)
    }

    @MainActor
    private func closeSearch(_ app: XCUIApplication, _ context: String) {
        let close = app.buttons["library.searchClose"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 3) && close.isHittable, "\(context): no Close button")
        close.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { self.visibleSearchField(app) == nil }, "\(context): search did not hide")
        waitUntilStill(app.navigationBars.firstMatch, timeout: 2)
    }

    @MainActor
    private func assertCentreCover(_ app: XCUIApplication, _ context: String) {
        let midX = app.windows.firstMatch.frame.midX
        let covers = app.buttons.allElementsBoundByIndex.filter { $0.label.contains(", ") && $0.frame.height > 60 }
        guard let centre = covers.min(by: { abs($0.frame.midX - midX) < abs($1.frame.midX - midX) }) else {
            return XCTFail("\(context): no centre cover")
        }
        XCTAssertEqual(centre.frame.midX, midX, accuracy: 2.0, "\(context): cover off-centre: \(centre.frame.midX) vs \(midX)")
    }

    /// No Search button exists at rest in Grid or Cover Flow, portrait or landscape.
    @MainActor
    func testNoSearchButtonAtRest() {
        for layout in ["coverFlow", "grid"] {
            for orientation in ["portrait", "landscape"] {
                XCUIDevice.shared.orientation = orientation == "landscape" ? .landscapeLeft : .portrait
                let app = launch(["-retroplay.libraryLayout", layout, "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"])
                waitForLibrary(app, "\(layout)-\(orientation)")
                let shown = app.buttons.matching(NSPredicate(format: "label ==[c] %@ OR identifier == %@", "Search", "library.search"))
                    .allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
                XCTAssertTrue(shown.isEmpty, "\(layout)-\(orientation): unexpected Search button(s): \(shown.map(\.identifier))")
                assertSearchHidden(app, "\(layout)-\(orientation)")
                app.terminate()
            }
        }
    }

    /// Sub-threshold pulls and diagonal swipes keep search hidden without launching a game;
    /// slow (from a cover) and fast pulls open search and Close returns to hidden.
    @MainActor
    func testPullGesturesAndThresholds() {
        for layout in ["coverFlow", "grid"] {
            for (tag, category) in [("L", "UICTContentSizeCategoryL"), ("AXXXL", "UICTContentSizeCategoryAccessibilityXXXL")] {
                for orientation in ["portrait", "landscape"] {
                    XCUIDevice.shared.orientation = orientation == "landscape" ? .landscapeLeft : .portrait
                    let ctx = "\(layout)-\(tag)-\(orientation)"
                    let app = launch(["-retroplay.libraryLayout", layout, "-UIPreferredContentSizeCategoryName", category])
                    waitForLibrary(app, ctx)
                    assertSearchHidden(app, "\(ctx)-rest")

                    drag(app, from: CGVector(dx: 0.5, dy: 0.45), to: CGVector(dx: 0.5, dy: 0.48), velocity: .slow, hold: 0.1)
                    waitUntilStill(app.navigationBars.firstMatch, timeout: 2)
                    XCTAssertFalse(app.buttons.labelled("Pause menu").exists, "\(ctx): sub-threshold pull launched a game")
                    assertSearchHidden(app, "\(ctx)-sub-threshold")

                    drag(app, from: CGVector(dx: 0.78, dy: 0.50), to: CGVector(dx: 0.22, dy: 0.58), velocity: .default, hold: 0.05)
                    waitUntilStill(app.navigationBars.firstMatch, timeout: 2)
                    XCTAssertFalse(app.buttons.labelled("Pause menu").exists, "\(ctx): diagonal swipe launched a game")
                    assertSearchHidden(app, "\(ctx)-diagonal")

                    let opened = openSearch(app, "\(ctx)-slow-pull")
                    XCTAssertFalse(app.buttons.labelled("Pause menu").exists, "\(ctx): pull on cover launched a game")
                    if opened != nil { closeSearch(app, "\(ctx)-slow-cancel") }

                    drag(app, from: CGVector(dx: 0.5, dy: 0.40), to: CGVector(dx: 0.5, dy: 0.85), velocity: .fast, hold: 0)
                    if assertSearchShown(app, "\(ctx)-fast-pull") != nil { closeSearch(app, "\(ctx)-fast-cancel") }

                    app.terminate()
                }
            }
        }
    }

    /// Search never appears by itself during save scan start/end, filter changes, deletion,
    /// or relaunch at AXXXL. (Rotation and game-return rest live in `LibrarySearchUITests`.)
    @MainActor
    func testNeverAppearsByItself() {
        for layout in ["coverFlow", "grid"] {
            let ctx = "never-\(layout)"
            let app = launch([
                "-retroplay.libraryLayout", layout,
                "-RetroPlayTestRoot", "PullSearch-\(layout)",
                "-RetroPlayTestRootReset", "YES",
                "-RetroPlayTestLibrarySize", "10",
                "-RetroPlaySmokeSaveScan", "YES",
            ])
            waitForLibrary(app, "\(ctx)-scan-start")
            assertSearchHidden(app, "\(ctx)-scan-start")

            let stop = app.buttons["library.stopFindingSaves"].firstMatch
            XCTAssertTrue(stop.waitForExistence(timeout: 5) && stop.isHittable, "\(ctx): no Stop button")
            stop.tap()
            XCTAssertTrue(stop.waitForNonExistence(timeout: 10), "\(ctx): scan did not stop")
            assertSearchHidden(app, "\(ctx)-scan-end")

            let filter = app.navigationBars.buttons["library.filter"].firstMatch
            for label in ["Super Nintendo", "All Games"] {
                XCTAssertTrue(waitFor("isHittable == true", filter, timeout: 5), "\(ctx): filter menu not hittable")
                filter.tap()
                let option = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", label)).firstMatch
                XCTAssertTrue(option.waitForExistence(timeout: 3), "\(ctx): no \(label) filter")
                option.tap()
                waitUntilStill(app.navigationBars.firstMatch, timeout: 2)
                assertSearchHidden(app, "\(ctx)-filter-\(label)")
            }

            let midX = app.windows.firstMatch.frame.midX
            let game = app.buttons.allElementsBoundByIndex
                .filter { $0.label.contains(", ") && $0.frame.height > 60 }
                .min(by: { abs($0.frame.midX - midX) < abs($1.frame.midX - midX) })
            XCTAssertNotNil(game, "\(ctx): no game to delete")
            game?.press(forDuration: 1.0)
            let deleteBtn = app.buttons.labelled("Delete")
            XCTAssertTrue(deleteBtn.waitForExistence(timeout: 5), "\(ctx): no Delete action")
            deleteBtn.tap()
            let confirm = app.alerts.buttons.labelled("Delete")
            XCTAssertTrue(confirm.waitForExistence(timeout: 5), "\(ctx): no Delete confirm")
            confirm.tap()
            waitUntilStill(app.navigationBars.firstMatch, timeout: 2)
            assertSearchHidden(app, "\(ctx)-after-delete")
            app.terminate()

            let large = launch([
                "-retroplay.libraryLayout", layout,
                "-RetroPlayTestRoot", "PullSearch-\(layout)",
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
            ])
            waitForLibrary(large, "\(ctx)-axxxl")
            assertSearchHidden(large, "\(ctx)-axxxl")
            large.terminate()
        }
    }

    /// Pull-to-search opens and shows the keyboard in 1-, 10-, and 2,000-game libraries.
    @MainActor
    func testLibrarySizesAndKeyboard() {
        for count in [1, 10, 2000] {
            for layout in ["coverFlow", "grid"] {
                let ctx = "size-\(count)-\(layout)"
                let app = launch([
                    "-retroplay.libraryLayout", layout,
                    "-RetroPlayTestRoot", "PullSize-\(count)",
                    "-RetroPlayTestRootReset", layout == "coverFlow" ? "YES" : "NO",
                    "-RetroPlayTestLibrarySize", "\(count)",
                ])
                waitForLibrary(app, ctx)
                assertSearchHidden(app, "\(ctx)-rest")
                if let field = openSearch(app, "\(ctx)-pull") {
                    if !app.keyboards.firstMatch.exists { field.tap() }
                    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "\(ctx): keyboard did not appear")
                    closeSearch(app, "\(ctx)-cancel")
                    if layout == "coverFlow" { assertCentreCover(app, "\(ctx)-after-cancel") }
                }
                app.terminate()
            }
        }
    }

    /// Repeated rotation and relaunch in both layouts keep search hidden (and Cover Flow centred).
    @MainActor
    func testRepeatedRotationAndRelaunch() {
        for layout in ["coverFlow", "grid"] {
            let app = launch([
                "-retroplay.libraryLayout", layout,
                "-RetroPlayTestRoot", "PullRepeat-\(layout)",
                "-RetroPlayTestRootReset", "YES",
                "-RetroPlayTestLibrarySize", "10",
            ])
            waitForLibrary(app, "rot-\(layout)")
            for i in 1...6 {
                XCUIDevice.shared.orientation = i.isMultiple(of: 2) ? .portrait : .landscapeLeft
                waitUntilStill(app.navigationBars.firstMatch, timeout: 3)
                assertSearchHidden(app, "rot-\(layout)-\(i)")
                if layout == "coverFlow" { assertCentreCover(app, "rot-\(layout)-\(i)") }
            }
            XCUIDevice.shared.orientation = .portrait
            app.terminate()

            for i in 1...6 {
                let again = launch(["-retroplay.libraryLayout", layout, "-RetroPlayTestRoot", "PullRepeat-\(layout)"])
                waitForLibrary(again, "relaunch-\(layout)-\(i)")
                assertSearchHidden(again, "relaunch-\(layout)-\(i)")
                if layout == "coverFlow" { assertCentreCover(again, "relaunch-\(layout)-\(i)") }
                again.terminate()
            }
        }
    }

    /// Missing-game and delete alerts triggered from search results stay on top of search
    /// without dismissing it, for both touch and controller.
    @MainActor
    func testAlertsFromSearchResults() {
        verifySearchAlerts(layout: "coverFlow", root: "PullSearchAlertsTouch", controller: false)
        verifySearchAlerts(layout: "grid", root: "PullSearchAlertsCtrl", controller: true)
    }

    @MainActor
    private func verifySearchAlerts(layout: String, root: String, controller: Bool) {
        let app = XCUIApplication()
        app.launchArguments = [
            "-retroplay.libraryLayout", layout,
            "-RetroPlayTitleGlitchFrame", "-1",
            "-RetroPlayTestRoot", root,
            "-RetroPlayTestRootReset", "YES",
            "-RetroPlayTestLibrarySize", "4",
            "-RetroPlayTestDeleteFirstROM", "YES",
            controller ? "-RetroPlayTestVirtualController" : "-RetroPlayTestNoController", "YES",
        ]
        if !controller { app.launchArguments.append(contentsOf: ["-retroplay.touchWithController", "YES"]) }
        app.launchRetroPlay()
        let vc = controller ? VirtualControllerTestDriver(app: app) : nil
        defer {
            vc?.disconnect()
            app.terminate()
        }
        if let vc { XCTAssertTrue(vc.waitUntilConnected(timeout: 20), "virtual controller did not connect") }

        let tag = controller ? "ctrl" : "touch"
        waitForLibrary(app, "alerts-\(tag)")
        guard let field = openSearch(app, "alerts-\(tag)-open") else { return }
        if !app.keyboards.firstMatch.exists { field.tap() }
        field.typeText("0000")
        let missingTile = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "0000")).firstMatch
        XCTAssertTrue(missingTile.waitForExistence(timeout: 5), "\(tag): missing game result not found")

        // Missing-game alert over search.
        missingTile.tap()
        let surface = controller
            ? app.descendants(matching: .any)["controllerAlert"].firstMatch
            : app.alerts["Game File Missing"].firstMatch
        let missingShown = surface.waitForExistence(timeout: 5)
        XCTAssertTrue(missingShown, "\(tag): missing-game alert did not appear over search")
        XCTAssertNotNil(visibleSearchField(app), "\(tag): search dismissed for missing-game alert")
        if missingShown {
            if let vc {
                XCTAssertTrue(vc.waitForField("ctx", equals: "alert"), "\(tag): alert card did not claim scope")
                _ = vc.send("b")
            } else {
                surface.buttons["OK"].tap()
            }
            XCTAssertTrue(surface.waitForNonExistence(timeout: 5), "\(tag): missing-game alert did not dismiss")
            XCTAssertNotNil(visibleSearchField(app), "\(tag): search missing after dismissing alert")
        }

        // Delete confirmation over search.
        XCTAssertTrue(missingTile.waitForExistence(timeout: 5))
        missingTile.press(forDuration: 1.0)
        let deleteAction = app.buttons.labelled("Delete")
        XCTAssertTrue(deleteAction.waitForExistence(timeout: 5), "\(tag): no Delete action on search result")
        deleteAction.tap()
        let deleteSurface = controller
            ? app.descendants(matching: .any)["controllerAlert"].firstMatch
            : app.alerts["Delete Game?"].firstMatch
        let deleteShown = deleteSurface.waitForExistence(timeout: 5)
        XCTAssertTrue(deleteShown, "\(tag): delete alert did not appear over search")
        XCTAssertNotNil(visibleSearchField(app), "\(tag): search dismissed for delete alert")
        if deleteShown {
            if let vc {
                XCTAssertTrue(vc.waitForField("ctx", equals: "alert"))
                _ = vc.send("b")
            } else {
                deleteSurface.buttons["Delete"].tap()
                XCTAssertTrue(missingTile.waitForNonExistence(timeout: 5), "\(tag): deleted game stayed in results")
            }
            XCTAssertTrue(deleteSurface.waitForNonExistence(timeout: 5), "\(tag): delete alert did not dismiss")
            XCTAssertNotNil(visibleSearchField(app), "\(tag): search dismissed after delete alert")
        }
        closeSearch(app, "alerts-\(tag)-cleanup")
    }
}
