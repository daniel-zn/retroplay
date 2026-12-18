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
    @discardableResult
    private func assertBinarySearchState(
        _ app: XCUIApplication,
        baseline: Baseline,
        context: String,
        expectHidden: Bool = false
    ) -> Bool {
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
        return isFullyShown
    }

    /// Measures landscape rest (search hidden) and revealed baselines whether the screen arrived
    /// with search hidden (cold launch) or revealed (portrait-to-landscape rotation).
    @MainActor
    private func measureLandscapeBaseline(_ app: XCUIApplication, _ context: String) -> Baseline? {
        let initial = settledState(app)
        print("[search-state] \(context) landscape-initial: \(initial.description)")
        guard initial.barFrame.height > 30 else {
            XCTFail("\(context): invalid initial landscape bar frame \(initial.description)")
            return nil
        }

        let rest: BarState
        let revealed: BarState
        if initial.fieldExists && initial.fieldHittable && initial.fieldFrame.height >= 28 {
            revealed = initial
            // Gentle push up hides the 54pt drawer without scrolling far down into a tall grid.
            dragY(app, from: 0.65, to: 0.45, speed: 400, holdAfter: 0.1)
            let firstUp = settledState(app)
            if firstUp.fieldHittable || firstUp.fieldFrame.height > 1.0 {
                dragY(app, from: 0.72, to: 0.35, speed: 500, holdAfter: 0.1)
                rest = settledState(app)
            } else {
                rest = firstUp
            }
            print("[search-state] \(context) landscape-rest-after-up: \(rest.description)")
        } else {
            rest = initial
            drag(app,
                 from: CGVector(dx: 0.5, dy: 0.35),
                 to: CGVector(dx: 0.5, dy: 0.85),
                 velocity: .slow,
                 holdBefore: 0.05,
                 holdAfter: 0.2)
            revealed = settledState(app)
            print("[search-state] \(context) landscape-revealed: \(revealed.description)")
            dragY(app, from: 0.65, to: 0.45, speed: 400, holdAfter: 0.1)
            _ = settledState(app)
        }

        guard !rest.fieldHittable, rest.fieldFrame.height <= 1.0,
              revealed.fieldExists, revealed.fieldHittable, revealed.fieldFrame.height >= 28,
              revealed.barFrame.height > rest.barFrame.height + 20 else {
            attachScreen("search-baseline-fail-\(context)")
            XCTFail("\(context): couldn't establish landscape baseline: rest=\(rest.description) revealed=\(revealed.description)")
            return nil
        }

        return Baseline(
            restBarHeight: rest.barFrame.height,
            revealedBarHeight: revealed.barFrame.height,
            fullFieldHeight: revealed.fieldFrame.height
        )
    }

    /// Landscape Cover Flow and Grid never leave the search bar partly revealed after rotation, cold launch, partial slow pulls, pushes up, or cancelling active search across Dynamic Type sizes.
    @MainActor
    func testLandscapeCoverFlowSearchBarNeverSticksHalfOpen() {
        // 1. Portrait -> landscape rotation on Cover Flow with the real test library (includes
        //    PSP box art) across L, XXXL, and AXL Dynamic Type.
        for (sizeTag, category) in [
            ("L", "UICTContentSizeCategoryL"),
            ("XXXL", "UICTContentSizeCategoryXXXL"),
            ("AXL", "UICTContentSizeCategoryAccessibilityXL"),
        ] {
            XCUIDevice.shared.orientation = .portrait
            let app = launch([
                "-UIPreferredContentSizeCategoryName", category,
                "-retroplay.libraryLayout", "coverFlow",
            ])
            let prefix = "cf-land-\(sizeTag)"
            waitForLibrary(app, "\(prefix)-portrait")

            XCUIDevice.shared.orientation = .landscapeLeft
            waitForLibrary(app, "\(prefix)-rotated")
            let afterRotate = settledState(app)

            guard let baseline = measureLandscapeBaseline(app, prefix) else {
                app.terminate()
                continue
            }

            let drawerHeight = baseline.revealedBarHeight - baseline.restBarHeight
            print("[search-state] \(prefix) drawerHeight=\(String(format: "%.1f", drawerHeight)) fieldFullH=\(String(format: "%.1f", baseline.fullFieldHeight))")
            XCTAssertGreaterThanOrEqual(baseline.fullFieldHeight, 40, "\(prefix): full search field unexpectedly short: \(baseline.fullFieldHeight)")
            XCTAssertGreaterThanOrEqual(drawerHeight, baseline.fullFieldHeight, "\(prefix): drawerHeight (\(drawerHeight)) < fieldFullH (\(baseline.fullFieldHeight))")

            // State immediately after rotation must itself be strictly binary.
            let rotHidden = afterRotate.barFrame.height <= baseline.restBarHeight + 3.0 && afterRotate.fieldFrame.height <= 1.0
            let rotShown = abs(afterRotate.barFrame.height - baseline.revealedBarHeight) <= 4.0
                && afterRotate.fieldExists && afterRotate.fieldHittable
                && afterRotate.fieldFrame.height >= baseline.fullFieldHeight - 3.0
            XCTAssertTrue(rotHidden || rotShown, "\(prefix)-after-rotate: search bar stuck partly revealed! \(afterRotate.description)")

            // Swipes up from rest stay hidden.
            dragY(app, from: 0.78, to: 0.20, speed: 600, holdAfter: 0.05)
            assertBinarySearchState(app, baseline: baseline, context: "\(prefix)-up-slow", expectHidden: true)
            dragY(app, from: 0.78, to: 0.15, speed: 3000, holdAfter: 0.0)
            assertBinarySearchState(app, baseline: baseline, context: "\(prefix)-up-fast", expectHidden: true)

            // Partial pulls down in landscape must settle strictly binary.
            let partialPulls: [(String, CGFloat, CGFloat, CGFloat)] = [
                ("pull-nano-slow", 0.35, 0.40, 250),
                ("pull-micro-slow", 0.35, 0.43, 300),
                ("pull-tiny-slow", 0.35, 0.48, 300),
                ("pull-small-slow", 0.35, 0.56, 350),
                ("pull-mid-slow", 0.35, 0.66, 400),
                ("pull-mid-fast", 0.35, 0.66, 1800),
            ]
            var sawPartialSnapOpen = false
            for (name, y0, y1, speed) in partialPulls {
                dragY(app, from: 0.78, to: 0.20, speed: 900, holdAfter: 0.05)
                dragY(app, from: y0, to: y1, speed: speed, holdAfter: 0.12)
                if assertBinarySearchState(app, baseline: baseline, context: "\(prefix)-\(name)") {
                    sawPartialSnapOpen = true
                }
            }
            XCTAssertTrue(sawPartialSnapOpen, "\(prefix): partial pulls never snapped fully open (fieldFullH=\(baseline.fullFieldHeight), drawerH=\(drawerHeight))")

            // Reveal fully, then push up at several speeds and distances.
            let dismissPushes: [(String, CGFloat, CGFloat, CGFloat, Bool)] = [
                ("reveal-up-short-slow", 0.76, 0.56, 350, false),
                ("reveal-up-med-slow", 0.78, 0.38, 450, false),
                ("reveal-up-full-fast", 0.80, 0.18, 3000, true),
                ("reveal-up-full-vfast", 0.82, 0.12, 5000, true),
            ]
            var sawShortDismissSnapHidden = false
            for (name, y0, y1, speed, expectHidden) in dismissPushes {
                drag(app,
                     from: CGVector(dx: 0.5, dy: 0.35),
                     to: CGVector(dx: 0.5, dy: 0.85),
                     velocity: .slow,
                     holdBefore: 0.04,
                     holdAfter: 0.15)
                let revealed = assertBinarySearchState(app, baseline: baseline, context: "\(prefix)-\(name)-revealed")
                XCTAssertTrue(revealed, "\(prefix)-\(name): full pull didn't reveal search before dismiss push")
                dragY(app, from: y0, to: y1, speed: speed, holdAfter: speed < 600 ? 0.12 : 0.0)
                let stillShown = assertBinarySearchState(app, baseline: baseline, context: "\(prefix)-\(name)", expectHidden: expectHidden)
                if !expectHidden && !stillShown {
                    sawShortDismissSnapHidden = true
                }
            }
            XCTAssertTrue(sawShortDismissSnapHidden, "\(prefix): short dismiss pushes never snapped fully hidden")

            // Rapid interrupted flick down then immediately up.
            dragY(app, from: 0.35, to: 0.72, speed: 2200, holdAfter: 0.0)
            dragY(app, from: 0.78, to: 0.18, speed: 2400, holdAfter: 0.0)
            assertBinarySearchState(app, baseline: baseline, context: "\(prefix)-rapid-down-up")

            // At AXL, also verify entering and cancelling active search in landscape.
            if sizeTag == "AXL" {
                drag(app,
                     from: CGVector(dx: 0.5, dy: 0.35),
                     to: CGVector(dx: 0.5, dy: 0.85),
                     velocity: .slow,
                     holdBefore: 0.04,
                     holdAfter: 0.15)
                let field = app.searchFields.firstMatch
                if field.waitForExistence(timeout: 3) && field.isHittable {
                    field.tap()
                    let cancel = app.buttons.matching(NSPredicate(format: "label ==[c] %@ OR label ==[c] %@", "Cancel", "Close")).firstMatch
                    if cancel.waitForExistence(timeout: 5) {
                        cancel.tap()
                        waitForLibrary(app, "\(prefix)-after-cancel")
                        assertBinarySearchState(app, baseline: baseline, context: "\(prefix)-after-cancel")
                        dragY(app, from: 0.78, to: 0.20, speed: 900, holdAfter: 0.05)
                        assertBinarySearchState(app, baseline: baseline, context: "\(prefix)-after-cancel-up", expectHidden: true)
                    }
                }
            }

            // Round-trip portrait -> landscape must still hide cleanly on push up.
            XCUIDevice.shared.orientation = .portrait
            waitForLibrary(app, "\(prefix)-back-portrait")
            XCUIDevice.shared.orientation = .landscapeLeft
            waitForLibrary(app, "\(prefix)-second-landscape")
            assertBinarySearchState(app, baseline: baseline, context: "\(prefix)-second-landscape")
            dragY(app, from: 0.78, to: 0.20, speed: 900, holdAfter: 0.05)
            assertBinarySearchState(app, baseline: baseline, context: "\(prefix)-second-landscape-up", expectHidden: true)

            app.terminate()
        }

        // 2. Cold launch directly in landscape Cover Flow at AXL: starts hidden, pull reveals,
        //    partial slow pull snaps binary once drawer height is observed, and push hides.
        XCUIDevice.shared.orientation = .landscapeLeft
        let cold = launch([
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL",
            "-retroplay.libraryLayout", "coverFlow",
        ])
        waitForLibrary(cold, "cf-land-cold-AXL")
        if let baseline = measureLandscapeBaseline(cold, "cf-land-cold-AXL") {
            assertBinarySearchState(cold, baseline: baseline, context: "cf-land-cold-AXL-rest", expectHidden: true)
            dragY(cold, from: 0.35, to: 0.48, speed: 300, holdAfter: 0.12)
            assertBinarySearchState(cold, baseline: baseline, context: "cf-land-cold-AXL-pull-tiny-slow")
            dragY(cold, from: 0.78, to: 0.18, speed: 1200, holdAfter: 0.05)
            assertBinarySearchState(cold, baseline: baseline, context: "cf-land-cold-AXL-after-tiny-up", expectHidden: true)
            drag(cold,
                 from: CGVector(dx: 0.5, dy: 0.35),
                 to: CGVector(dx: 0.5, dy: 0.85),
                 velocity: .slow,
                 holdBefore: 0.04,
                 holdAfter: 0.15)
            assertBinarySearchState(cold, baseline: baseline, context: "cf-land-cold-AXL-revealed")
            dragY(cold, from: 0.78, to: 0.18, speed: 1200, holdAfter: 0.05)
            assertBinarySearchState(cold, baseline: baseline, context: "cf-land-cold-AXL-hidden", expectHidden: true)
        }
        cold.terminate()

        // 3. Short (2-game) Grid at L rotated portrait -> landscape: LibraryRestPage normalization
        //    keeps enough scrollable height so push up hides search completely.
        do {
            let tag = "grid-short-land-L"
            XCUIDevice.shared.orientation = .portrait
            let grid = launch([
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                "-retroplay.libraryLayout", "grid",
                "-RetroPlayTestRoot", "land-grid-2",
                "-RetroPlayTestRootReset", "YES",
                "-RetroPlayTestLibrarySize", "2",
            ])
            waitForLibrary(grid, "\(tag)-portrait")
            XCUIDevice.shared.orientation = .landscapeLeft
            waitForLibrary(grid, "\(tag)-rotated")
            if let baseline = measureLandscapeBaseline(grid, tag) {
                assertBinarySearchState(grid, baseline: baseline, context: "\(tag)-hidden", expectHidden: true)
                drag(grid,
                     from: CGVector(dx: 0.5, dy: 0.35),
                     to: CGVector(dx: 0.5, dy: 0.85),
                     velocity: .slow,
                     holdBefore: 0.04,
                     holdAfter: 0.15)
                assertBinarySearchState(grid, baseline: baseline, context: "\(tag)-revealed")
                dragY(grid, from: 0.65, to: 0.45, speed: 400, holdAfter: 0.1)
                assertBinarySearchState(grid, baseline: baseline, context: "\(tag)-up", expectHidden: true)
            }
            grid.terminate()
        }

        // 4. Tall (24-game) scrollable Grid at L in landscape: reveal/hide from cold launch and
        //    portrait -> landscape rotation both hide cleanly.
        do {
            let tag = "grid-tall-land-L"
            XCUIDevice.shared.orientation = .landscapeLeft
            let grid = launch([
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                "-retroplay.libraryLayout", "grid",
                "-RetroPlayTestRoot", "land-grid-24",
                "-RetroPlayTestRootReset", "YES",
                "-RetroPlayTestLibrarySize", "24",
            ])
            waitForLibrary(grid, "\(tag)-cold")
            if let baseline = measureLandscapeBaseline(grid, tag) {
                assertBinarySearchState(grid, baseline: baseline, context: "\(tag)-rest", expectHidden: true)

                XCUIDevice.shared.orientation = .portrait
                waitForLibrary(grid, "\(tag)-portrait")
                XCUIDevice.shared.orientation = .landscapeLeft
                waitForLibrary(grid, "\(tag)-rotated")
                assertBinarySearchState(grid, baseline: baseline, context: "\(tag)-rotated")
                dragY(grid, from: 0.78, to: 0.20, speed: 900, holdAfter: 0.05)
                assertBinarySearchState(grid, baseline: baseline, context: "\(tag)-rotated-up", expectHidden: true)
            }
            grid.terminate()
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
