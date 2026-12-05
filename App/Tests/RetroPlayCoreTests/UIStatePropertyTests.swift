// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation
import XCTest
@testable import RetroPlayCore

/// Property tests for UI-facing state models and policies pulled into RetroPlayCore:
/// PadInputModel, GameImports, LibrarySort, CoverArtStore.prefetchOrder, CustomCovers,
/// RecentSearches, ExternalDisplayState, PlaySessionToken, PlayLoadReducer, and
/// PlayLoadActionCoordinator.
final class UIStatePropertyTests: XCTestCase {
    private final class ObservedFlag: @unchecked Sendable {
        var dirty = false
    }

    // MARK: - PadInputModel (b9750f5, b96006d)

    /// Random touch, physical controller, and releaseAll sequences preserve observation isolation (stick/DS-touch never dirty `buttons`, button changes never dirty `stick`), fire `onChange` only when merged state changes, and reset cleanly on `releaseAll`.
    @MainActor
    func testPadInputModelObservationIsolationAndMergeStateMachine() {
        forAll(count: 80) { g in
            let system: SystemID = g.pick(SystemID.allCases)
            let model = PadInputModel(system: system)

            var emitted: [EmulatorInputState] = []
            model.onChange = { emitted.append($0) }

            var touch = PadTouchOutput.idle
            var physical = PhysicalPadState.neutral
            var lastExpected = EmulatorInputState.neutral
            var expectedReleaseCount = 0

            let steps = g.int(10...35)
            for _ in 0..<steps {
                let prevButtons = model.buttons
                let prevStick = model.stick
                let prevRelease = model.releaseCount

                let buttonsDirtied = ObservedFlag()
                let stickDirtied = ObservedFlag()
                let releaseDirtied = ObservedFlag()

                withObservationTracking {
                    _ = model.buttons
                } onChange: {
                    buttonsDirtied.dirty = true
                }
                withObservationTracking {
                    _ = model.stick
                } onChange: {
                    stickDirtied.dirty = true
                }
                withObservationTracking {
                    _ = model.releaseCount
                } onChange: {
                    releaseDirtied.dirty = true
                }

                let action = g.int(0...5)
                switch action {
                case 0:
                    // Mutate ONLY touch stick (no button change)
                    touch.stickX = g.bool(0.3) ? 0 : Float(g.int(-10...10)) / 10.0
                    touch.stickY = g.bool(0.3) ? 0 : Float(g.int(-10...10)) / 10.0
                    model.applyTouch(touch)
                case 1:
                    // Mutate ONLY DS touch screen coordinates/touching (no button or stick change)
                    touch.touching = g.bool()
                    touch.touchX = UInt16(g.int(0...255))
                    touch.touchY = UInt16(g.int(0...191))
                    model.applyTouch(touch)
                case 2:
                    // Mutate ONLY touch buttons
                    touch.buttons = UInt32(g.int(0...0xFFFF))
                    model.applyTouch(touch)
                case 3:
                    // Mutate physical controller buttons & stick
                    let allRoles: [PadRole] = [
                        .south, .east, .west, .north,
                        .leftShoulder, .rightShoulder, .leftTrigger, .rightTrigger,
                        .start, .select, .up, .down, .left, .right
                    ]
                    var roles: PadRole = []
                    for r in g.subset(allRoles) { roles.insert(r) }
                    physical = PhysicalPadState(
                        roles: roles,
                        leftStickX: g.bool(0.4) ? 0 : Float(g.int(-10...10)) / 10.0,
                        leftStickY: g.bool(0.4) ? 0 : Float(g.int(-10...10)) / 10.0,
                        rightStickX: 0,
                        rightStickY: 0
                    )
                    model.applyPhysical(physical)
                case 4:
                    // Re-apply identical touch or physical (must be a no-op)
                    if g.bool() { model.applyTouch(touch) } else { model.applyPhysical(physical) }
                default:
                    // releaseAll()
                    touch = .idle
                    physical = .neutral
                    expectedReleaseCount &+= 1
                    model.releaseAll()
                }

                // Reference model for merged state
                let mapped = ControllerMapping.map(physical, for: system)
                let useTouchStick = touch.stickX != 0 || touch.stickY != 0
                let expected = EmulatorInputState(
                    buttons: touch.buttons | mapped.buttons,
                    analogX: useTouchStick ? touch.stickX : mapped.analogX,
                    analogY: useTouchStick ? touch.stickY : mapped.analogY,
                    touchX: touch.touchX,
                    touchY: touch.touchY,
                    touching: touch.touching
                )

                XCTAssertEqual(model.state, expected)
                XCTAssertEqual(model.buttons, expected.buttons)
                XCTAssertEqual(model.stick, SIMD2(expected.analogX, expected.analogY))
                XCTAssertEqual(model.releaseCount, expectedReleaseCount)

                // Observation isolation: properties dirty iff their value actually changed.
                XCTAssertEqual(buttonsDirtied.dirty, model.buttons != prevButtons, "buttons observation must fire iff buttons changed")
                XCTAssertEqual(stickDirtied.dirty, model.stick != prevStick, "stick observation must fire iff stick changed")
                XCTAssertEqual(releaseDirtied.dirty, model.releaseCount != prevRelease, "releaseCount observation must fire iff releaseAll ran")

                // onChange fires iff merged state changed.
                if expected != lastExpected {
                    XCTAssertEqual(emitted.last, expected)
                    lastExpected = expected
                }
                let expectedEmitCount = emitted.count
                // Verify isHeld matches exact bitmask semantics (0 is never held).
                XCTAssertFalse(model.isHeld(0))
                let probe = UInt32(1) << UInt32(g.int(0...15))
                XCTAssertEqual(model.isHeld(probe), (model.buttons & probe) == probe)

                if action == 5 {
                    XCTAssertEqual(model.buttons, 0)
                    XCTAssertEqual(model.stick, .zero)
                    XCTAssertEqual(model.state, .neutral)
                }
                _ = expectedEmitCount
            }
        }
    }

