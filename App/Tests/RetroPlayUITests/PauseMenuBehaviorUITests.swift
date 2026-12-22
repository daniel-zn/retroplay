// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// Behaviour and layout checks for the pause menu across orientations, Dynamic Type,
/// light/dark appearance, destructive-action ordering, keyboard navigation, rotation,
/// Home/return, and Quit.
final class PauseMenuBehaviorUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    private func launchPaused(
        orientation: UIDeviceOrientation = .portrait,
        size: String = "UICTContentSizeCategoryL",
        appearance: String = "dark",
        menuKeys: String? = nil
    ) -> XCUIApplication {
        XCUIDevice.shared.orientation = orientation
        let app = XCUIApplication()
        var args = [
            "-UIPreferredContentSizeCategoryName", size,
            "-retroplay.appearance", appearance,
            "-RetroPlaySmokeSystem", "nes",
            "-RetroPlaySmokeMenu", "YES",
            "-retroplay.touchWithController", "YES",
            "-RetroPlayTitleGlitchFrame", "-1",
        ]
        if let menuKeys {
            args += ["-RetroPlaySmokeMenuKeys", menuKeys]
        }
        app.launchArguments = args
        app.launchRetroPlay()
        let resume = app.buttons.labelled("Resume")
        XCTAssertTrue(resume.waitForExistence(timeout: 45), "Pause menu did not appear")
        if menuKeys == nil {
            let menu = app.descendants(matching: .any)["playMenu"].firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 10), "playMenu container missing")
            waitUntilStill(menu)
        }
        return app
    }

    @MainActor
    private func menuItem(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label ==[c] %@ OR label BEGINSWITH[c] %@", label, label + ","))
            .firstMatch
    }

    @MainActor
    private func waitForCondition(timeout: TimeInterval = 5, _ check: @escaping @MainActor () -> Bool) -> Bool {
        let predicate = NSPredicate { _, _ in MainActor.assumeIsolated { check() } }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    /// With Saves and Options collapsed, every top-level action from Resume to Quit Game fits inside the card without scrolling, stays centred clear of the notch/Dynamic Island, keeps quick-action circles symmetric, and aligns Saves and Options across portrait and landscape at default and large Dynamic Type.
    @MainActor
    func testClosedMenuFitsWithoutScrollingInPortraitAndLandscape() {
        let cases: [(UIDeviceOrientation, String, String)] = [
            (.portrait, "UICTContentSizeCategoryL", "portrait-default"),
            (.portrait, "UICTContentSizeCategoryAccessibilityXXXL", "portrait-ax5"),
            (.landscapeLeft, "UICTContentSizeCategoryL", "landscape-default"),
            (.landscapeLeft, "UICTContentSizeCategoryAccessibilityXXXL", "landscape-ax5"),
        ]
        for (orientation, size, name) in cases {
            let app = launchPaused(orientation: orientation, size: size)
            defer { app.terminate() }

            let window = app.windows.firstMatch.frame
            let menu = app.descendants(matching: .any)["playMenu"].firstMatch
            let card = menu.frame
            attachScreen("behavior-\(name)-closed")

            XCTAssertTrue(window.insetBy(dx: -1, dy: -1).contains(card),
                          "\(name): menu \(card) runs outside window \(window)")
            XCTAssertEqual(card.midX, window.midX, accuracy: 6,
                           "\(name): menu \(card) is not horizontally centred in \(window)")
            if orientation.isLandscape {
                // Keep clear of the leading/trailing notch or Dynamic Island safe area.
                XCTAssertGreaterThanOrEqual(card.minX, window.minX + 40,
                                            "\(name): menu \(card) encroaches on leading safe area of \(window)")
                XCTAssertLessThanOrEqual(card.maxX, window.maxX - 40,
                                         "\(name): menu \(card) encroaches on trailing safe area of \(window)")
            } else {
                XCTAssertGreaterThanOrEqual(card.minY, window.minY + 44,
                                            "\(name): menu \(card) encroaches on top safe area of \(window)")
            }

            let visible = card.intersection(window).insetBy(dx: 4, dy: 4)
            for label in ["Resume", "Save State", "Quick Load", "Saves", "Options", "Quit Game"] {
                let item = menuItem(app, label)
                XCTAssertTrue(item.exists, "\(name): “\(label)” missing")
                XCTAssertTrue(visible.contains(item.frame),
                              "\(name): “\(label)” \(item.frame) is clipped or scrolled out of closed card \(visible)")
            }

            // Quick-action circles match size and sit symmetrically around the card's centre line.
            let saveButton = app.buttons.labelled("Save State")
            let quickLoadButton = app.buttons.labelled("Quick Load")
            let airPlay = app.descendants(matching: .any).labelled("AirPlay display")
            XCTAssertTrue(saveButton.exists && quickLoadButton.exists && airPlay.exists,
                          "\(name): quick-action circles missing")
            XCTAssertEqual(saveButton.frame.width, airPlay.frame.width, accuracy: 3,
                           "\(name): Save State (\(saveButton.frame.size)) and AirPlay (\(airPlay.frame.size)) widths diverge")
            XCTAssertEqual(saveButton.frame.height, airPlay.frame.height, accuracy: 3,
                           "\(name): Save State (\(saveButton.frame.size)) and AirPlay (\(airPlay.frame.size)) heights diverge")
            XCTAssertEqual(quickLoadButton.frame.width, saveButton.frame.width, accuracy: 3,
                           "\(name): Quick Load (\(quickLoadButton.frame.size)) and Save State (\(saveButton.frame.size)) widths diverge")
            XCTAssertEqual(quickLoadButton.frame.height, saveButton.frame.height, accuracy: 3,
                           "\(name): Quick Load (\(quickLoadButton.frame.size)) and Save State (\(saveButton.frame.size)) heights diverge")
            let pairMidX = (saveButton.frame.midX + airPlay.frame.midX) / 2
            XCTAssertEqual(pairMidX, card.midX, accuracy: 3,
                           "\(name): quick-action pair midX \(pairMidX) not centred on card midX \(card.midX)")
            XCTAssertEqual(quickLoadButton.frame.midX, card.midX, accuracy: 3,
                           "\(name): Quick Load midX \(quickLoadButton.frame.midX) not centred on card midX \(card.midX)")

            // Saves and Options disclosure rows align on both leading and trailing edges.
            let saves = menuItem(app, "Saves")
            let options = menuItem(app, "Options")
            XCTAssertEqual(saves.frame.minX, options.frame.minX, accuracy: 2,
                           "\(name): Saves (\(saves.frame)) and Options (\(options.frame)) leading edges diverge")
            XCTAssertEqual(saves.frame.maxX, options.frame.maxX, accuracy: 2,
                           "\(name): Saves (\(saves.frame)) and Options (\(options.frame)) trailing edges diverge")
        }
    }

    /// Inside Saves, non-destructive Import precedes destructive Reset in layout and reading order.
    @MainActor
    func testSavesDestructiveResetIsLast() {
        let app = launchPaused(orientation: .portrait)
        defer { app.terminate() }

        let saves = menuItem(app, "Saves")
        saves.tap()
        let importButton = app.buttons.labelled("Import Battery Save…")
        let resetButton = app.buttons.labelled("Reset")
        XCTAssertTrue(importButton.waitForExistence(timeout: 5), "Import button missing in Saves")
        XCTAssertTrue(resetButton.waitForExistence(timeout: 5), "Reset button missing in Saves")
        waitUntilStill(resetButton)
        attachScreen("behavior-saves-order")

        let importBeforeReset = importButton.frame.maxX <= resetButton.frame.minX + 1
            || importButton.frame.maxY <= resetButton.frame.minY + 1
        XCTAssertTrue(importBeforeReset,
                      "Destructive Reset (\(resetButton.frame)) should come after Import (\(importButton.frame))")
    }

    /// Hardware keyboard navigation routed through `GameControllerInput` -> `ControllerNavigator` moves focus in order, expands Saves on Return, and dismisses the menu on Escape.
    @MainActor
    func testKeyboardNavigation() {
        // 1. Up normalizes focus to Resume, Down -> Save State -> Saves, Return expands Saves.
        do {
            let app = launchPaused(orientation: .portrait, menuKeys: "up,down,down,return")
            defer { app.terminate() }

            let reset = app.buttons.labelled("Reset")
            let importButton = app.buttons.labelled("Import Battery Save…")
            XCTAssertTrue(reset.waitForExistence(timeout: 10),
                          "Keyboard Up/Down/Down/Return through GameControllerInput did not expand Saves")
            XCTAssertTrue(importButton.exists, "Import Battery Save missing after keyboard expand")
            attachScreen("behavior-keyboard-saves-open")
        }

        // 2. Escape dismisses the pause menu through GameControllerInput.onMenu.
        do {
            let app = launchPaused(orientation: .portrait, menuKeys: "escape")
            defer { app.terminate() }

            let resume = app.buttons.labelled("Resume")
            XCTAssertTrue(resume.waitForNonExistence(timeout: 10),
                          "Keyboard Escape through GameControllerInput did not dismiss the pause menu")
        }
    }

    /// Focus rings on the Saves disclosure header and Options sub-rows span the full row width (matching Resume) in both portrait and landscape.
    @MainActor
    func testFocusRingSpansFullRowOnSavesAndOptionsSubRows() {
        for (orientation, name) in [(UIDeviceOrientation.portrait, "portrait"),
                                    (.landscapeLeft, "landscape")] {
            // 1. Focus on Saves disclosure header (Up -> Resume, Down -> Save State -> Saves).
            do {
                let app = launchPaused(orientation: orientation, menuKeys: "up,down,down")
                defer { app.terminate() }

                let menu = app.descendants(matching: .any)["playMenu"].firstMatch
                let resume = app.buttons.labelled("Resume")
                let saves = menuItem(app, "Saves")
                XCTAssertTrue(menu.waitForExistence(timeout: 10) && resume.exists && saves.exists,
                              "\(name): top-level rows missing")

                let savesSpan = waitForAccentRing(
                    rowFrame: { saves.frame },
                    cardFrame: { menu.frame },
                    landscape: orientation.isLandscape,
                    timeout: 8
                )
                attachScreen("behavior-focus-\(name)-saves")
                XCTAssertNotNil(savesSpan, "\(name): Saves focus ring not visible")
                if let span = savesSpan {
                    let ringWidth = span.maxX - span.minX
                    XCTAssertGreaterThanOrEqual(
                        ringWidth,
                        resume.frame.width * 0.85,
                        "\(name): Saves focus ring width \(ringWidth) hugs label instead of spanning row (\(resume.frame.width))"
                    )
                }
            }

            // 2. Focus on first Options sub-row (Haptics) via Down -> Options, Space -> expand, Down -> Haptics.
            do {
                let app = launchPaused(orientation: orientation, menuKeys: "up,down,down,down,space,down")
                defer { app.terminate() }

                let menu = app.descendants(matching: .any)["playMenu"].firstMatch
                let resume = app.buttons.labelled("Resume")
                let haptics = app.switches["Haptics"].firstMatch
                XCTAssertTrue(haptics.waitForExistence(timeout: 10),
                              "\(name): Options did not expand via Space through GameControllerInput")
                waitUntilStill(haptics)

                let hapticsSpan = waitForAccentRing(
                    rowFrame: { haptics.frame },
                    cardFrame: { menu.frame },
                    landscape: orientation.isLandscape,
                    timeout: 6
                )
                attachScreen("behavior-focus-\(name)-options-row")
                XCTAssertNotNil(hapticsSpan, "\(name): Options sub-row (Haptics) focus ring not visible")
                if let span = hapticsSpan {
                    let ringWidth = span.maxX - span.minX
                    XCTAssertGreaterThanOrEqual(
                        ringWidth,
                        resume.frame.width * 0.85,
                        "\(name): Haptics focus ring width \(ringWidth) does not span row (\(resume.frame.width))"
                    )
                }
            }
        }
    }

    @MainActor
    private func waitForAccentRing(
        rowFrame: () -> CGRect,
        cardFrame: () -> CGRect,
        landscape: Bool,
        timeout: TimeInterval
    ) -> (minX: CGFloat, maxX: CGFloat)? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let rf = rowFrame(), cf = cardFrame()
            if !rf.isEmpty, !cf.isEmpty {
                let shot = XCUIScreen.main.screenshot().image
                if let span = Self.accentRingSpan(shot, rowFrame: rf, cardFrame: cf, landscape: landscape) {
                    return span
                }
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return nil
    }

    /// Measures the horizontal extent (in points) of the magenta `RetroPlayTheme.accent` focus
    /// ring around `rowFrame` within `cardFrame`. Returns nil if no ring pixels are drawn.
    private static func accentRingSpan(
        _ image: UIImage,
        rowFrame: CGRect,
        cardFrame: CGRect,
        landscape: Bool
    ) -> (minX: CGFloat, maxX: CGFloat)? {
        guard let cg = image.cgImage else { return nil }
        let scale = CGFloat(max(cg.width, cg.height)) / max(image.size.width, image.size.height)
        let width = cg.width, height = cg.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(
            data: &data, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        let logicalW = landscape && width < height ? height : width
        let logicalH = landscape && width < height ? width : height
        func isAccent(_ x: Int, _ y: Int) -> Bool {
            guard x >= 0, x < logicalW, y >= 0, y < logicalH else { return false }
            let (px, py) = landscape && width < height ? (width - 1 - y, x) : (x, y)
            let i = (py * width + px) * 4
            let r = Int(data[i]), g = Int(data[i + 1]), b = Int(data[i + 2])
            return r > 170 && g < 115 && b > 105 && (r - g) > 85
        }

        // Scan the top/bottom border bands of the ring (3..7 pt outside rowFrame vertically)
        // so pink controls inside the row (like an ON UISwitch) don't masquerade as the ring.
        let xStart = max(0, Int((cardFrame.minX + 4) * scale))
        let xEnd = min(logicalW - 1, Int((cardFrame.maxX - 4) * scale))
        let topBand = max(0, Int((rowFrame.minY - 7) * scale))...min(logicalH - 1, Int((rowFrame.minY - 1) * scale))
        let bottomBand = max(0, Int((rowFrame.maxY + 1) * scale))...min(logicalH - 1, Int((rowFrame.maxY + 7) * scale))

        var minX = Int.max
        var maxX = Int.min
        for band in [topBand, bottomBand] {
            for y in band {
                for x in xStart...xEnd where isAccent(x, y) {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                }
            }
        }
        guard minX < maxX else { return nil }
        return (CGFloat(minX) / scale, CGFloat(maxX) / scale)
    }

    /// Rotating between portrait and landscape while the pause menu is open keeps it centred, clear of safe areas, unclipped, and responsive.
    @MainActor
    func testRotationWhileOpenStaysCenteredAndUnclipped() {
        let app = launchPaused(orientation: .portrait)
        defer { app.terminate() }

        let menu = app.descendants(matching: .any)["playMenu"].firstMatch
        let resume = app.buttons.labelled("Resume")
        let quit = app.buttons.labelled("Quit Game")
        attachScreen("behavior-rotate-1-portrait")

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitForCondition(timeout: 5) {
            let f = app.windows.firstMatch.frame
            return f.width > f.height
        }, "Window did not rotate to landscape")
        waitUntilStill(menu)
        attachScreen("behavior-rotate-2-landscape")

        let landscapeWindow = app.windows.firstMatch.frame
        let landscapeCard = menu.frame
        XCTAssertEqual(landscapeCard.midX, landscapeWindow.midX, accuracy: 6,
                       "Rotated landscape menu \(landscapeCard) is off-centre in \(landscapeWindow)")
        XCTAssertTrue(landscapeCard.insetBy(dx: 4, dy: 4).contains(resume.frame),
                      "Resume \(resume.frame) clipped after rotating to landscape \(landscapeCard)")
        XCTAssertTrue(landscapeCard.insetBy(dx: 4, dy: 4).contains(quit.frame),
                      "Quit Game \(quit.frame) clipped after rotating to landscape \(landscapeCard)")

        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(waitForCondition(timeout: 5) {
            let f = app.windows.firstMatch.frame
            return f.height > f.width
        }, "Window did not rotate back to portrait")
        waitUntilStill(menu)
        attachScreen("behavior-rotate-3-portrait-again")

        let portraitCard = menu.frame
        XCTAssertTrue(portraitCard.insetBy(dx: 4, dy: 4).contains(quit.frame),
                      "Quit Game \(quit.frame) clipped after rotating back to portrait \(portraitCard)")

        resume.tap()
        XCTAssertTrue(resume.waitForNonExistence(timeout: 5),
                      "Resume did not close the pause menu after rotation")
    }

    /// Pause menu stays readable and properly styled in both light and dark app appearance.
    @MainActor
    func testLightAndDarkModeAppearance() {
        for appearance in ["light", "dark"] {
            let app = launchPaused(orientation: .portrait, appearance: appearance)
            defer { app.terminate() }
            attachScreen("behavior-appearance-\(appearance)-closed")

            menuItem(app, "Saves").tap()
            let reset = app.buttons.labelled("Reset")
            XCTAssertTrue(reset.waitForExistence(timeout: 5), "\(appearance): Saves did not open")
            let options = menuItem(app, "Options")
            waitUntilStill(options)
            options.tap()
            let haptics = app.switches["Haptics"].firstMatch
            XCTAssertTrue(haptics.waitForExistence(timeout: 5), "\(appearance): Options did not open")
            waitUntilStill(haptics)
            attachScreen("behavior-appearance-\(appearance)-open")
        }
    }

    /// Quick Load is disabled with no saves, enables once a save exists, loads and closes the menu on tap, and is reached by right-arrow from Save State where Return loads.
    @MainActor
    func testQuickLoadDisabledWithoutSavesAndLoadsWithSave() {
        // Ensure a clean no-saves starting state before asserting disabled behaviour.
        func resetSavesIfNeeded() {
            let cleanup = launchPaused(orientation: .portrait)
            defer { cleanup.terminate() }
            guard cleanup.buttons.labelled("Quick Load").isEnabled else { return }
            menuItem(cleanup, "Saves").tap()
            let reset = cleanup.buttons.labelled("Reset")
            if reset.waitForExistence(timeout: 5) {
                reset.tap()
                let confirm = cleanup.alerts.firstMatch.buttons.labelled("Reset")
                if confirm.waitForExistence(timeout: 5) {
                    confirm.tap()
                    _ = cleanup.buttons.labelled("Resume").waitForNonExistence(timeout: 10)
                }
            }
        }
        resetSavesIfNeeded()
        defer { resetSavesIfNeeded() }

        // 1. Without a save: Quick Load is disabled in portrait and landscape, and tapping it keeps the menu open.
        do {
            let app = launchPaused(orientation: .portrait)
            defer { app.terminate() }
            let quickLoad = app.buttons.labelled("Quick Load")
            let resume = app.buttons.labelled("Resume")
            XCTAssertTrue(quickLoad.exists, "Quick Load missing without saves")
            XCTAssertFalse(quickLoad.isEnabled, "Quick Load must be disabled without saves")
            attachScreen("quickload-no-save-portrait")
            quickLoad.tap()
            XCTAssertTrue(resume.exists, "Tapping disabled Quick Load must not close the menu")

            XCUIDevice.shared.orientation = .landscapeLeft
            XCTAssertTrue(waitForCondition(timeout: 5) {
                let f = app.windows.firstMatch.frame
                return f.width > f.height
            }, "Window did not rotate to landscape")
            let menu = app.descendants(matching: .any)["playMenu"].firstMatch
            waitUntilStill(menu)
            XCTAssertFalse(quickLoad.isEnabled, "Quick Load must stay disabled in landscape without saves")
            attachScreen("quickload-no-save-landscape")

            // Save a state now so subsequent checks have a real save on disk.
            app.buttons.labelled("Save State").tap()
            XCTAssertTrue(resume.waitForNonExistence(timeout: 10), "Save State did not close the pause menu")
        }

        // 2. With a save: Quick Load is enabled in portrait and landscape, and tapping it closes the menu.
        do {
            let app = launchPaused(orientation: .portrait)
            defer { app.terminate() }
            let quickLoad = app.buttons.labelled("Quick Load")
            let resume = app.buttons.labelled("Resume")
            XCTAssertTrue(quickLoad.exists && quickLoad.isEnabled, "Quick Load must be enabled when a save exists")
            attachScreen("quickload-with-save-portrait")

            XCUIDevice.shared.orientation = .landscapeLeft
            XCTAssertTrue(waitForCondition(timeout: 5) {
                let f = app.windows.firstMatch.frame
                return f.width > f.height
            }, "Window did not rotate to landscape")
            let menu = app.descendants(matching: .any)["playMenu"].firstMatch
            waitUntilStill(menu)
            XCTAssertTrue(quickLoad.isEnabled, "Quick Load must stay enabled in landscape with a save")
            attachScreen("quickload-with-save-landscape")

            quickLoad.tap()
            XCTAssertTrue(resume.waitForNonExistence(timeout: 10), "Quick Load did not close the pause menu")
        }

        // 3. Controller/keyboard focus reaches Quick Load via Up -> Down -> Right, and Return loads & closes.
        do {
            let app = launchPaused(orientation: .portrait, menuKeys: "up,down,right")
            defer { app.terminate() }
            let menu = app.descendants(matching: .any)["playMenu"].firstMatch
            let quickLoad = app.buttons.labelled("Quick Load")
            XCTAssertTrue(menu.waitForExistence(timeout: 10) && quickLoad.isEnabled, "Quick Load missing for focus test")
            let ring = waitForAccentRing(
                rowFrame: { quickLoad.frame },
                cardFrame: { menu.frame },
                landscape: false,
                timeout: 8
            )
            attachScreen("quickload-focus-portrait")
            XCTAssertNotNil(ring, "Focus ring not visible on Quick Load after Up -> Down -> Right")
        }

        do {
            let app = launchPaused(orientation: .portrait, menuKeys: "up,down,right,return")
            defer { app.terminate() }
            let resume = app.buttons.labelled("Resume")
            XCTAssertTrue(resume.waitForNonExistence(timeout: 10),
                          "Return on focused Quick Load did not load and close the pause menu")
        }
    }

    /// Going to the Home screen and returning keeps the pause menu open; tapping Quit Game returns cleanly to the library.
    @MainActor
    func testHomeAndReturnKeepsMenuOpenAndQuitReturnsToLibrary() {
        let app = launchPaused(orientation: .portrait)
        defer { app.terminate() }

        let resume = app.buttons.labelled("Resume")
        let quit = app.buttons.labelled("Quit Game")
        XCTAssertTrue(quit.exists && quit.isHittable)

        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertTrue(springboard.wait(for: .runningForeground, timeout: 10), "Did not reach Home screen")

        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "RetroPlay did not return to foreground")
        XCTAssertTrue(resume.waitForExistence(timeout: 10) && resume.isHittable,
                      "Pause menu did not remain open after returning from Home")
        XCTAssertTrue(quit.exists && quit.isHittable,
                      "Quit Game not hittable after returning from Home")
        attachScreen("behavior-after-home-return")

        quit.tap()
        let settings = app.buttons["library.settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 20),
                      "Quit Game did not return to the library")
        attachScreen("behavior-after-quit")

        // Put the smoke ROM back to its clean no-saves state so subsequent tests see "No saves yet".
        let cleanup = launchPaused(orientation: .portrait)
        defer { cleanup.terminate() }
        menuItem(cleanup, "Saves").tap()
        let reset = cleanup.buttons.labelled("Reset")
        if reset.waitForExistence(timeout: 5) {
            reset.tap()
            let confirm = cleanup.alerts.firstMatch.buttons.labelled("Reset")
            if confirm.waitForExistence(timeout: 5) {
                confirm.tap()
                _ = cleanup.buttons.labelled("Resume").waitForNonExistence(timeout: 10)
            }
        }
    }
}
