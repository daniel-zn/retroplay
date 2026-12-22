// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// A long press on a cover lifts just the cover, at its own size and shape (each system's box),
/// with nothing around it; Delete in its menu asks first, in the system's own alert.
///
/// Needs a DS, a PSP and a GBA game in the library (Scripts/app-tests.sh fills it from
/// RETROPLAY_TEST_GAMES; an empty `.nds` file is enough, as no ROM is needed to long-press a cover).
final class LibraryLongPressUITests: XCTestCase {
    /// Each system's box shape (width / height) when it has no box art.
    private let systems: [(name: String, aspect: CGFloat)] = [
        ("Nintendo DS", 1.1), ("PlayStation Portable", 0.58), ("Game Boy Advance", 1.0),
    ]

    @MainActor
    func testCoverFlowPreviewIsTheCover() {
        let app = XCUIApplication()
        app.launchArguments = ["-retroplay.libraryLayout", "coverFlow", "-RetroPlaySmokePortrait", "YES"]
        app.launchRetroPlay()
        defer { app.terminate() }
        XCTAssertTrue(app.descendants(matching: .any)["coverFlow.position"].waitForExistence(timeout: 30), "no Cover Flow")
        for system in systems {
            guard let cover = bringToMiddle(app, system.name) else {
                XCTFail("no \(system.name) game in the library")
                continue
            }
            // The cover's slot at rest (the row moves under the menu).
            waitUntilStill(cover)
            let slot = cover.frame
            cover.press(forDuration: 1.2)
            let preview = app.descendants(matching: .any)["library.coverPreview"]
            guard preview.waitForExistence(timeout: 5) else {
                XCTFail("\(system.name): no preview")
                continue
            }
            waitUntilStill(preview)
            attachScreen("longpress-coverflow-\(system.name)")
            let frame = preview.frame
            print("[long-press] \(system.name): slot \(slot), preview \(frame)")
            // Every cover is as wide as its slot and as tall as its shape makes it. The system
            // may shrink the lifted preview a little to fit it above the menu (264 of 276 pt
            // on an iPhone 17 Pro), so the width gets 5% (the old 260 pt square was 16 pt off).
            XCTAssertEqual(frame.width / frame.height, system.aspect, accuracy: 0.03,
                           "\(system.name): the preview is \(frame.size), not the cover's shape")
            XCTAssertEqual(frame.width, slot.width, accuracy: slot.width * 0.05,
                           "\(system.name): the preview is \(frame.width) wide, the cover \(slot.width)")
            dismissMenu(app)
        }
    }