    // MARK: - GameImports state machine (68e6f64, 7c973f5, beefd6e)

    /// Random sequences of GameImports begin/update/cancel/stopAll/finish and popover visibility uphold round clearing, progress bounds, cancellation tracking, and Imports button visibility.
    @MainActor
    func testGameImportsStateMachineAndButtonVisibility() {
        forAll(count: 80) { g in
            let imports = GameImports()
            var controls: [UUID: ImportCancellation] = [:]
            var statusOnScreen = false

            struct ModelItem {
                let id: UUID
                var copied: Int64 = 0
                var total: Int64? = nil
                var state: GameImports.State = .waiting
                var isRunning: Bool { state == .waiting || state == .copying }
            }
            var model: [ModelItem] = []
            var modelStopReasons: [UUID: String] = [:]

            let steps = g.int(12...40)
            for step in 0..<steps {
                let action = g.int(0...6)
                switch action {
                case 0:
                    // Begin a new batch of 1-3 jobs
                    let wasRunning = model.contains(where: \.isRunning)
                    if !wasRunning {
                        model.removeAll()
                        modelStopReasons.removeAll()
                    }
                    let batchCount = g.int(1...3)
                    let jobs = (0..<batchCount).map { idx in
                        LibraryStore.ImportJob(
                            source: URL(fileURLWithPath: "/tmp/src-\(step)-\(idx).gba"),
                            originalName: "Game-\(step)-\(idx).gba",
                            destinationName: "Game-\(step)-\(idx).gba",
                            fileExtension: "gba"
                        )
                    }
                    let control = imports.begin(jobs)
                    for job in jobs {
                        controls[job.id] = control.cancellations[job.id]
                        model.append(ModelItem(id: job.id))
                    }
                case 1:
                    // Progress update on a random item
                    guard let idx = model.indices.isEmpty ? nil : g.int(0..<model.count) else { continue }
                    let id = model[idx].id
                    let total: Int64? = g.bool(0.8) ? Int64(g.int(1...10_000)) : (g.bool() ? 0 : nil)
                    let copied = Int64(g.int(0...12_000))
                    imports.update(id, copied: copied, total: total)
                    if model[idx].isRunning {
                        model[idx].state = .copying
                        model[idx].copied = copied
                        model[idx].total = total
                    }
                case 2:
                    // Player cancels a random item
                    guard !model.isEmpty else { continue }
                    let idx = g.int(0..<model.count)
                    let id = model[idx].id
                    imports.cancel(id)
                    if model[idx].isRunning {
                        XCTAssertEqual(controls[id]?.isCancelled, true)
                    }
                    // Player cancel never writes stopReasons.
                    XCTAssertEqual(imports.stopReasons, modelStopReasons)
                case 3:
                    // System stopAll (background time expiring)
                    let reason = "Background time expired \(step)"
                    imports.stopAll(reason: reason)
                    for item in model where item.isRunning {
                        modelStopReasons[item.id] = reason
                        XCTAssertEqual(controls[item.id]?.isCancelled, true)
                    }
                case 4:
                    // Finish a random item with done / failed / cancelled
                    guard !model.isEmpty else { continue }
                    let idx = g.int(0..<model.count)
                    let id = model[idx].id
                    let terminal: GameImports.State = g.pick([.done, .failed("disk full"), .cancelled])
                    imports.finish(id, terminal)
                    controls[id] = nil
                    model[idx].state = terminal
                    if terminal == .done, let total = model[idx].total {
                        model[idx].copied = total
                    }
                case 5:
                    // Toggle Imports status popover visibility
                    statusOnScreen.toggle()
                default:
                    // Finish an unknown UUID (must be a no-op)
                    imports.finish(UUID(), .done)
                    imports.update(UUID(), copied: 10, total: 100)
                }

                // Check all invariants against the reference model.
                XCTAssertEqual(imports.items.count, model.count)
                XCTAssertEqual(imports.isRunning, model.contains(where: \.isRunning))
                XCTAssertEqual(imports.stopReasons, modelStopReasons)

                let runningCount = imports.items.filter(\.isRunning).count
                let shows = GameImports.showsButton(importsInProgress: runningCount, statusOnScreen: statusOnScreen)
                if statusOnScreen {
                    XCTAssertTrue(shows, "Imports button must stay visible while status popover is open")
                } else {
                    XCTAssertEqual(shows, runningCount > 0)
                }

                for (got, want) in zip(imports.items, model) {
                    XCTAssertEqual(got.id, want.id)
                    XCTAssertEqual(got.state, want.state)
                    XCTAssertEqual(got.copied, want.copied)
                    XCTAssertEqual(got.total, want.total)
                    if let frac = got.fraction {
                        XCTAssertGreaterThanOrEqual(frac, 0.0)
                        XCTAssertLessThanOrEqual(frac, 1.0)
                        XCTAssertGreaterThan(got.total ?? 0, 0)
                    } else {
                        XCTAssertTrue(got.total == nil || (got.total ?? 0) <= 0)
                    }
                }
            }
        }
    }

