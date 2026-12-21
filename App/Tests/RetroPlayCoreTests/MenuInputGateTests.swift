// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// Pause-menu presses made with a controller don't reach the game.
final class MenuInputGateTests: XCTestCase {
    func testMenuOpenSendsNothingToTheGame() {
        var gate = MenuInputGate()
        _ = gate.setMenuOpen(true)
        XCTAssertEqual(gate.filter(PhysicalPadState(roles: .south, leftStickX: 1)), .neutral)
    }

    func testButtonHeldWhenTheMenuClosesStaysOutUntilReleased() {
        var gate = MenuInputGate()
        _ = gate.setMenuOpen(true)
        _ = gate.filter(PhysicalPadState(roles: .south))
        // A on Resume: the menu closes with A still down.
        XCTAssertEqual(gate.setMenuOpen(false).roles, [])
        // Another button pressed meanwhile goes through; A is still held and still out.
        XCTAssertEqual(gate.filter(PhysicalPadState(roles: [.south, .east])).roles, .east)
        // Released, then pressed again: now it's a real press.
        XCTAssertEqual(gate.filter(.neutral).roles, [])
        XCTAssertEqual(gate.filter(PhysicalPadState(roles: .south)).roles, .south)
    }

    func testSticksPassOnceTheMenuIsClosed() {
        var gate = MenuInputGate()
        _ = gate.setMenuOpen(true)
        _ = gate.filter(PhysicalPadState(roles: .east, leftStickX: 0.8))
        let after = gate.setMenuOpen(false)
        XCTAssertEqual(after.leftStickX, 0.8)
        XCTAssertEqual(after.roles, [])
    }

    /// Closing the pause menu masks buttons and keys still held at that moment (pad A on Resume
    /// or keyboard Return/Start) until released, even when the close runs before the controller's
    /// value-changed callback delivers the press, and across every way the menu closes.
    @MainActor
    func testPlaySessionMasksHeldPadAndKeyboardButtonsWhenMenuCloses() async throws {
        let (paths, cleanup) = try makeSandboxPaths("menu-gate-session")
        defer { cleanup() }

        let core = InputRecordingCore(systemID: .nes)
        let input = PadInputModel(system: .nes)
        let live = LivePhysicalInput()
        let game = LibraryGame(id: UUID(), displayName: "Test", systemID: .nes, relativePath: "test.nes")
        let romURL = paths.documentsURL.appendingPathComponent("test.nes")

        let session = PlaySession(game: game, romURL: romURL, environment: PlaySessionEnvironment(
            paths: paths,
            makeCore: { core },
            validateROM: {},
            isAppActive: { true },
            inputState: { input.state },
            routeInput: { target in
                input.onChange = target.map { instance in { [weak instance] state in instance?.setInput(state) } }
            },
            releaseInput: { input.releaseAll() },
            applyPhysicalInput: { input.applyPhysical($0) },
            currentPhysicalInput: { live.state },
            attachVideo: { _ in },
            audio: { (false, false) },
            beginBackgroundTask: { _ in {} },
            waitForFirstFrame: { _, _ in },
            planSaveImport: { _, _ in preconditionFailure("unused") },
            installSave: { _, _, _, _ in preconditionFailure("unused") }
        ))
        await session.boot(autoResume: false)

        // 1. Pad A (.south) confirms Resume while the navigator poll ran ahead of valueChangedHandler:
        //    live hardware already holds .south even though applyPhysicalInput hasn't received it yet.
        session.setMenuOpen(true)
        live.state = PhysicalPadState(roles: .south)
        session.setMenuOpen(false)
        XCTAssertFalse(core.paused, "Core should resume when menu closes")
        XCTAssertEqual(core.lastInput.buttons, 0, "Pad A held on Resume must not leak into resumed core")

        // Delayed valueChangedHandler arrives with .south still down: must remain masked.
        session.applyPhysicalInput(PhysicalPadState(roles: .south))
        XCTAssertEqual(core.lastInput.buttons, 0, "Delayed .south event while still held must stay masked")

        // Another button pressed meanwhile goes through while .south stays masked.
        live.state = PhysicalPadState(roles: [.south, .east])
        session.applyPhysicalInput(live.state)
        XCTAssertEqual(core.lastInput.buttons, RetroPadInput.NES.a.rawValue)

        // Releasing .south unmasks it so the next press reaches the game.
        live.state = .neutral
        session.applyPhysicalInput(.neutral)
        live.state = PhysicalPadState(roles: .south)
        session.applyPhysicalInput(live.state)
        XCTAssertEqual(core.lastInput.buttons, RetroPadInput.NES.b.rawValue)
        live.state = .neutral
        session.applyPhysicalInput(.neutral)

        // 2. Keyboard Return (.start) held when closing the menu (via Escape or Resume):
        //    must stay masked so the game's own pause menu never opens on resume.
        session.setMenuOpen(true)
        live.state = PhysicalPadState(roles: .start)
        session.applyPhysicalInput(live.state)
        session.toggleMenuFromController()
        XCTAssertFalse(session.menuOpen)
        XCTAssertEqual(core.lastInput.buttons, 0, "Keyboard Return/Start held on close must not leak into game")
        session.applyPhysicalInput(PhysicalPadState(roles: .start))
        XCTAssertEqual(core.lastInput.buttons, 0, "Held Start must stay masked until released")
        live.state = .neutral
        session.applyPhysicalInput(.neutral)
        live.state = PhysicalPadState(roles: .start)
        session.applyPhysicalInput(live.state)
        XCTAssertEqual(core.lastInput.buttons, RetroPadInput.start.rawValue)
        live.state = .neutral
        session.applyPhysicalInput(.neutral)

        // 3. Quick Save closes the menu while a button is still held: also masked until released.
        session.setMenuOpen(true)
        live.state = PhysicalPadState(roles: .south)
        await session.quickSave()
        XCTAssertFalse(session.menuOpen)
        XCTAssertEqual(core.lastInput.buttons, 0, "Button held across quickSave close must stay masked")
        session.applyPhysicalInput(PhysicalPadState(roles: .south))
        XCTAssertEqual(core.lastInput.buttons, 0)
    }
}

@MainActor
private final class LivePhysicalInput {
    var state = PhysicalPadState.neutral
}

private final class InputRecordingCore: TestEmulatorCore, @unchecked Sendable {
    let systemID: SystemID
    let coreName = "InputRecordingCore"
    var supportsSaveState = true
    private(set) var paused = false
    private(set) var lastInput = EmulatorInputState.neutral

    init(systemID: SystemID) { self.systemID = systemID }

    func start() {}
    func pause() { paused = true }
    func resume() { paused = false }
    func stop() {}
    func setFastForward(_ enabled: Bool) {}
    func setInput(_ input: EmulatorInputState) { lastInput = input }
    func saveState(to url: URL) async throws {
        try Data("state".utf8).write(to: url)
    }
    func loadState(from url: URL) async throws {}
}
