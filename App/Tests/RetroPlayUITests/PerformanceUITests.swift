// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest

/// Speed measurements on the Simulator, from the debug build's `library.work` probe: launch to
/// the first library frame with a 2,000-game library, late frames while swiping the grid and
/// Cover Flow through it (against an idle stretch of the same length), and per system the game
/// start to its first frame, save state write and load, and the emulation loop's CPU per frame.
/// Every run uses a library of its own in the app's tmp folder (`-RetroPlayTestRoot`), so the
/// real one is never touched. Numbers go to the log as `[perf]` lines; the asserts are loose
/// bounds that only a gross regression trips (the Simulator is shared and noisy).
final class PerformanceUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    private func launch(_ root: String, reset: Bool = false, _ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-RetroPlayTestRoot", root, "-RetroPlayTestRootReset", reset ? "YES" : "NO",
                               "-retroplay.downloadBoxArt", "NO", "-RetroPlayTitleGlitchFrame", "-1"] + extra
        app.launchRetroPlay()
        return app
    }

    /// The probe's `perf.<key>` entries: count, total, worst and last milliseconds, CPU ms.
    struct Stat {
        var count = 0, total = 0.0, worst = 0.0, last = 0.0, cpu = 0.0
    }

    private func probe(_ app: XCUIApplication) -> (counts: [String: Int], perf: [String: Stat]) {
        let work = app.descendants(matching: .any)["library.work"].firstMatch
        var counts: [String: Int] = [:], perf: [String: Stat] = [:]
        for pair in ((work.exists ? work.value as? String : nil) ?? "").split(separator: " ") {
            let parts = pair.split(separator: "=")
            guard parts.count == 2 else { continue }
            let key = String(parts[0])
            if key.hasPrefix("perf.") {
                let n = parts[1].split(separator: "/").compactMap { Double($0) }
                if n.count == 5 { perf[String(key.dropFirst(5))] = Stat(count: Int(n[0]), total: n[1], worst: n[2], last: n[3], cpu: n[4]) }
            } else if let n = Int(parts[1]) {
                counts[key] = n
            }
        }
        return (counts, perf)
    }

    /// Waits (polling the probe) until `done` holds, up to `timeout` seconds.
    @discardableResult
    private func waitForProbe(_ app: XCUIApplication, timeout: TimeInterval,
                              _ done: ([String: Int], [String: Stat]) -> Bool) -> (counts: [String: Int], perf: [String: Stat]) {
        let deadline = Date().addingTimeInterval(timeout)
        var last = probe(app)
        while Date() < deadline, !done(last.counts, last.perf) {
            Thread.sleep(forTimeInterval: 0.25)
            last = probe(app)
        }
        return last
    }

    @MainActor
    private func waitForLibrary(_ app: XCUIApplication, _ context: String) {
        let settings = app.navigationBars.buttons["library.settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 120), "\(context): no library")
        XCTAssertTrue(waitFor("isHittable == true", settings, timeout: 20), "\(context): the bar didn't settle")
    }

    /// Launch to the first library frame with 2,000 games, and with 20 as the control: three
    /// launches each after a first one that writes the library.
    @MainActor
    func testLaunchWithTwoThousandGames() {
        for size in [20, 2_000] {
            let root = "perf-launch-\(size)"
            var app = launch(root, reset: true, ["-RetroPlayTestLibrarySize", "\(size)"])
            waitForLibrary(app, "\(size) first")
            app.terminate()
            var launches: [Double] = [], opens: [Double] = []
            for _ in 0..<3 {
                app = launch(root)
                waitForLibrary(app, "\(size)")
                let numbers = waitForProbe(app, timeout: 10) { _, perf in perf["Launch"] != nil }
                launches.append(numbers.perf["Launch"]?.last ?? -1)
                opens.append(numbers.perf["LibraryOpen"]?.last ?? -1)
                print("[perf] launch \(size) games: launch \(numbers.perf["Launch"]?.last ?? -1) ms, library open \(numbers.perf["LibraryOpen"]?.last ?? -1) ms (load \(numbers.perf["LibraryLoad"]?.last ?? -1)), sort \(numbers.perf["LibrarySort"].map { "\($0.count)x \($0.total) ms" } ?? "-")")
                app.terminate()
            }
            let best = launches.min() ?? -1
            print("[perf] launch \(size) games best: \(best) ms, library open best \(opens.min() ?? -1) ms")
            XCTAssertGreaterThan(best, 0, "\(size): no launch time")
            XCTAssertLessThan(best, 20_000, "\(size): launch took \(best) ms")
        }
    }

    /// Late frames while swiping through 2,000 games in the grid and in Cover Flow, against an
    /// idle stretch of the same length first.
    @MainActor
    func testScrollingTwoThousandGames() {
        for layout in ["grid", "coverFlow"] {
            let app = launch("perf-scroll", reset: false, ["-RetroPlayTestLibrarySize", "2000", "-retroplay.libraryLayout", layout])
            defer { app.terminate() }
            waitForLibrary(app, layout)
            Thread.sleep(forTimeInterval: 3)
            let window = app.windows.firstMatch
            let start = Date()
            let idle0 = probe(app)
            Thread.sleep(forTimeInterval: 6)
            let idle1 = probe(app)
            let idleSeconds = Date().timeIntervalSince(start)
            let swipeStart = Date()
            for index in 0..<12 {
                let (from, to): (CGVector, CGVector) = layout == "grid"
                    ? (CGVector(dx: 0.5, dy: 0.8), CGVector(dx: 0.5, dy: 0.25))
                    : (CGVector(dx: 0.85, dy: 0.45), CGVector(dx: 0.15, dy: 0.45))
                let (a, b) = index >= 9 ? (to, from) : (from, to)
                window.coordinate(withNormalizedOffset: a)
                    .press(forDuration: 0.02, thenDragTo: window.coordinate(withNormalizedOffset: b),
                           withVelocity: .fast, thenHoldForDuration: 0)
            }
            let remaining = idleSeconds - Date().timeIntervalSince(swipeStart)
            if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
            let swiped = probe(app)
            func delta(_ a: [String: Int], _ b: [String: Int], _ key: String) -> Int { (b[key] ?? 0) - (a[key] ?? 0) }
            func perfDelta(_ key: String) -> String {
                let a = idle1.perf[key] ?? Stat(), b = swiped.perf[key] ?? Stat()
                return "\(b.count - a.count)x \(String(format: "%.1f", b.total - a.total)) ms (worst \(b.worst))"
            }
            print("[perf] \(layout) idle \(String(format: "%.1f", idleSeconds)) s: frames \(delta(idle0.counts, idle1.counts, "frames")) late \(delta(idle0.counts, idle1.counts, "late")) lostMS \(delta(idle0.counts, idle1.counts, "lostMS")) memMB \(idle0.counts["memMB"] ?? -1)->\(idle1.counts["memMB"] ?? -1)")
            print("[perf] \(layout) swiping: frames \(delta(idle1.counts, swiped.counts, "frames")) late \(delta(idle1.counts, swiped.counts, "late")) lostMS \(delta(idle1.counts, swiped.counts, "lostMS")) memMB \(idle1.counts["memMB"] ?? -1)->\(swiped.counts["memMB"] ?? -1) coverReads \(delta(idle1.counts, swiped.counts, "coverReads")) library \(delta(idle1.counts, swiped.counts, "library")) carousel \(delta(idle1.counts, swiped.counts, "carousel")) | sort \(perfDelta("LibrarySort"))")
            XCTAssertGreaterThan(delta(idle1.counts, swiped.counts, "frames"), 0, "\(layout): the probe counted no frames")
        }
    }

    /// Per system: game start to first frame (with no save state, then resuming one), the
    /// save state write, and the emulation loop's CPU per frame (core and RetroPlay's own part).
    @MainActor
    func testGameStartSaveStatesAndFrameCost() {
        for system in ["nes", "snes", "genesis", "gba", "nds", "n64", "psp"] {
            let root = "perf-play-\(system)"
            let smoke = ["-RetroPlaySmokeSystem", system, "-RetroPlayTestLinkGames", "YES"]
            // Cold start, then five seconds of play.
            var app = launch(root, reset: true, smoke)
            var numbers = waitForProbe(app, timeout: 120) { _, perf in perf["GameStart"] != nil }
            guard let cold = numbers.perf["GameStart"] else {
                XCTFail("\(system): the game never drew a frame")
                app.terminate()
                continue
            }
            numbers = waitForProbe(app, timeout: 30) { _, perf in (perf["EmuCore"]?.count ?? 0) >= 300 }
            let core = numbers.perf["EmuCore"] ?? Stat(), host = numbers.perf["EmuHost"] ?? Stat()
            let frames = max(core.count, 1)
            app.terminate()
            // The pause menu's Save State.
            app = launch(root, smoke + ["-RetroPlaySmokeMenu", "YES"])
            let saveRow = app.buttons.labelled("Save state")
            var saved: Stat?
            if saveRow.waitForExistence(timeout: 120) {
                saveRow.tap()
                saved = waitForProbe(app, timeout: 30) { _, perf in perf["StateSave"] != nil }.perf["StateSave"]
            }
            app.terminate()
            // Start again: it resumes from that save.
            app = launch(root, smoke)
            numbers = waitForProbe(app, timeout: 120) { _, perf in perf["GameStart"] != nil && perf["StateLoad"] != nil }
            app.terminate()
            print("[perf] \(system): start \(cold.last) ms (rom load \(numbers.perf["RomLoad"]?.last ?? -1) ms), resume start \(numbers.perf["GameStart"]?.last ?? -1) ms, state save \(saved?.last ?? -1) ms, state load \(numbers.perf["StateLoad"]?.last ?? -1) ms, per frame core \(String(format: "%.2f", core.cpu / Double(frames))) ms CPU, RetroPlay \(String(format: "%.3f", host.cpu / Double(frames))) ms CPU over \(frames) frames")
            XCTAssertNotNil(saved, "\(system): no save state written")
        }
        // Leave no per-system test libraries behind.
        let app = launch("perf-play-done", reset: true)
        app.terminate()
    }
}