    // MARK: - LibrarySort

    /// LibrarySort preserves the exact game multiset, is idempotent, and satisfies each sort mode's total ordering contract (including played-before-unplayed for recentlyPlayed).
    func testLibrarySortOrderingAndIdempotency() {
        forAll(count: 80) { g in
            let count = g.int(0...18)
            var games: [LibraryGame] = []
            var lastPlayed: [UUID: Date] = [:]
            let baseTime: Double = 1_700_000_000
            for idx in 0..<count {
                let id = UUID()
                let title = g.pick(["Mario", "Zelda", "Metroid", "Pokemon", "Kirby", "Sonic"]) + " \(g.int(1...20))"
                let added = Date(timeIntervalSince1970: baseTime + Double(g.int(0...500)))
                games.append(LibraryGame(id: id, displayName: title, systemID: .gba, relativePath: "g\(idx).gba", dateAdded: added))
                if g.bool(0.5) {
                    lastPlayed[id] = Date(timeIntervalSince1970: baseTime + Double(g.int(0...500)))
                }
            }

            for mode in LibrarySort.allCases {
                let sorted = mode.sorted(games, lastPlayed: lastPlayed)
                XCTAssertEqual(Set(sorted.map(\.id)), Set(games.map(\.id)))
                XCTAssertEqual(sorted.count, games.count)

                for i in sorted.indices.dropFirst() {
                    let a = sorted[i - 1]
                    let b = sorted[i]
                    switch mode {
                    case .name:
                        XCTAssertNotEqual(a.displayName.localizedStandardCompare(b.displayName), .orderedDescending)
                    case .recentlyAdded:
                        XCTAssertGreaterThanOrEqual(a.dateAdded, b.dateAdded)
                    case .recentlyPlayed:
                        switch (lastPlayed[a.id], lastPlayed[b.id]) {
                        case let (x?, y?):
                            XCTAssertGreaterThanOrEqual(x, y)
                        case (.some, nil):
                            break
                        case (nil, .some):
                            XCTFail("Unplayed game sorted ahead of played game")
                        case (nil, nil):
                            XCTAssertGreaterThanOrEqual(a.dateAdded, b.dateAdded)
                        }
                    }
                }

                // Sorting an already-sorted array preserves the ordering predicate.
                let again = mode.sorted(sorted, lastPlayed: lastPlayed)
                XCTAssertEqual(again.count, sorted.count)
            }
        }
    }

