// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// Verifies Cover Flow accessibility traversal stays in list order, reaches the centred cover,
/// and advances cleanly past the initial mounted window on a large library.
final class CoverFlowVoiceOverUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    /// Covers stay in ascending list order and swiping advances past the initially mounted window.
    @MainActor
    func testElementsStayInListOrderAndReachPastWindow() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-RetroPlayTestRoot", "cf-vo",
            "-RetroPlayTestRootReset", "NO",
            "-RetroPlayTestLibrarySize", "2000",
            "-retroplay.downloadBoxArt", "NO",
            "-retroplay.libraryLayout", "coverFlow",
            "-RetroPlayTestCaptionAccessible", "YES",
            "-RetroPlayTitleGlitchFrame", "-1",
        ]
        app.launchRetroPlay()
        defer { app.terminate() }

        let position = app.descendants(matching: .any)["coverFlow.position"].firstMatch
        let caption = app.descendants(matching: .any)["coverFlow.caption"].firstMatch
        XCTAssertTrue(position.waitForExistence(timeout: 60), "no Cover Flow position")
        XCTAssertTrue(caption.waitForExistence(timeout: 15), "no Cover Flow caption")
        Thread.sleep(forTimeInterval: 1.0)

        let window = app.windows.firstMatch
        let winMidX = window.frame.midX

        func coverButtons() -> [XCUIElement] {
            app.buttons.allElementsBoundByIndex.filter { $0.label.contains(", ") && $0.frame.height > 60 }
        }

        func assertOrderedAndCentred(_ step: String) -> (pos: Int, count: Int) {
            let covers = coverButtons()
            XCTAssertGreaterThanOrEqual(covers.count, 3, "\(step): expected mounted cover buttons, got \(covers.count)")
            let midXs = covers.map(\.frame.midX)
            for i in 1..<midXs.count {
                XCTAssertGreaterThan(midXs[i], midXs[i - 1], "\(step): cover elements out of list order: \(midXs)")
            }
            guard let centre = covers.min(by: { abs($0.frame.midX - winMidX) < abs($1.frame.midX - winMidX) }) else {
                XCTFail("\(step): no centred cover")
                return (-1, covers.count)
            }
            XCTAssertEqual(centre.frame.midX, winMidX, accuracy: 2.0, "\(step): centred cover off-centre")
            XCTAssertTrue(centre.isHittable, "\(step): centred cover '\(centre.label)' is not hittable")
            let pos = Int((position.value as? String) ?? "") ?? -1
            let capText = (caption.staticTexts.allElementsBoundByIndex.first?.label ?? caption.label)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (centre.label.components(separatedBy: ", ").first ?? centre.label)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let match = capText.lowercased() == name.lowercased()
                || (capText.hasSuffix("…") && name.lowercased().hasPrefix(capText.dropLast().lowercased()))
            XCTAssertTrue(match, "\(step): caption '\(capText)' != centred cover '\(name)'")
            print("[cf-vo] \(step): pos=\(pos) count=\(covers.count) midXs=\(midXs.map { Int($0.rounded()) }) centre='\(name)'")
            return (pos, covers.count)
        }

        let initial = assertOrderedAndCentred("initial")

        // Advance past the initially mounted visual window (reach + 3 covers).
        for _ in 0..<7 {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.45))
                .press(forDuration: 0.02, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.45)),
                       withVelocity: .fast, thenHoldForDuration: 0)
            Thread.sleep(forTimeInterval: 0.5)
        }
        Thread.sleep(forTimeInterval: 1.0)
        let after = assertOrderedAndCentred("past-window")
        XCTAssertGreaterThan(after.pos, initial.pos + 12, "did not scroll far past the initial mounted window: \(initial.pos) -> \(after.pos)")
    }
}
