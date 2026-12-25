// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// Cover Flow step feedback (haptics + tick sound): fires on user swipes and controller moves,
/// never on filter changes, rotation, or deleting the last game.
final class CoverFlowFeedbackUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    private func feedbackCount(_ app: XCUIApplication) -> Int {
        Int(app.descendants(matching: .any)["coverFlow.feedback"].firstMatch.value as? String ?? "") ?? -1
    }

    /// Guards that step haptics/ticks fire only for user swipes and controller moves, never non-scroll index changes.
    @MainActor
    func testFeedbackOnlyFiresForUserAndControllerScrolls() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-RetroPlayTestRoot", "cf-feedback",
            "-RetroPlayTestRootReset", "YES",
            "-RetroPlayTestLibrarySize", "24",
            "-retroplay.downloadBoxArt", "NO",
            "-retroplay.coverFlowFocus", "",
            "-retroplay.libraryLayout", "coverFlow",
            "-RetroPlayTestVirtualController", "YES",
            "-RetroPlayTitleGlitchFrame", "-1",
        ]
        app.launchRetroPlay()
        defer { app.terminate() }

        let position = app.descendants(matching: .any)["coverFlow.position"].firstMatch
        let feedback = app.descendants(matching: .any)["coverFlow.feedback"].firstMatch
        guard position.waitForExistence(timeout: 30), feedback.waitForExistence(timeout: 10) else {
            return XCTFail("no Cover Flow position/feedback probes")
        }
        waitUntilStill(app.navigationBars.firstMatch, timeout: 3)
        let vc = VirtualControllerTestDriver(app: app)
        _ = vc.waitUntilConnected(timeout: 15)

        // 1. User swipe must produce step feedback (launch itself must have fired none).
        let beforeSwipe = feedbackCount(app)
        XCTAssertEqual(beforeSwipe, 0, "launch fired spurious step feedback")
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.50))
            .press(forDuration: 0.03, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.50)), withVelocity: .default, thenHoldForDuration: 0)
        Thread.sleep(forTimeInterval: 1.0)
        let afterSwipe = feedbackCount(app)
        print("[feedback] swipe: \(beforeSwipe) -> \(afterSwipe)")
        XCTAssertGreaterThan(afterSwipe, beforeSwipe, "user swipe produced no step feedback")

        // 2. Controller right move must produce step feedback.
        let beforeCtrl = feedbackCount(app)
        let beforeCtrlPos = position.value as? String
        vc.send("right")
        Thread.sleep(forTimeInterval: 0.8)
        let afterCtrl = feedbackCount(app)
        let afterCtrlPos = position.value as? String
        print("[feedback] controller right: pos \(beforeCtrlPos ?? "?")->\(afterCtrlPos ?? "?") feedback \(beforeCtrl)->\(afterCtrl)")
        if afterCtrlPos != beforeCtrlPos {
            XCTAssertGreaterThan(afterCtrl, beforeCtrl, "controller move produced no step feedback")
        }

        // 3. Rotation portrait -> landscape -> portrait must NOT produce step feedback.
        let beforeRotate = feedbackCount(app)
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 1.0)
        waitUntilStill(app.navigationBars.firstMatch, timeout: 3)
        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 1.0)
        waitUntilStill(app.navigationBars.firstMatch, timeout: 3)
        let afterRotate = feedbackCount(app)
        print("[feedback] rotation: \(beforeRotate) -> \(afterRotate)")
        XCTAssertEqual(afterRotate, beforeRotate, "rotation fired spurious step feedback")

        // 4. Filter change must NOT produce step feedback.
        let beforeFilter = feedbackCount(app)
        let filterBtn = app.navigationBars.buttons["library.filter"].firstMatch
        if filterBtn.waitForExistence(timeout: 5) {
            filterBtn.tap()
            let systems = ["GBA", "NES", "SNES", "N64", "NDS", "PSP", "Genesis", "Mega Drive", "PS1", "PSX", "7800", "Atari"]
            let predicate = NSCompoundPredicate(orPredicateWithSubpredicates: systems.map {
                NSPredicate(format: "label CONTAINS[c] %@", $0)
            })
            let systemTab = app.buttons.matching(predicate).firstMatch
            if systemTab.waitForExistence(timeout: 5) {
                print("[feedback] picking filter '\(systemTab.label)'")
                systemTab.tap()
                Thread.sleep(forTimeInterval: 0.8)
            } else {
                XCTFail("no system filter option found in menu")
            }
        }
        let afterFilter = feedbackCount(app)
        print("[feedback] filter: \(beforeFilter) -> \(afterFilter)")
        XCTAssertEqual(afterFilter, beforeFilter, "filter change fired spurious step feedback")

        // Switch to Genesis (3 games in the seeded library) so deleting the last game tests index
        // clamping without removing single-game systems needed by later tests (e.g. PSP for long-press).
        if filterBtn.waitForExistence(timeout: 5) {
            filterBtn.tap()
            let genesisBtn = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Genesis")).firstMatch
            guard genesisBtn.waitForExistence(timeout: 5) else {
                return XCTFail("no Genesis filter option found in menu")
            }
            genesisBtn.tap()
            Thread.sleep(forTimeInterval: 0.8)
        }

        // 5. Flick to the last game, then delete it: deletion must NOT produce step feedback.
        for _ in 0..<3 {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.50))
                .press(forDuration: 0.02, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.50)), withVelocity: .fast, thenHoldForDuration: 0)
            Thread.sleep(forTimeInterval: 0.5)
        }
        Thread.sleep(forTimeInterval: 0.8)
        let lastPos = position.value as? String ?? "?"
        let beforeDelete = feedbackCount(app)
        let midX = window.frame.midX
        let covers = app.buttons.allElementsBoundByIndex.filter { $0.label.contains(", ") && $0.frame.height > 80 }
        guard let lastCover = covers.min(by: { abs($0.frame.midX - midX) < abs($1.frame.midX - midX) }) else {
            return XCTFail("no last cover to delete")
        }
        waitUntilStill(lastCover)
        lastCover.press(forDuration: 1.2)
        let deleteItem = app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Delete")).firstMatch
        guard deleteItem.waitForExistence(timeout: 5) else {
            return XCTFail("no Delete action in context menu")
        }
        deleteItem.tap()
        let confirmDelete = app.alerts.buttons.matching(NSPredicate(format: "label ==[c] %@", "Delete")).firstMatch
        guard confirmDelete.waitForExistence(timeout: 5) else {
            return XCTFail("no Delete confirmation alert")
        }
        confirmDelete.tap()
        Thread.sleep(forTimeInterval: 1.0)
        let afterDelete = feedbackCount(app)
        let afterDeletePos = position.value as? String ?? "?"
        print("[feedback] delete last: pos \(lastPos)->\(afterDeletePos) feedback \(beforeDelete)->\(afterDelete)")
        XCTAssertEqual(afterDelete, beforeDelete, "deleting the last game fired spurious step feedback")
    }
}