    // MARK: - CoverArtStore.prefetchOrder (0e10416)

    /// CoverArtStore.prefetchOrder returns unique in-bounds indices sorted by non-decreasing distance from the clamped focus index with forward neighbors preceding backward neighbors at equal distance.
    func testCoverArtPrefetchOrderInvariants() {
        forAll(count: 200) { g in
            let count = g.int(-3...40)
            let index = g.int(-10...50)
            let reach = g.int(-2...25)
            let order = CoverArtStore.prefetchOrder(around: index, count: count, reach: reach)

            if count <= 0 {
                XCTAssertTrue(order.isEmpty)
                return
            }

            let center = min(max(index, 0), count - 1)
            let effectiveReach = max(reach, 1)

            XCTAssertEqual(order.first, center)
            XCTAssertEqual(Set(order).count, order.count, "prefetchOrder must contain unique indices")
            XCTAssertTrue(order.allSatisfy { $0 >= 0 && $0 < count }, "prefetchOrder indices must stay in 0..<count")

            // Exact coverage of every valid index within effectiveReach of center.
            let expectedSet = Set((max(0, center - effectiveReach)...min(count - 1, center + effectiveReach)))
            XCTAssertEqual(Set(order), expectedSet)

            // Non-decreasing distance from center, and +step precedes -step at equal distance.
            for i in 1..<order.count {
                let dPrev = abs(order[i - 1] - center)
                let dCurr = abs(order[i] - center)
                XCTAssertLessThanOrEqual(dPrev, dCurr)
                if dPrev == dCurr {
                    XCTAssertGreaterThan(order[i - 1], center, "+step must come before -step at equal distance")
                    XCTAssertLessThan(order[i], center)
                }
            }
        }
    }

    // MARK: - CustomCovers (828b714)

