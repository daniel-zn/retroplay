// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// Cover Flow taps: a tap anywhere on the middle cover plays it, never moving to a neighbour.
final class CoverFlowTapUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTappingTheMiddleCoverDoesNotMoveTheRow() {
        let app = XCUIApplication()
        app.launchArguments = ["-retroplay.libraryLayout", "coverFlow", "-RetroPlaySmokePortrait", "YES"]
        app.launchRetroPlay()
        let position = app.descendants(matching: .any)["coverFlow.position"]
        XCTAssertTrue(position.waitForExistence(timeout: 30), "no Cover Flow")
        sleep(2)
        let before = position.value as? String
        // The middle cover: the cover button centred on the screen.
        let middleX = app.windows.firstMatch.frame.midX
        let covers = app.buttons.allElementsBoundByIndex.filter { $0.label.contains(", ") && $0.frame.height > 100 }
        guard let middle = covers.min(by: { abs($0.frame.midX - middleX) < abs($1.frame.midX - middleX) }) else {
            return XCTFail("no covers")
        }
        // Its right part, where the next cover's layout slot lies under the row.
        let frame = middle.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX + frame.width * 0.3, dy: frame.midY))
            .tap()
        sleep(2)
        if position.exists {
            XCTAssertEqual(position.value as? String, before, "the tap moved the row to another game")
        }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "cover-flow-after-tap"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// A hard flick coasts on like a native scroll instead of stopping after a few covers,
    /// while a slow short drag still moves only a cover or two.
    @MainActor
    func testHardFlickCoastsAndSlowDragStaysClose() {
        continueAfterFailure = true
        defer { XCUIDevice.shared.orientation = .portrait }
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            let app = XCUIApplication()
            app.launchArguments = [
                "-RetroPlayTestRoot", "cf-flick",
                "-RetroPlayTestRootReset", "YES",
                "-RetroPlayTestLibrarySize", "60",
                "-retroplay.downloadBoxArt", "NO",
                "-retroplay.coverFlowFocus", "",
                "-retroplay.libraryLayout", "coverFlow",
                "-RetroPlayTitleGlitchFrame", "-1",
            ]
            app.launchRetroPlay()
            defer { app.terminate() }
            let position = app.descendants(matching: .any)["coverFlow.position"].firstMatch
            XCTAssertTrue(position.waitForExistence(timeout: 60), "no Cover Flow position")
            waitUntilStill(app.navigationBars.firstMatch)

            /// Drags `points` to the left at `velocity`; returns the covers passed once the row rests.
            func covers(dragging points: CGFloat, velocity: XCUIGestureVelocity, hold: TimeInterval) -> Int {
                func index() -> Int { Int(position.value as? String ?? "") ?? -1 }
                let before = index()
                let middle = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                middle.withOffset(CGVector(dx: points / 2, dy: 0))
                    .press(forDuration: 0.01, thenDragTo: middle.withOffset(CGVector(dx: -points / 2, dy: 0)),
                           withVelocity: velocity, thenHoldForDuration: hold)
                var last = index()
                for _ in 0..<12 {
                    Thread.sleep(forTimeInterval: 0.7)
                    let now = index()
                    if now == last { break }
                    last = now
                }
                return last - before
            }

            let name = orientation == .portrait ? "portrait" : "landscape"
            let slow = covers(dragging: 200, velocity: 150, hold: 0.3)
            let hard = covers(dragging: 220, velocity: 3000, hold: 0)
            print("[flick] \(name): slow drag \(slow) covers, hard flick \(hard) covers")
            XCTAssertTrue((1...2).contains(slow), "\(name): a slow 200 pt drag moved \(slow) covers")
            XCTAssertGreaterThanOrEqual(hard, 8, "\(name): a hard flick stopped after \(hard) covers")
        }
    }

    /// Outermost visible covers on both flanks in a 2,000-game landscape row respond to tap and long-press.
    @MainActor
    func testLandscapeOuterVisibleCoversTapAndLongPress() {
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }

        let app = XCUIApplication()
        app.launchArguments = [
            "-RetroPlayTestRoot", "cf-land-tap",
            "-RetroPlayTestRootReset", "NO",
            "-RetroPlayTestLibrarySize", "2000",
            "-retroplay.downloadBoxArt", "NO",
            "-retroplay.libraryLayout", "coverFlow",
            "-RetroPlayTitleGlitchFrame", "-1",
        ]
        app.launchRetroPlay()
        defer { app.terminate() }

        let position = app.descendants(matching: .any)["coverFlow.position"].firstMatch
        XCTAssertTrue(position.waitForExistence(timeout: 60), "no Cover Flow position")
        Thread.sleep(forTimeInterval: 1.5)

        let window = app.windows.firstMatch
        let winFrame = window.frame
        XCTAssertGreaterThan(winFrame.width, winFrame.height, "expected landscape window, got \(winFrame)")

        // Move away from index 0 so both flanks draw past the screen edges.
        for _ in 0..<3 {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
                .press(forDuration: 0.02, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)),
                       withVelocity: .fast, thenHoldForDuration: 0)
            Thread.sleep(forTimeInterval: 1.0)
        }
        Thread.sleep(forTimeInterval: 1.0)

        func currentPos() -> Int {
            Int((position.value as? String) ?? "") ?? -1
        }

        func dismissMenu() {
            let delete = app.buttons.labelled("Delete")
            for _ in 0..<3 {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
                Thread.sleep(forTimeInterval: 0.8)
                if !delete.exists { return }
            }
            XCTFail("context menu stayed open")
        }

        func mountedCoverMidXs() -> [Int] {
            app.buttons.allElementsBoundByIndex
                .filter { $0.label.contains(", ") && $0.frame.height > 60 }
                .map { Int($0.frame.midX.rounded()) }
        }

        let startPos = currentPos()
        XCTAssertGreaterThanOrEqual(startPos, 15, "expected to start well into the library, got \(startPos)")
        let initialMounted = mountedCoverMidXs()
        // Just inside the horizontal safe areas, well outside LazyHStack's mounted cover slots.
        let leftTapX = winFrame.minX + max(84, winFrame.width * 0.09)
        let rightTapX = winFrame.maxX - max(84, winFrame.width * 0.09)
        let rowY = winFrame.midY
        print("[land-tap] win=\(winFrame) startPos=\(startPos) leftTapX=\(Int(leftTapX)) rightTapX=\(Int(rightTapX)) mountedMidXs=\(initialMounted)")
        if let minX = initialMounted.min(), let maxX = initialMounted.max() {
            XCTAssertLessThan(Int(leftTapX), minX, "left tap should lie outside mounted LazyHStack slots")
            XCTAssertGreaterThan(Int(rightTapX), maxX, "right tap should lie outside mounted LazyHStack slots")
        }

        // Tap outermost visible cover on the right flank.
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: rightTapX, dy: rowY))
            .tap()
        Thread.sleep(forTimeInterval: 1.5)
        let afterRightTap = currentPos()
        print("[land-tap] right tap x=\(Int(rightTapX)): \(startPos) -> \(afterRightTap)")
        XCTAssertGreaterThanOrEqual(afterRightTap, startPos + 6,
                                    "tapping right outer cover did not jump past lazy slots: \(startPos) -> \(afterRightTap)")

        // Long-press outermost visible cover on the right flank.
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: rightTapX, dy: rowY))
            .press(forDuration: 1.0)
        XCTAssertTrue(app.buttons.labelled("Delete").waitForExistence(timeout: 5),
                      "long-pressing right outer cover did not open context menu")
        dismissMenu()

        // Tap outermost visible cover on the left flank.
        let beforeLeftPos = currentPos()
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: leftTapX, dy: rowY))
            .tap()
        Thread.sleep(forTimeInterval: 1.5)
        let afterLeftTap = currentPos()
        print("[land-tap] left tap x=\(Int(leftTapX)): \(beforeLeftPos) -> \(afterLeftTap)")
        XCTAssertLessThanOrEqual(afterLeftTap, beforeLeftPos - 6,
                                 "tapping left outer cover did not jump past lazy slots: \(beforeLeftPos) -> \(afterLeftTap)")

        // Long-press outermost visible cover on the left flank.
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: leftTapX, dy: rowY))
            .press(forDuration: 1.0)
        XCTAssertTrue(app.buttons.labelled("Delete").waitForExistence(timeout: 5),
                      "long-pressing left outer cover did not open context menu")
        dismissMenu()
    }
}