    /// Delete in the cover's menu asks in the system's alert; Cancel keeps the game.
    @MainActor
    func testDeleteAsksInTheSystemAlert() {
        let app = XCUIApplication()
        app.launchArguments = ["-retroplay.libraryLayout", "coverFlow", "-RetroPlaySmokePortrait", "YES"]
        app.launchRetroPlay()
        defer { app.terminate() }
        XCTAssertTrue(app.descendants(matching: .any)["coverFlow.position"].waitForExistence(timeout: 30), "no Cover Flow")
        guard let cover = bringToMiddle(app, "Game Boy Advance") else { return XCTFail("no GBA game") }
        let label = cover.label
        cover.press(forDuration: 1.2)
        let delete = app.buttons.labelled("Delete")
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "no Delete in the menu")
        delete.tap()
        let alert = app.alerts["Delete Game?"]
        let shown = alert.waitForExistence(timeout: 5)
        XCTAssertFalse(app.descendants(matching: .any)["controllerAlert"].exists,
                       "Touch-only delete should present the native system alert, not the controller card")
        attachScreen("alert-delete-game")
        // Cancel, whichever way it's drawn, so the game stays.
        let cancel = shown ? alert.buttons["Cancel"] : app.buttons.labelled("Cancel")
        if cancel.waitForExistence(timeout: 3) { cancel.tap() }
        XCTAssertTrue(shown, "Delete didn't ask in the system's alert")
        XCTAssertTrue(app.buttons[label].waitForExistence(timeout: 5), "Cancel deleted the game")
    }

    /// The grid's long press: a screenshot per system (the lift's shape isn't in the
    /// accessibility tree, so it's judged by eye).
    @MainActor
    func testGridPreviewShots() {
        let app = XCUIApplication()
        app.launchArguments = ["-retroplay.libraryLayout", "grid", "-RetroPlaySmokePortrait", "YES"]
        app.launchRetroPlay()
        defer { app.terminate() }
        for system in systems {
            guard let tile = gridTile(app, system.name) else {
                XCTFail("no \(system.name) tile")
                continue
            }
            tile.press(forDuration: 1.2)
            Thread.sleep(forTimeInterval: 1)
            attachScreen("longpress-grid-\(system.name)")
            dismissMenu(app)
        }
    }

    /// Moves the row until a cover of `system` is in the middle; that cover's button. The covers are listed in
    /// row order and `coverFlow.position` is the middle one's index.
    @MainActor
    private func bringToMiddle(_ app: XCUIApplication, _ system: String) -> XCUIElement? {
        let position = app.descendants(matching: .any)["coverFlow.position"]
        let centre = app.windows.firstMatch.frame.midX
        // Only the covers near the middle are in the accessibility tree (a library can hold
        // more): the middle one is the cover nearest the screen's centre, and a game further
        // off is looked for towards the start first, then towards the end.
        var towardsStart = true
        for _ in 0..<12 {
            guard position.exists, let before = position.value as? String else { return nil }
            let covers = app.buttons.allElementsBoundByIndex.filter { $0.label.contains(", ") && $0.frame.height > 100 }
            print("[long-press] middle \(before) of \(covers.map { "\($0.label) \(Int($0.frame.midX))" })")
            guard let middle = covers.min(by: { abs($0.frame.midX - centre) < abs($1.frame.midX - centre) }) else { return nil }
            if middle.label.hasSuffix(", \(system)") { return middle }
            let from = middle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            // Dragged the distance between their slots and held (no fling): a tap at a side
            // cover's frame can land on the middle one, which stacks over its slot.
            let distance: CGFloat
            if let target = covers.first(where: { $0.label.hasSuffix(", \(system)") }) {
                distance = middle.frame.midX - target.frame.midX
            } else {
                let sides = covers.map { abs($0.frame.midX - middle.frame.midX) }.filter { $0 > 1 }
                distance = (towardsStart ? 1 : -1) * 3 * (sides.min() ?? 40)
            }
            // Kept on screen (a drag that ends off it doesn't move the row); the next turn goes on.
            let step = max(-0.8 * centre, min(0.8 * centre, distance))
            from.press(forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: step, dy: 0)),
                       withVelocity: .slow, thenHoldForDuration: 0.3)
            Thread.sleep(forTimeInterval: 1.5)
            if position.value as? String == before { towardsStart.toggle() }   // at an end
        }
        return nil
    }

    /// The grid's tile for a game of `system`, scrolled to: down first, then back up.
    @MainActor
    private func gridTile(_ app: XCUIApplication, _ system: String) -> XCUIElement? {
        let tile = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", ", \(system)")).firstMatch
        if tile.waitForExistence(timeout: 30), tile.isHittable { return tile }
        for down in [true, true, true, true, false, false, false, false, false, false] {
            down ? app.swipeUp() : app.swipeDown()
            Thread.sleep(forTimeInterval: 0.8)
            if tile.exists, tile.isHittable { return tile }
        }
        return nil
    }

    @MainActor
    private func dismissMenu(_ app: XCUIApplication) {
        // Below the status bar (a tap there doesn't reach the menu) and clear of the lifted
        // cover and its menu: the game count's line. Tapped again until the menu has gone.
        let delete = app.buttons.labelled("Delete")
        for _ in 0..<3 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
            Thread.sleep(forTimeInterval: 1)
            if !delete.exists { return }
        }
        XCTFail("the cover's menu stayed open")
    }
}