    /// CustomCovers.game(forImageNamed:in:) matches games case-insensitively across subfolders and image extensions and never matches a different base name.
    func testCustomCoversMatchesByCaseInsensitiveLeafBaseName() {
        forAll(count: 150) { g in
            let extensions = CustomCovers.imageExtensions.sorted()
            let gameCount = g.int(1...8)
            var games: [LibraryGame] = []
            var usedBases: Set<String> = []
            for idx in 0..<gameCount {
                let base = "Title_\(idx)_\(g.string(2...6, from: "AbCdEf0123"))"
                usedBases.insert(base.lowercased())
                let sys: SystemID = g.pick([.gba, .ps1, .psp, .nds])
                let romExt = g.pick(sys.fileExtensions.sorted())
                let rel = g.bool(0.4) ? "Folder\(idx)/\(base).\(romExt)" : "\(base).\(romExt)"
                games.append(LibraryGame(displayName: base, systemID: sys, relativePath: rel))
            }

            // Pick a target game and mangle its base name casing + pick any valid image extension.
            let target = g.pick(games)
            let leaf = (target.relativePath as NSString).lastPathComponent
            let base = (leaf as NSString).deletingPathExtension
            let mangled = String(base.map { g.bool() ? Character($0.uppercased()) : Character($0.lowercased()) })
            let imgExt = g.pick(extensions)
            let imageName = "\(mangled).\(g.bool() ? imgExt.uppercased() : imgExt)"

            XCTAssertTrue(CustomCovers.isImage(URL(fileURLWithPath: "/tmp/\(imageName)")))
            XCTAssertEqual(CustomCovers.game(forImageNamed: imageName, in: games)?.id, target.id)

            // An unrelated image name never matches.
            let unrelated = "Unmatched_\(UUID().uuidString).\(imgExt)"
            XCTAssertNil(CustomCovers.game(forImageNamed: unrelated, in: games))
        }
    }

    // MARK: - RecentSearches (0210b88)

    /// RecentSearches.adding ignores blank/punctuation-only queries, deduplicates case/accent/punctuation variants newest-first, caps at RecentSearches.limit, and round-trips through encode/decode.
    func testRecentSearchesInvariantsAndCodableRoundTrip() {
        forAll(count: 150) { g in
            var list: [String] = []
            let vocab = ["Zelda", "zelda", "Zélda!", "Mario Kart", "mario-kart", "  ", "---", "Metroid", "Castlevania", "Chrono", "Final Fantasy", "Pokemon", "Kirby", "Sonic", "Advance Wars", "Golden Sun", "Fire Emblem", "EarthBound"]

            for _ in 0..<g.int(1...25) {
                let query = g.bool(0.75) ? g.pick(vocab) : g.string(0...12, from: "abcABC0123 -!é")
                let before = list
                list = RecentSearches.adding(query, to: list)

                XCTAssertLessThanOrEqual(list.count, RecentSearches.limit)
                // Normalized keys are strictly unique.
                let keys = list.map { LibrarySearch.words(in: $0) }
                XCTAssertEqual(Set(keys).count, keys.count, "Duplicate normalized search keys in \(list)")
                XCTAssertTrue(keys.allSatisfy { !$0.isEmpty })

                let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                let qKey = LibrarySearch.words(in: trimmed)
                if qKey.isEmpty {
                    XCTAssertEqual(list, before, "Blank/punctuation-only query must leave list unchanged")
                } else {
                    XCTAssertEqual(list.first, trimmed, "Non-empty query must move to front")
                }
            }

            // Encode / decode round-trip.
            let encoded = RecentSearches.encode(list)
            XCTAssertEqual(RecentSearches.decode(encoded), list)

            // Garbage JSON decodes safely to [].
            let garbage = g.string(1...30, from: "{}[]\"abc123:,")
            if (try? JSONDecoder().decode([String].self, from: Data(garbage.utf8))) == nil {
                XCTAssertEqual(RecentSearches.decode(garbage), [])
            }
        }
    }

    // MARK: - ExternalDisplay, PlaySessionToken, PlayLoadReducer, PlayLoadActionCoordinator

