// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// The library's search bar is always either fully hidden or fully shown — never stuck partly
/// revealed — across Cover Flow, the vertical grid (full and short), rotation, system filter
/// switches, opening and quitting a game, an empty library, fast/interrupted swipes, keyboard
/// dismissal, and large Dynamic Type sizes.
final class LibrarySearchBarStateUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    private struct BarState: Equatable {
        let barFrame: CGRect
        let fieldExists: Bool
        let fieldHittable: Bool
        let fieldFrame: CGRect

        var description: String {
            let b = String(format: "(%.1f,%.1f %.1fx%.1f)", barFrame.minX, barFrame.minY, barFrame.width, barFrame.height)
            let f = fieldExists
                ? String(format: "(%.1f,%.1f %.1fx%.1f hittable=%@)", fieldFrame.minX, fieldFrame.minY, fieldFrame.width, fieldFrame.height, fieldHittable ? "Y" : "N")
                : "none"
            return "bar=\(b) field=\(f)"
        }
    }

    private struct Baseline {
        let restBarHeight: CGFloat
        let revealedBarHeight: CGFloat
        let fullFieldHeight: CGFloat
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launchRetroPlay()
        return app
    }

    @MainActor
    private func waitForLibrary(_ app: XCUIApplication, _ context: String, expectGames: Bool = true) {
        let settings = app.navigationBars.buttons["library.settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "\(context): no library")
        if expectGames {
            let game = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", ", ")).firstMatch
            XCTAssertTrue(game.waitForExistence(timeout: 20), "\(context): no game shows")
        }
        XCTAssertTrue(waitFor("isHittable == true", settings, timeout: 15), "\(context): top bar didn't settle")
        waitUntilStill(app.navigationBars.firstMatch, timeout: 3)
    }

    @MainActor
    private func snapshot(_ app: XCUIApplication) -> BarState {
        let bar = app.navigationBars.firstMatch
        let field = app.searchFields.firstMatch
        let barFrame = bar.exists ? ((try? bar.snapshot())?.frame ?? .zero) : .zero
        let fieldSnap = field.exists ? (try? field.snapshot()) : nil
        let fieldFrame = fieldSnap?.frame ?? .zero
        let fieldExists = fieldSnap != nil && fieldFrame.width > 0
        let fieldHittable = fieldExists ? field.isHittable : false
        return BarState(
            barFrame: barFrame,
            fieldExists: fieldExists,
            fieldHittable: fieldHittable,
            fieldFrame: fieldFrame
        )
    }

    @MainActor
    private func settledState(_ app: XCUIApplication) -> BarState {
        let deadline = Date().addingTimeInterval(3.0)
        var last = snapshot(app)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
            let now = snapshot(app)
            if now == last { return now }
            last = now
        }
        return last
    }

    @MainActor
    private func drag(
        _ app: XCUIApplication,
        from: CGVector,
        to: CGVector,
        velocity: XCUIGestureVelocity = .default,
        holdBefore: TimeInterval = 0.02,
        holdAfter: TimeInterval = 0.02
    ) {
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: from)
            .press(forDuration: holdBefore,
                   thenDragTo: window.coordinate(withNormalizedOffset: to),
                   withVelocity: velocity,
                   thenHoldForDuration: holdAfter)
    }

    @MainActor
    private func dragY(
        _ app: XCUIApplication,
        from y0: CGFloat,
        to y1: CGFloat,
        speed: CGFloat = 1200,
        holdAfter: TimeInterval = 0.02
    ) {
        drag(app,
             from: CGVector(dx: 0.5, dy: y0),
             to: CGVector(dx: 0.5, dy: y1),
             velocity: XCUIGestureVelocity(rawValue: speed),
             holdBefore: 0.02,
             holdAfter: holdAfter)
    }

    /// Measures the bar's height at rest (search hidden) and with search fully revealed.
    @MainActor
    private func measureBaseline(_ app: XCUIApplication, _ context: String) -> Baseline? {
        let rest = settledState(app)
        print("[search-state] \(context) baseline-rest: \(rest.description)")
        guard rest.barFrame.height > 40 else {
            XCTFail("\(context): invalid rest bar frame \(rest.description)")
            return nil
        }

        // Pull down cleanly to reveal the search bar fully.
        drag(app,
             from: CGVector(dx: 0.5, dy: 0.40),
             to: CGVector(dx: 0.5, dy: 0.80),
             velocity: .slow,
             holdBefore: 0.05,
             holdAfter: 0.2)
        let revealed = settledState(app)
        print("[search-state] \(context) baseline-revealed: \(revealed.description)")

        guard revealed.fieldExists, revealed.fieldHittable, revealed.fieldFrame.height >= 28,
              revealed.barFrame.height > rest.barFrame.height + 20 else {
            attachScreen("search-baseline-fail-\(context)")
            XCTFail("\(context): couldn't establish revealed baseline: rest=\(rest.description) revealed=\(revealed.description)")
            return nil
        }

        // Push back up just enough to hide search without scrolling far down into a tall grid.
        returnToRest(app, restBarHeight: rest.barFrame.height)

        return Baseline(
            restBarHeight: rest.barFrame.height,
            revealedBarHeight: revealed.barFrame.height,
            fullFieldHeight: revealed.fieldFrame.height
        )
    }

    /// Best-effort return to the large-title resting state (`barH ≈ restBarHeight`, search hidden)
    /// so subsequent drags start from rest rather than already scrolled down / collapsed.
    @MainActor
    private func returnToRest(_ app: XCUIApplication, restBarHeight: CGFloat) {
        for _ in 0..<3 {
            let state = settledState(app)
            if abs(state.barFrame.height - restBarHeight) <= 3.0 && !state.fieldHittable {
                return
            }
            if state.barFrame.height > restBarHeight + 3.0 {
                // Search is shown (or partly shown): gentle drag up to hide it without overshooting into collapse.
                dragY(app, from: 0.62, to: 0.46, speed: 400, holdAfter: 0.1)
            } else {
                // Large title is collapsed (scrolled down): drag down smoothly to reach the top.
                dragY(app, from: 0.35, to: 0.72, speed: 900, holdAfter: 0.1)
            }
        }
        _ = settledState(app)
    }

    /// Verifies the settled search bar is strictly either fully hidden (at rest or collapsed)
    /// or fully shown, never stuck partly revealed ("down just a bit").
    @MainActor
    private func assertBinarySearchState(
        _ app: XCUIApplication,
        baseline: Baseline,
        context: String,
        expectHidden: Bool = false
    ) {
        let state = settledState(app)
        let barH = state.barFrame.height
        let fieldH = state.fieldFrame.height

        // Hidden: bar is at or below rest height (rest or collapsed) and search field has no visible height.
        let isHidden = barH <= baseline.restBarHeight + 3.0
            && (!state.fieldExists || fieldH <= 1.0 || !state.fieldHittable && fieldH <= 1.0)

        // Fully shown: bar is at full revealed height and search field is hittable at full height.
        let isFullyShown = abs(barH - baseline.revealedBarHeight) <= 4.0
            && state.fieldExists
            && state.fieldHittable
            && fieldH >= baseline.fullFieldHeight - 3.0

        print("[search-state] \(context): \(state.description) | restH=\(String(format: "%.1f", baseline.restBarHeight)) revH=\(String(format: "%.1f", baseline.revealedBarHeight)) fieldFullH=\(String(format: "%.1f", baseline.fullFieldHeight)) => hidden=\(isHidden) shown=\(isFullyShown)")

        if expectHidden {
            if !isHidden {
                attachScreen("search-not-hidden-\(context)")
                XCTFail("\(context): expected search hidden, got \(state.description) (restH=\(baseline.restBarHeight), revH=\(baseline.revealedBarHeight))")
            }
        } else if !(isHidden || isFullyShown) {
            attachScreen("search-half-open-\(context)")
            XCTFail("\(context): search bar stuck partly revealed! \(state.description) (restH=\(baseline.restBarHeight), revH=\(baseline.revealedBarHeight), fullFieldH=\(baseline.fullFieldHeight))")
        }
    }

    /// Cover Flow swipes up, partial pulls, and interrupted flicks never leave the search bar partly revealed at standard or large Dynamic Type.
    @MainActor
    func testCoverFlowSearchBarNeverSticksHalfOpen() {
        for (sizeTag, category) in [
            ("L", "UICTContentSizeCategoryL"),
            ("XXXL", "UICTContentSizeCategoryXXXL"),
            ("AXL", "UICTContentSizeCategoryAccessibilityXL"),
        ] {
            let app = launch([
                "-UIPreferredContentSizeCategoryName", category,
                "-retroplay.libraryLayout", "coverFlow",
                "-RetroPlayTestRoot", "search-cf-\(sizeTag)",
                "-RetroPlayTestRootReset", "YES",
                "-RetroPlayTestLibrarySize", "12",
            ])
            defer { app.terminate() }
            let prefix = "cf-\(sizeTag)"
            waitForLibrary(app, prefix)
            guard let base = measureBaseline(app, prefix) else { continue }
            assertBinarySearchState(app, baseline: base, context: "\(prefix)-initial-rest")

            // 1. Swipes up from rest at slow, medium, fast, very fast, and diagonal speeds.
            for (tag, speed) in [("slow", 450.0), ("med", 1400.0), ("fast", 3500.0), ("vfast", 6000.0)] {
                dragY(app, from: 0.72, to: 0.20, speed: speed, holdAfter: 0)
                assertBinarySearchState(app, baseline: base, context: "\(prefix)-up-from-rest-\(tag)", expectHidden: true)
            }
            // Diagonal swipe up-left (swiping covers while nudging up).
            drag(app, from: CGVector(dx: 0.75, dy: 0.65), to: CGVector(dx: 0.25, dy: 0.30),
                 velocity: XCUIGestureVelocity(rawValue: 2200), holdBefore: 0.01, holdAfter: 0)
            assertBinarySearchState(app, baseline: base, context: "\(prefix)-diagonal-up-left", expectHidden: true)

            // 2. Partial pulls down from rest (short drags) released slowly and quickly.
            for (tag, delta, speed, hold) in [
                ("tiny-slow", 0.05, 300.0, 0.15),
                ("small-slow", 0.08, 300.0, 0.15),
                ("mid-slow", 0.12, 350.0, 0.15),
                ("small-fast", 0.09, 2500.0, 0.0),
                ("mid-fast", 0.14, 3000.0, 0.0),
            ] {
                returnToRest(app, restBarHeight: base.restBarHeight)
                dragY(app, from: 0.40, to: 0.40 + delta, speed: speed, holdAfter: hold)
                assertBinarySearchState(app, baseline: base, context: "\(prefix)-partial-pull-\(tag)")
            }

            // 3. Reveal search, then push up at several speeds and distances.
            for (tag, toY, speed, hold, mustHide) in [
                ("short-slow", 0.52, 350.0, 0.15, false),
                ("med-slow", 0.40, 450.0, 0.15, true),
                ("full-med", 0.22, 1600.0, 0.0, true),
                ("full-fast", 0.18, 4500.0, 0.0, true),
                ("full-vfast", 0.15, 6500.0, 0.0, true),
            ] {
                drag(app, from: CGVector(dx: 0.5, dy: 0.40), to: CGVector(dx: 0.5, dy: 0.78),
                     velocity: .slow, holdBefore: 0.04, holdAfter: 0.15)
                _ = settledState(app)
                dragY(app, from: 0.65, to: toY, speed: speed, holdAfter: hold)
                assertBinarySearchState(app, baseline: base, context: "\(prefix)-hide-up-\(tag)", expectHidden: mustHide)
            }

            // 4. Rapid interrupted flicks (down then immediate up, up then immediate up).
            returnToRest(app, restBarHeight: base.restBarHeight)
            dragY(app, from: 0.35, to: 0.75, speed: 4500, holdAfter: 0)
            dragY(app, from: 0.75, to: 0.20, speed: 5000, holdAfter: 0)
            assertBinarySearchState(app, baseline: base, context: "\(prefix)-interrupt-down-up", expectHidden: true)

            dragY(app, from: 0.75, to: 0.18, speed: 5500, holdAfter: 0)
            dragY(app, from: 0.65, to: 0.30, speed: 1200, holdAfter: 0)
            assertBinarySearchState(app, baseline: base, context: "\(prefix)-interrupt-up-up", expectHidden: true)
        }
    }

    /// Vertical grid swipes up, partial pulls, and flicks (in full, medium, and short libraries) never leave the search bar partly revealed or stuck open at standard or large Dynamic Type.
    @MainActor
    func testGridSearchBarNeverSticksHalfOpen() {
        for (sizeTag, category, count) in [
            ("L-full", "UICTContentSizeCategoryL", 24),
            ("L-med", "UICTContentSizeCategoryL", 9),
            ("L-short", "UICTContentSizeCategoryL", 2),
            ("AXL-full", "UICTContentSizeCategoryAccessibilityXL", 24),
            ("AXL-med", "UICTContentSizeCategoryAccessibilityXL", 4),
            ("AXL-short", "UICTContentSizeCategoryAccessibilityXL", 2),
        ] {
            let app = launch([
                "-UIPreferredContentSizeCategoryName", category,
                "-retroplay.libraryLayout", "grid",
                "-RetroPlayTestRoot", "search-grid-\(sizeTag)",
                "-RetroPlayTestRootReset", "YES",
                "-RetroPlayTestLibrarySize", "\(count)",
            ])
            defer { app.terminate() }
            let prefix = "grid-\(sizeTag)"
            waitForLibrary(app, prefix)
            guard let base = measureBaseline(app, prefix) else { continue }
            assertBinarySearchState(app, baseline: base, context: "\(prefix)-initial-rest")

            // 1. Swipes up from rest (slow, medium, fast).
            for (tag, speed) in [("slow", 450.0), ("med", 1400.0), ("fast", 4000.0)] {
                returnToRest(app, restBarHeight: base.restBarHeight)
                dragY(app, from: 0.72, to: 0.22, speed: speed, holdAfter: 0)
                assertBinarySearchState(app, baseline: base, context: "\(prefix)-up-from-rest-\(tag)", expectHidden: true)
            }

            // 2. Partial pulls down from rest released slowly and quickly.
            for (tag, delta, speed, hold) in [
                ("tiny-slow", 0.05, 300.0, 0.15),
                ("small-slow", 0.08, 300.0, 0.15),
                ("mid-slow", 0.12, 350.0, 0.15),
                ("small-fast", 0.09, 2500.0, 0.0),
            ] {
                returnToRest(app, restBarHeight: base.restBarHeight)
                dragY(app, from: 0.40, to: 0.40 + delta, speed: speed, holdAfter: hold)
                assertBinarySearchState(app, baseline: base, context: "\(prefix)-partial-pull-\(tag)")
            }

            // 3. Reveal search, then swipe up at several speeds and distances.
            for (tag, toY, speed, hold, mustHide) in [
                ("short-slow", 0.56, 300.0, 0.15, false),
                ("med-slow", 0.45, 450.0, 0.15, true),
                ("full-fast", 0.20, 4500.0, 0.0, true),
            ] {
                drag(app, from: CGVector(dx: 0.5, dy: 0.35), to: CGVector(dx: 0.5, dy: 0.82),
                     velocity: .slow, holdBefore: 0.04, holdAfter: 0.15)
                _ = settledState(app)
                dragY(app, from: 0.65, to: toY, speed: speed, holdAfter: hold)
                assertBinarySearchState(app, baseline: base, context: "\(prefix)-hide-up-\(tag)", expectHidden: mustHide)
            }

            // 4. Rapid interrupted flicks down then up.
            returnToRest(app, restBarHeight: base.restBarHeight)
            dragY(app, from: 0.35, to: 0.78, speed: 4500, holdAfter: 0)
            dragY(app, from: 0.75, to: 0.22, speed: 5000, holdAfter: 0)
            assertBinarySearchState(app, baseline: base, context: "\(prefix)-interrupt-down-up", expectHidden: true)
        }
    }

    /// Rotation, system filter switching, keyboard dismissal, opening/quitting a game, and an empty library never leave the search bar partly revealed at large Dynamic Type.
    @MainActor
    func testSearchBarNeverSticksHalfOpenAcrossTransitions() {
        let category = "UICTContentSizeCategoryAccessibilityXL"

        // 1. Empty library at standard and large Dynamic Type.
        for (sizeTag, emptyCategory) in [
            ("L", "UICTContentSizeCategoryL"),
            ("AXL", category),
        ] {
            let app = launch([
                "-UIPreferredContentSizeCategoryName", emptyCategory,
                "-RetroPlayTestRoot", "search-empty-\(sizeTag)",
                "-RetroPlayTestRootReset", "YES",
            ])
            defer { app.terminate() }
            let tag = "empty-\(sizeTag)"
            waitForLibrary(app, tag, expectGames: false)
            if let base = measureBaseline(app, tag) {
                returnToRest(app, restBarHeight: base.restBarHeight)
                dragY(app, from: 0.40, to: 0.49, speed: 300, holdAfter: 0.15)
                assertBinarySearchState(app, baseline: base, context: "\(tag)-partial-pull")
                dragY(app, from: 0.72, to: 0.20, speed: 4000, holdAfter: 0)
                assertBinarySearchState(app, baseline: base, context: "\(tag)-fast-up", expectHidden: true)
                returnToRest(app, restBarHeight: base.restBarHeight)
                dragY(app, from: 0.35, to: 0.75, speed: 4000, holdAfter: 0)
                dragY(app, from: 0.75, to: 0.20, speed: 4500, holdAfter: 0)
                assertBinarySearchState(app, baseline: base, context: "\(tag)-interrupt-down-up", expectHidden: true)
            }
        }

        // 2. Transitions in both layouts (using real linked games so launching & quitting a game works).
        for layout in ["coverFlow", "grid"] {
            let app = launch([
                "-UIPreferredContentSizeCategoryName", category,
                "-retroplay.libraryLayout", layout,
                "-retroplay.touchWithController", "YES",
            ])
            defer { app.terminate() }
            let prefix = "trans-\(layout)"
            waitForLibrary(app, prefix)
            guard let base = measureBaseline(app, prefix) else { continue }

            // 2a. Rotation: portrait -> landscape -> portrait, both from rest and with search shown.
            XCUIDevice.shared.orientation = .landscapeLeft
            _ = settledState(app)
            XCUIDevice.shared.orientation = .portrait
            assertBinarySearchState(app, baseline: base, context: "\(prefix)-after-rotate-from-rest")
            dragY(app, from: 0.72, to: 0.20, speed: 4000, holdAfter: 0)
            assertBinarySearchState(app, baseline: base, context: "\(prefix)-up-after-rotate", expectHidden: true)

            // Reveal search, rotate to landscape and back.
            returnToRest(app, restBarHeight: base.restBarHeight)
            drag(app, from: CGVector(dx: 0.5, dy: 0.40), to: CGVector(dx: 0.5, dy: 0.80),
                 velocity: .slow, holdBefore: 0.04, holdAfter: 0.15)
            _ = settledState(app)
            XCUIDevice.shared.orientation = .landscapeLeft
            _ = settledState(app)
            XCUIDevice.shared.orientation = .portrait
            assertBinarySearchState(app, baseline: base, context: "\(prefix)-after-rotate-from-search")
            dragY(app, from: 0.72, to: 0.20, speed: 3500, holdAfter: 0)
            assertBinarySearchState(app, baseline: base, context: "\(prefix)-up-after-rotate-from-search", expectHidden: true)

            // 2b. Dismiss keyboard & cancel search.
            returnToRest(app, restBarHeight: base.restBarHeight)
            drag(app, from: CGVector(dx: 0.5, dy: 0.40), to: CGVector(dx: 0.5, dy: 0.80),
                 velocity: .slow, holdBefore: 0.04, holdAfter: 0.15)
            let field = app.searchFields.firstMatch
            if field.waitForExistence(timeout: 5) && field.isHittable {
                field.tap()
                app.typeText("a")
                // Swipe down on results to dismiss keyboard.
                drag(app, from: CGVector(dx: 0.5, dy: 0.35), to: CGVector(dx: 0.5, dy: 0.75),
                     velocity: .slow, holdBefore: 0.04, holdAfter: 0.15)
                let cancel = app.buttons.matching(NSPredicate(format: "label ==[c] %@ OR label ==[c] %@", "Cancel", "Close")).firstMatch
                if cancel.waitForExistence(timeout: 5) && cancel.isHittable {
                    cancel.tap()
                }
            }
            assertBinarySearchState(app, baseline: base, context: "\(prefix)-after-search-dismiss")
            dragY(app, from: 0.72, to: 0.20, speed: 4000, holdAfter: 0)
            assertBinarySearchState(app, baseline: base, context: "\(prefix)-up-after-search-dismiss", expectHidden: true)

            // 2c. Switching system filter.
            let filterBtn = app.navigationBars.buttons["library.filter"].firstMatch
            if filterBtn.waitForExistence(timeout: 5) && filterBtn.isHittable {
                filterBtn.tap()
                // Tap a system option (any toggle/button in the menu that isn't All Games).
                let allGames = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Game Boy Advance")).firstMatch
                let nes = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Nintendo Entertainment System")).firstMatch
                let target = allGames.waitForExistence(timeout: 3) ? allGames : nes
                if target.exists && target.isHittable {
                    target.tap()
                    assertBinarySearchState(app, baseline: base, context: "\(prefix)-after-filter-switch")
                    dragY(app, from: 0.72, to: 0.20, speed: 3500, holdAfter: 0)
                    assertBinarySearchState(app, baseline: base, context: "\(prefix)-up-after-filter-switch", expectHidden: true)
                    // Switch back to All Games.
                    filterBtn.tap()
                    let backAll = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "All Games")).firstMatch
                    if backAll.waitForExistence(timeout: 3) && backAll.isHittable {
                        backAll.tap()
                        assertBinarySearchState(app, baseline: base, context: "\(prefix)-after-filter-all")
                    }
                } else {
                    // Dismiss menu if system wasn't found.
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
                }
            }

            // 2d. Open and quit a game (with search revealed, then return to library).
            returnToRest(app, restBarHeight: base.restBarHeight)
            drag(app, from: CGVector(dx: 0.5, dy: 0.40), to: CGVector(dx: 0.5, dy: 0.80),
                 velocity: .slow, holdBefore: 0.04, holdAfter: 0.15)
            _ = settledState(app)
            let firstGame = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", ", ")).firstMatch
            if firstGame.waitForExistence(timeout: 10) && firstGame.isHittable {
                firstGame.tap()
                let pauseBtn = app.buttons.labelled("Pause Menu")
                if pauseBtn.waitForExistence(timeout: 20) {
                    pauseBtn.tap()
                    let quitBtn = app.buttons.labelled("Quit Game")
                    if !quitBtn.waitForExistence(timeout: 5) || !quitBtn.isHittable {
                        app.swipeUp()
                    }
                    if quitBtn.waitForExistence(timeout: 5) && quitBtn.isHittable {
                        quitBtn.tap()
                        waitForLibrary(app, "\(prefix)-after-quit")
                        assertBinarySearchState(app, baseline: base, context: "\(prefix)-after-game-quit")
                        dragY(app, from: 0.72, to: 0.20, speed: 4000, holdAfter: 0)
                        assertBinarySearchState(app, baseline: base, context: "\(prefix)-up-after-game-quit", expectHidden: true)
                    }
                }
            }
        }
    }
}
