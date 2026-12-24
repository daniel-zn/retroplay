// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// The caption under Cover Flow's middle game (title, system / last played): on screen and
/// clear of the covers, in portrait and landscape, at the default text size and XXXL.
/// Screenshots attached.
final class CoverFlowCaptionUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    private func check(
        _ orientation: UIDeviceOrientation,
        _ size: String,
        _ name: String,
        appearance: String? = nil,
        scanning: Bool = false
    ) {
        XCUIDevice.shared.orientation = orientation
        let app = XCUIApplication()
        var args = ["-UIPreferredContentSizeCategoryName", size, "-retroplay.libraryLayout", "coverFlow",
                    // The caption is hidden from VoiceOver; debug builds expose it for this check.
                    "-RetroPlayTestCaptionAccessible", "YES", "-RetroPlayTitleGlitchFrame", "-1"]
        if let appearance { args += ["-retroplay.appearance", appearance] }
        if scanning { args += ["-RetroPlaySmokeSaveScan", "YES"] }
        app.launchArguments = args
        app.launchRetroPlay()
        defer { app.terminate() }
        let caption = app.descendants(matching: .any)["coverFlow.caption"].firstMatch
        guard caption.waitForExistence(timeout: 30) else {
            XCTFail("\(name): no caption")
            return
        }
        Thread.sleep(forTimeInterval: 2)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "coverflow-caption-\(name)"
        shot.lifetime = .keepAlways
        add(shot)

        let window = app.windows.firstMatch.frame
        let frame = caption.frame
        XCTAssertFalse(frame.isEmpty, "\(name): the caption has no size")
        XCTAssertTrue(window.insetBy(dx: -1, dy: -1).contains(frame), "\(name): the caption \(frame) runs off the screen \(window)")
        let covers = app.buttons.allElementsBoundByIndex.filter { $0.label.contains(", ") && $0.frame.height > 60 }
        guard let middle = covers.min(by: { abs($0.frame.midX - window.midX) < abs($1.frame.midX - window.midX) }) else {
            XCTFail("\(name): no covers")
            return
        }
        XCTAssertEqual(middle.frame.midX, window.midX, accuracy: 2.0,
                       "\(name): middle cover \(middle.frame) is off-centre (winMidX=\(window.midX))")
        let captionText = (caption.staticTexts.allElementsBoundByIndex.first?.label ?? caption.label)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let coverName = (middle.label.components(separatedBy: ", ").first ?? middle.label)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let nameMatches = captionText.lowercased() == coverName.lowercased()
            || (captionText.hasSuffix("…") && coverName.lowercased().hasPrefix(captionText.dropLast().lowercased()))
        print("[caption-check] \(name): cover='\(coverName)' midX=\(String(format: "%.2f", middle.frame.midX)) (winMidX=\(String(format: "%.2f", window.midX))) caption='\(captionText)' match=\(nameMatches)")
        XCTAssertTrue(nameMatches, "\(name): caption '\(captionText)' != centred cover '\(coverName)'")
        // Clear of the top navigation bar (and large title/subtitle when expanded).
        let navBar = app.navigationBars.firstMatch
        if navBar.exists && !navBar.frame.isEmpty {
            XCTAssertGreaterThanOrEqual(middle.frame.minY, navBar.frame.maxY - 1,
                                        "\(name): the middle cover \(middle.frame) runs into the top bar \(navBar.frame)")
        }
        XCTAssertGreaterThanOrEqual(frame.minY, middle.frame.maxY - 2, "\(name): the caption \(frame) runs into the middle cover \(middle.frame)")
        // Clear of Search and "Finding saves" in the bottom bar.
        let searchBtn = app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Search")).firstMatch
        if searchBtn.exists && searchBtn.frame.midY > window.midY {
            XCTAssertLessThanOrEqual(frame.maxY, searchBtn.frame.minY + 1,
                                     "\(name): the caption \(frame) runs behind Search \(searchBtn.frame)")
        }
        if scanning {
            let status = app.descendants(matching: .any)["library.findingSaves"].firstMatch
            if status.exists {
                XCTAssertLessThanOrEqual(frame.maxY, status.frame.minY + 1,
                                         "\(name): the caption \(frame) runs behind Finding saves \(status.frame)")
            }
        }
    }

    @MainActor
    func testPortrait() {
        check(.portrait, "UICTContentSizeCategoryL", "portrait-default")
        check(.portrait, "UICTContentSizeCategoryXXXL", "portrait-xxxl")
        check(.portrait, "UICTContentSizeCategoryAccessibilityXXXL", "portrait-axxxl")
    }

    @MainActor
    func testLandscape() {
        check(.landscapeLeft, "UICTContentSizeCategoryL", "landscape-default")
        check(.landscapeLeft, "UICTContentSizeCategoryXXXL", "landscape-xxxl")
        check(.landscapeLeft, "UICTContentSizeCategoryAccessibilityXXXL", "landscape-axxxl-dark", appearance: "dark")
        check(.landscapeLeft, "UICTContentSizeCategoryAccessibilityXXXL", "landscape-axxxl-light", appearance: "light")
        check(.landscapeLeft, "UICTContentSizeCategoryAccessibilityXXXL", "landscape-axxxl-dark-scan", appearance: "dark", scanning: true)
        check(.landscapeLeft, "UICTContentSizeCategoryAccessibilityXXXL", "landscape-axxxl-light-scan", appearance: "light", scanning: true)
    }

    /// Compares the caption with the visually centred cover on cold launch (including with a
    /// remembered middle game), after search/cancel, sort change, rotation, and returning from a game.
    @MainActor
    func testCaptionMatchesCentredCover() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
            "-retroplay.libraryLayout", "coverFlow",
            "-RetroPlayTestCaptionAccessible", "YES",
            "-RetroPlayTitleGlitchFrame", "-1",
            "-retroplay.touchWithController", "YES",
        ]
        app.launchRetroPlay()
        defer { app.terminate() }

        let caption = app.descendants(matching: .any)["coverFlow.caption"].firstMatch
        guard caption.waitForExistence(timeout: 30) else {
            return XCTFail("no caption")
        }
        waitUntilStill(app.navigationBars.firstMatch, timeout: 3)

        func visuallyCentredCover() -> XCUIElement? {
            let midX = app.windows.firstMatch.frame.midX
            let covers = app.buttons.allElementsBoundByIndex.filter {
                $0.label.contains(", ") && $0.frame.height > 80
            }
            return covers.min { abs($0.frame.midX - midX) < abs($1.frame.midX - midX) }
        }

        func assertMatches(_ step: String) {
            Thread.sleep(forTimeInterval: 0.4)
            let midX = app.windows.firstMatch.frame.midX
            let pos = app.descendants(matching: .any)["coverFlow.position"].firstMatch.value as? String ?? "?"
            let captionText = caption.staticTexts.allElementsBoundByIndex.first?.label ?? caption.label
            guard let centre = visuallyCentredCover() else {
                return XCTFail("\(step): no centred cover")
            }
            let coverName = centre.label.components(separatedBy: ", ").first ?? centre.label
            let normCaption = captionText.trimmingCharacters(in: .whitespacesAndNewlines)
            let normCover = coverName.trimmingCharacters(in: .whitespacesAndNewlines)
            let matches = normCaption.lowercased() == normCover.lowercased()
                || (normCaption.hasSuffix("…") && normCover.lowercased().hasPrefix(normCaption.dropLast().lowercased()))
            print("[caption-match] \(step): pos=\(pos) cover='\(normCover)' midX=\(centre.frame.midX) (winMidX=\(midX)) caption='\(normCaption)' match=\(matches)")
            if !matches {
                let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                shot.name = "caption-mismatch-\(step)"
                shot.lifetime = .keepAlways
                add(shot)
            }
            XCTAssertTrue(matches, "\(step): caption '\(normCaption)' != centred cover '\(normCover)' (pos=\(pos))")
            XCTAssertEqual(centre.frame.midX, midX, accuracy: 2.0,
                           "\(step): centred cover '\(normCover)' midX=\(centre.frame.midX) is off-centre (winMidX=\(midX), pos=\(pos))")
        }

        // 1. Cold launch.
        assertMatches("cold-launch")

        // 2. Single slow drag stopping mid-list (not first or last game).
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.50))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.50)), withVelocity: .slow, thenHoldForDuration: 0.2)
        Thread.sleep(forTimeInterval: 0.8)
        assertMatches("after-mid-list-swipe")

        // Relaunch with that remembered game persisted.
        app.terminate()
        app.launchRetroPlay()
        guard caption.waitForExistence(timeout: 30) else {
            return XCTFail("relaunch: no caption")
        }
        waitUntilStill(app.navigationBars.firstMatch, timeout: 3)
        Thread.sleep(forTimeInterval: 0.6)
        assertMatches("relaunch-remembered")

        // 3. Search and clear.
        let searchBtn = app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Search")).firstMatch
        XCTAssertTrue(searchBtn.waitForExistence(timeout: 5), "no Search button")
        searchBtn.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(waitFor("isHittable == true", field, timeout: 8), "search field didn't open")
        field.typeText("bre")
        Thread.sleep(forTimeInterval: 0.4)
        let cancel = app.buttons.matching(NSPredicate(format: "label ==[c] %@ OR label ==[c] %@", "Cancel", "Close")).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "no Cancel button")
        cancel.tap()
        Thread.sleep(forTimeInterval: 0.6)
        assertMatches("after-search-cancel")

        // 4. Sort change (open "Sort By" submenu inside filter menu).
        let filterBtn = app.navigationBars.buttons["library.filter"].firstMatch
        XCTAssertTrue(filterBtn.waitForExistence(timeout: 5), "no filter button")
        filterBtn.tap()
        let sortBy = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Sort By")).firstMatch
        XCTAssertTrue(sortBy.waitForExistence(timeout: 5), "no Sort By menu")
        sortBy.tap()
        let nameSort = app.buttons.matching(NSPredicate(format: "label ==[c] %@ OR label ==[c] %@", "Name", "Title")).firstMatch
        XCTAssertTrue(nameSort.waitForExistence(timeout: 5), "no Name sort option")
        nameSort.tap()
        Thread.sleep(forTimeInterval: 0.6)
        assertMatches("after-sort-name")

        // 5. Rotation portrait -> landscape -> portrait.
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 1.0)
        waitUntilStill(app.navigationBars.firstMatch, timeout: 3)
        assertMatches("landscape")
        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 1.0)
        waitUntilStill(app.navigationBars.firstMatch, timeout: 3)
        assertMatches("portrait-back")

        // 6. Return from a game (wait for Pause menu to become enabled once core is running).
        if let centre = visuallyCentredCover() {
            centre.tap()
            let pauseBtn = app.buttons.labelled("Pause menu")
            XCTAssertTrue(waitFor("isEnabled == true && isHittable == true", pauseBtn, timeout: 25), "Pause menu didn't become enabled")
            pauseBtn.tap()
            let quitBtn = app.buttons.labelled("Quit Game")
            if !quitBtn.waitForExistence(timeout: 5) || !quitBtn.isHittable { app.swipeUp() }
            XCTAssertTrue(quitBtn.waitForExistence(timeout: 5) && quitBtn.isHittable, "no Quit Game button")
            quitBtn.tap()
            waitUntilStill(app.navigationBars.firstMatch, timeout: 3)
            Thread.sleep(forTimeInterval: 0.6)
            assertMatches("after-game-return")
        }
    }

    /// Under Recently Played, launching a non-first game moves it to index 0 while its id stays
    /// the same; both the scroll position and caption must follow it to index 0 on return.
    @MainActor
    func testRecentlyPlayedReorderFollowsCentredGame() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
            "-retroplay.libraryLayout", "coverFlow",
            "-RetroPlayTestCaptionAccessible", "YES",
            "-RetroPlayTitleGlitchFrame", "-1",
            "-retroplay.touchWithController", "YES",
        ]
        app.launchRetroPlay()
        defer { app.terminate() }

        let caption = app.descendants(matching: .any)["coverFlow.caption"].firstMatch
        let position = app.descendants(matching: .any)["coverFlow.position"].firstMatch
        guard caption.waitForExistence(timeout: 30), position.waitForExistence(timeout: 10) else {
            return XCTFail("no Cover Flow caption/position")
        }
        waitUntilStill(app.navigationBars.firstMatch, timeout: 3)

        // Ensure sort is Recently Played.
        let filterBtn = app.navigationBars.buttons["library.filter"].firstMatch
        XCTAssertTrue(filterBtn.waitForExistence(timeout: 5), "no filter button")
        filterBtn.tap()
        let sortBy = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Sort By")).firstMatch
        XCTAssertTrue(sortBy.waitForExistence(timeout: 5), "no Sort By menu")
        sortBy.tap()
        let recentSort = app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Recently Played")).firstMatch
        XCTAssertTrue(recentSort.waitForExistence(timeout: 5), "no Recently Played sort option")
        recentSort.tap()
        Thread.sleep(forTimeInterval: 0.6)

        // Move off index 0 using a single slow swipe.
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.50))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.50)), withVelocity: .slow, thenHoldForDuration: 0.2)
        Thread.sleep(forTimeInterval: 0.8)

        let beforePos = (position.value as? String) ?? "?"
        XCTAssertNotEqual(beforePos, "0", "swipe didn't move away from index 0")

        let midX = window.frame.midX
        let covers = app.buttons.allElementsBoundByIndex.filter { $0.label.contains(", ") && $0.frame.height > 80 }
        guard let target = covers.min(by: { abs($0.frame.midX - midX) < abs($1.frame.midX - midX) }) else {
            return XCTFail("no centred cover before launch")
        }
        let targetName = target.label.components(separatedBy: ", ").first ?? target.label
        print("[recently-played] launching '\(targetName)' from pos=\(beforePos)")

        target.tap()
        let pauseBtn = app.buttons.labelled("Pause menu")
        XCTAssertTrue(waitFor("isEnabled == true && isHittable == true", pauseBtn, timeout: 25), "Pause menu didn't become enabled")
        pauseBtn.tap()
        let quitBtn = app.buttons.labelled("Quit Game")
        if !quitBtn.waitForExistence(timeout: 5) || !quitBtn.isHittable { app.swipeUp() }
        XCTAssertTrue(quitBtn.waitForExistence(timeout: 5) && quitBtn.isHittable, "no Quit Game button")
        quitBtn.tap()

        XCTAssertTrue(caption.waitForExistence(timeout: 15), "Cover Flow didn't return")
        waitUntilStill(app.navigationBars.firstMatch, timeout: 3)
        Thread.sleep(forTimeInterval: 0.8)

        let afterPos = (position.value as? String) ?? "?"
        let afterCaption = (caption.staticTexts.allElementsBoundByIndex.first?.label ?? caption.label)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let afterCovers = app.buttons.allElementsBoundByIndex.filter { $0.label.contains(", ") && $0.frame.height > 80 }
        let afterCentre = afterCovers.min(by: { abs($0.frame.midX - midX) < abs($1.frame.midX - midX) })
        let afterCentreName = afterCentre?.label.components(separatedBy: ", ").first ?? "?"
        print("[recently-played] after return: pos=\(afterPos) centre='\(afterCentreName)' midX=\(afterCentre?.frame.midX ?? -1) (winMidX=\(midX)) caption='\(afterCaption)' expected='\(targetName)'")
        XCTAssertEqual(afterPos, "0", "launched game moved to index 0 under Recently Played, expected pos=0, got \(afterPos)")
        XCTAssertEqual(afterCentreName.lowercased(), targetName.lowercased(), "visual centre cover didn't follow launched game to index 0")
        if let afterCentre {
            XCTAssertEqual(afterCentre.frame.midX, midX, accuracy: 2.0,
                           "after return: centred cover '\(afterCentreName)' midX=\(afterCentre.frame.midX) is off-centre (winMidX=\(midX))")
        }
        XCTAssertTrue(afterCaption.lowercased() == targetName.lowercased()
                        || (afterCaption.hasSuffix("…") && targetName.lowercased().hasPrefix(afterCaption.dropLast().lowercased())),
                      "caption '\(afterCaption)' != launched game '\(targetName)'")
    }

    /// Relaunches Cover Flow 20 times with a remembered middle game (and rotates both ways at
    /// L and AXXXL): the centred cover must rest within 2 pt of the screen centre every time.
    @MainActor
    func testRelaunchRememberedAndRotationStayCentred() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
            "-retroplay.libraryLayout", "coverFlow",
            "-RetroPlayTestCaptionAccessible", "YES",
            "-RetroPlayTitleGlitchFrame", "-1",
            "-retroplay.touchWithController", "YES",
        ]

        func centredCover(_ app: XCUIApplication) -> (XCUIElement, String, CGFloat)? {
            let midX = app.windows.firstMatch.frame.midX
            let covers = app.buttons.allElementsBoundByIndex.filter { $0.label.contains(", ") && $0.frame.height > 60 }
            guard let centre = covers.min(by: { abs($0.frame.midX - midX) < abs($1.frame.midX - midX) }) else {
                return nil
            }
            let name = centre.label.components(separatedBy: ", ").first ?? centre.label
            return (centre, name, midX)
        }

        // Seed a remembered game strictly in the middle (indices 2...6, never clamped at 0 or last).
        app.launchArguments += ["-retroplay.coverFlowFocus", ""]
        app.launchRetroPlay()
        let caption = app.descendants(matching: .any)["coverFlow.caption"].firstMatch
        let position = app.descendants(matching: .any)["coverFlow.position"].firstMatch
        guard caption.waitForExistence(timeout: 30), position.waitForExistence(timeout: 10) else {
            app.terminate()
            return XCTFail("seed: no Cover Flow caption/position")
        }
        waitUntilStill(app.navigationBars.firstMatch, timeout: 3)
        let window = app.windows.firstMatch
        var seedPos = Int((position.value as? String) ?? "") ?? -1
        for _ in 0..<4 where seedPos < 2 || seedPos > 6 {
            let fromX: CGFloat = seedPos > 6 ? 0.25 : 0.70
            let toX: CGFloat = seedPos > 6 ? 0.65 : 0.35
            window.coordinate(withNormalizedOffset: CGVector(dx: fromX, dy: 0.50))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: toX, dy: 0.50)), withVelocity: .slow, thenHoldForDuration: 0.2)
            Thread.sleep(forTimeInterval: 0.8)
            seedPos = Int((position.value as? String) ?? "") ?? -1
        }
        let expectedPos = (position.value as? String) ?? "?"
        let expectedName = centredCover(app)?.1 ?? "?"
        print("[relaunch-loop] seeded pos=\(expectedPos) name='\(expectedName)'")
        XCTAssertTrue((2...6).contains(seedPos), "seed must land in the middle (2...6), got \(seedPos)")
        app.terminate()
        // Drop the clearing launch arg so every relaunch loads the persisted remembered game.
        app.launchArguments.removeAll { $0 == "-retroplay.coverFlowFocus" || $0 == "" }

        var offCentreCount = 0
        for i in 1...20 {
            app.launchRetroPlay()
            guard caption.waitForExistence(timeout: 30), position.waitForExistence(timeout: 10) else {
                XCTFail("relaunch \(i): no caption/position")
                app.terminate()
                continue
            }
            waitUntilStill(app.navigationBars.firstMatch, timeout: 3)
            Thread.sleep(forTimeInterval: 0.8)
            let pos = (position.value as? String) ?? "?"
            let captionText = (caption.staticTexts.allElementsBoundByIndex.first?.label ?? caption.label)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let (centre, name, midX) = centredCover(app) else {
                XCTFail("relaunch \(i): no centred cover")
                app.terminate()
                continue
            }
            let delta = centre.frame.midX - midX
            let ok = abs(delta) <= 2.0 && pos == expectedPos
            if !ok {
                offCentreCount += 1
                attachScreen("relaunch-L-offcentre-\(i)")
            }
            print("[relaunch-loop] L run=\(i)/20 pos=\(pos) (exp=\(expectedPos)) cover='\(name)' midX=\(String(format: "%.2f", centre.frame.midX)) winMidX=\(String(format: "%.2f", midX)) delta=\(String(format: "%.2f", delta)) caption='\(captionText)' ok=\(ok)")
            XCTAssertEqual(pos, expectedPos, "relaunch L \(i): expected pos=\(expectedPos) ('\(expectedName)'), got pos=\(pos) ('\(name)', delta=\(delta))")
            XCTAssertEqual(centre.frame.midX, midX, accuracy: 2.0,
                           "relaunch L \(i): cover '\(name)' midX=\(centre.frame.midX) off-centre (winMidX=\(midX), delta=\(delta), pos=\(pos))")
            app.terminate()
        }
        print("[relaunch-loop] L DONE: \(offCentreCount)/20 off-centre")

        // Also test 10 relaunches at AXXXL (where captionHeight changes coverWidth/step/margin significantly).
        let axxxlApp = XCUIApplication()
        axxxlApp.launchArguments = [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
            "-retroplay.libraryLayout", "coverFlow",
            "-RetroPlayTestCaptionAccessible", "YES",
            "-RetroPlayTitleGlitchFrame", "-1",
            "-retroplay.touchWithController", "YES",
        ]
        var axxxlOffCentre = 0
        for i in 1...10 {
            axxxlApp.launchRetroPlay()
            let c = axxxlApp.descendants(matching: .any)["coverFlow.caption"].firstMatch
            let p = axxxlApp.descendants(matching: .any)["coverFlow.position"].firstMatch
            guard c.waitForExistence(timeout: 30), p.waitForExistence(timeout: 10) else {
                XCTFail("relaunch AXXXL \(i): no caption/position")
                axxxlApp.terminate()
                continue
            }
            waitUntilStill(axxxlApp.navigationBars.firstMatch, timeout: 3)
            Thread.sleep(forTimeInterval: 0.8)
            let pos = (p.value as? String) ?? "?"
            guard let (centre, name, midX) = centredCover(axxxlApp) else {
                XCTFail("relaunch AXXXL \(i): no centred cover")
                axxxlApp.terminate()
                continue
            }
            let delta = centre.frame.midX - midX
            let ok = abs(delta) <= 2.0 && pos == expectedPos
            if !ok {
                axxxlOffCentre += 1
                attachScreen("relaunch-AXXXL-offcentre-\(i)")
            }
            print("[relaunch-loop] AXXXL run=\(i)/10 pos=\(pos) (exp=\(expectedPos)) cover='\(name)' midX=\(String(format: "%.2f", centre.frame.midX)) winMidX=\(String(format: "%.2f", midX)) delta=\(String(format: "%.2f", delta)) ok=\(ok)")
            XCTAssertEqual(pos, expectedPos, "relaunch AXXXL \(i): expected pos=\(expectedPos), got pos=\(pos) (delta=\(delta))")
            XCTAssertEqual(centre.frame.midX, midX, accuracy: 2.0,
                           "relaunch AXXXL \(i): cover '\(name)' midX=\(centre.frame.midX) off-centre (winMidX=\(midX), delta=\(delta), pos=\(pos))")
            axxxlApp.terminate()
        }
        print("[relaunch-loop] AXXXL DONE: \(axxxlOffCentre)/10 off-centre")

        // Check rotation stability at L and AXXXL.
        for (tag, category) in [("L", "UICTContentSizeCategoryL"), ("AXXXL", "UICTContentSizeCategoryAccessibilityXXXL")] {
            XCUIDevice.shared.orientation = .portrait
            let rotApp = XCUIApplication()
            rotApp.launchArguments = [
                "-UIPreferredContentSizeCategoryName", category,
                "-retroplay.libraryLayout", "coverFlow",
                "-RetroPlayTestCaptionAccessible", "YES",
                "-RetroPlayTitleGlitchFrame", "-1",
                "-retroplay.touchWithController", "YES",
            ]
            rotApp.launchRetroPlay()
            let rotCaption = rotApp.descendants(matching: .any)["coverFlow.caption"].firstMatch
            guard rotCaption.waitForExistence(timeout: 30) else {
                rotApp.terminate()
                XCTFail("rot-\(tag): no caption")
                continue
            }
            waitUntilStill(rotApp.navigationBars.firstMatch, timeout: 3)
            for (step, orient) in [("land-1", UIDeviceOrientation.landscapeLeft), ("port-1", .portrait), ("land-2", .landscapeRight), ("port-2", .portrait)] {
                XCUIDevice.shared.orientation = orient
                Thread.sleep(forTimeInterval: 1.0)
                waitUntilStill(rotApp.navigationBars.firstMatch, timeout: 3)
                if let (centre, name, midX) = centredCover(rotApp) {
                    let delta = centre.frame.midX - midX
                    print("[rot-centre] \(tag)-\(step): cover='\(name)' midX=\(String(format: "%.2f", centre.frame.midX)) winMidX=\(String(format: "%.2f", midX)) delta=\(String(format: "%.2f", delta))")
                    XCTAssertEqual(centre.frame.midX, midX, accuracy: 2.0,
                                   "rot-\(tag)-\(step): cover '\(name)' off-centre by \(delta) pt")
                } else {
                    XCTFail("rot-\(tag)-\(step): no centred cover")
                }
            }
            rotApp.terminate()
        }
    }
}