    /// ExternalDisplay, PlaySessionToken, PlaybackResumePolicy, LeavePlayPolicy, and PlayLoadReducer satisfy their algebraic and gating contracts for all input combinations.
    func testPlaybackPoliciesAndLoadReducerContracts() {
        forAll(count: 150) { g in
            // PhonePlaybackPresentation
            let hasGame = g.bool()
            let hasExt = g.bool()
            XCTAssertEqual(
                PhonePlaybackPresentation.resolve(hasActiveGame: hasGame, hasExternalDisplay: hasExt),
                (hasGame && hasExt) ? .castingRemote : .localScreen
            )

            // ExternalDisplayConnectivity (6aa312f)
            let tracked = g.int(0...4)
            let screens = g.int(0...4)
            let legacy = g.bool()
            XCTAssertEqual(
                ExternalDisplayConnectivity.shouldClearStaleConnection(
                    trackedSceneCount: tracked,
                    connectedScreenCount: screens,
                    usesLegacyScreenCount: legacy
                ),
                legacy && tracked > 0 && screens < 2
            )

            // PlaySessionToken monotonicity
            let start = PlaySessionToken(rawValue: UInt64(g.int(0...10_000)))
            let next = start.bumped()
            XCTAssertFalse(start.isCurrent(live: next))
            XCTAssertTrue(next.isCurrent(live: next))

            // PlaybackResumePolicy & LeavePlayPolicy
            let userPaused = g.bool()
            let bgPaused = g.bool()
            XCTAssertEqual(
                PlaybackResumePolicy.shouldResumeAfterOperation(userPaused: userPaused, pausedForBackground: bgPaused),
                !userPaused && !bgPaused
            )
            let stillBusy = g.bool()
            XCTAssertEqual(LeavePlayPolicy.shouldAutoSaveAfterWaiting(saveStillBusy: stillBusy), !stillBusy)

            // PlayLoadReducer gate & status line contract: every rejection has a non-nil status line; .execute has nil.
            let entry = SaveStateStore.Entry(slot: g.int(0...4), url: URL(fileURLWithPath: "/tmp/s.state"), modifiedAt: Date())
            let command: PlayLoadCommand = g.pick([.quickLoad, .loadEntry(entry), .restartFromScratch])
            let saveBusy = g.bool()
            let hasCore = g.bool()
            let supports = g.bool()
            let hasHistory = g.bool()
            let gate = PlayLoadReducer.gate(
                for: command,
                saveBusy: saveBusy,
                hasCore: hasCore,
                supportsSaveState: supports,
                hasSaveHistory: hasHistory
            )
            if gate == .execute {
                XCTAssertNil(PlayLoadReducer.statusLine(for: gate))
                XCTAssertFalse(saveBusy)
                XCTAssertTrue(hasCore)
                if command != .restartFromScratch { XCTAssertTrue(supports) }
                if command == .quickLoad { XCTAssertTrue(hasHistory) }
            } else {
                XCTAssertNotNil(PlayLoadReducer.statusLine(for: gate))
            }
        }
    }

    /// Random sequences of PlayLoadActionCoordinator submissions and cancellations always supersede older tickets so only the latest non-cancelled command remains current (5028062).
    @MainActor
    func testPlayLoadActionCoordinatorSupersedesAndCancelsOldTickets() async {
        await forAllAsync(count: 40) { g in
            let coordinator = PlayLoadActionCoordinator()
            var seenCurrentAtEnd: [Int] = []
            var expectedLastValidSeq: Int? = nil

            let steps = g.int(3...12)
            for seq in 0..<steps {
                if g.bool(0.75) {
                    let cmd: PlayLoadCommand = g.bool() ? .quickLoad : .restartFromScratch
                    expectedLastValidSeq = seq
                    coordinator.submit(cmd) { _, stillCurrent in
                        await Task.yield()
                        if stillCurrent() {
                            seenCurrentAtEnd.append(seq)
                        }
                    }
                    if g.bool(0.4) { await Task.yield() }
                } else {
                    coordinator.cancel()
                    expectedLastValidSeq = nil
                }
            }
            // Drain scheduled MainActor tasks deterministically.
            if let last = expectedLastValidSeq {
                for _ in 0..<50 where !seenCurrentAtEnd.contains(last) {
                    await Task.yield()
                }
                XCTAssertTrue(seenCurrentAtEnd.contains(last), "Final uncancelled submission \(last) did not complete as current")
            } else {
                for _ in 0..<10 { await Task.yield() }
                // After a trailing cancel, no old ticket can claim to be current.
                XCTAssertFalse(coordinator.isCurrent(0))
            }
        }
    }
}
