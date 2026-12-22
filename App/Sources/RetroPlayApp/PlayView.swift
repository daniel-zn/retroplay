// SPDX-License-Identifier: GPL-3.0-or-later
#if DEBUG
import GameController
#endif
import SwiftUI
import UIKit
import RetroPlayCore

/// `@AppStorage` keys shared by Play and Settings.
enum PlaySettingsKey {
    static let sound = "retroplay.sound"
    static let respectSilentSwitch = "retroplay.respectSilentSwitch"
    static let interfaceSounds = "retroplay.interfaceSounds"
    static let haptics = "retroplay.haptics"
    static let smoothScreen = "retroplay.smoothScreen"
    /// Settings → Flat Controls: every on-screen control drawn flat instead of Liquid Glass.
    static let flatControls = "retroplay.flatControls"
    static let touchWithController = "retroplay.touchWithController"
    /// Per system: landscape screen fills the height under the pad instead of fitting
    /// between the control columns.
    static func landscapeFill(_ system: SystemID) -> String {
        "retroplay.landscapeFill.\(system.rawValue)"
    }
}

/// Full-screen play: game screen + multi-touch pad (portrait: pad below; landscape:
/// pad in the thumb zones over the screen edges), physical controllers, and a pause menu.
public struct PlayView: View {
    let game: LibraryGame
    let romURL: URL
    let libraryGames: [LibraryGame]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage(PlaySettingsKey.sound) private var soundOn = true
    @AppStorage(PlaySettingsKey.respectSilentSwitch) private var respectSilentSwitch = false
    @AppStorage(PlaySettingsKey.haptics) private var haptics = true
    /// The touch controls drawn over the game (landscape, and DS in portrait): one fixed
    /// opacity, readable over bright and dark pictures alike. (It used to be a setting; a
    /// stored value is ignored.)
    static let overlayControlsOpacity = 0.6
    @AppStorage(PlaySettingsKey.smoothScreen) private var smoothScreen = false
    @AppStorage(PlaySettingsKey.touchWithController) private var touchWithController = false
    /// PSP internal resolution (`PSPRenderResolution` raw value); the PSP driver reads it.
    @AppStorage(PSPRenderResolution.defaultsKey) private var pspResolution = PSPRenderResolution.auto.rawValue
    @AppStorage private var landscapeFill: Bool
    /// With a controller playing, fast-forward / pause / sound stay hidden until a tap shows them.
    @State private var chromeRevealed = false
    @State private var isLandscape = false
    @State private var chromeHideTask: Task<Void, Never>?
    /// The display's corner radius (0 until read, or before iOS 26).
    @State private var displayCorner: CGFloat = 0
    @Environment(ControllerNavigator.self) private var navigator

    @State private var session: PlaySession
    @State private var input: PadInputModel
    @State private var controllers: GameControllerInput
    @State private var sawFirstFrame = false
    @State private var slowStartHint = false
    @State private var showSaveImporter = false
    @State private var confirmRestart = false
    @ObservedObject private var casting = CastingCoordinator.shared
    public init(game: LibraryGame, romURL: URL, libraryGames: [LibraryGame] = []) {
        self.game = game
        self.romURL = romURL
        self.libraryGames = libraryGames
        let input = PadInputModel(system: game.systemID)
        let controllers = GameControllerInput()
        _input = State(initialValue: input)
        _controllers = State(initialValue: controllers)
        _session = State(initialValue: Self.makeSession(
            game: game,
            romURL: romURL,
            libraryGames: libraryGames,
            input: input,
            controllers: controllers
        ))
        // PSP's 16:9 screen would shrink too far between the columns, so it fills by default.
        _landscapeFill = AppStorage(
            // PSP, GBA and DS: the picture at full size, the controls over it.
            wrappedValue: [.psp, .gba, .nds].contains(game.systemID),
            PlaySettingsKey.landscapeFill(game.systemID)
        )
    }

    private var system: SystemID { game.systemID }

    /// The session over the real core, input, screen, background time and file work.
    private static func makeSession(
        game: LibraryGame,
        romURL: URL,
        libraryGames: [LibraryGame],
        input: PadInputModel,
        controllers: GameControllerInput
    ) -> PlaySession {
        let casting = CastingCoordinator.shared
        let importer = SaveGameImporter()
        return PlaySession(game: game, romURL: romURL, environment: PlaySessionEnvironment(
            paths: SavePaths(),
            libraryGames: { libraryGames },
            makeCore: { NativeEmulatorCore(systemID: game.systemID) },
            validateROM: {
                #if DEBUG
                if UserDefaults.standard.bool(forKey: "RetroPlayTestPlayBootFail") {
                    throw NSError(
                        domain: "RetroPlayTest",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Simulated ROM load failure for controller testing."]
                    )
                }
                #endif
                try PSPROMOwnership.validate(romURL: romURL, game: game)
            },
            isAppActive: { UIApplication.shared.applicationState == .active },
            inputState: { input.state },
            routeInput: { core in
                input.onChange = core.map { instance in { [weak instance] state in instance?.setInput(state) } }
            },
            releaseInput: { input.releaseAll() },
            applyPhysicalInput: { input.applyPhysical($0) },
            currentPhysicalInput: { controllers.currentSnapshot() },
            attachVideo: { casting.attach(video: $0) },
            audio: {
                let defaults = UserDefaults.standard
                return (defaults.object(forKey: PlaySettingsKey.sound) as? Bool ?? true,
                        defaults.bool(forKey: PlaySettingsKey.respectSilentSwitch))
            },
            beginBackgroundTask: { name in
                let task = BackgroundTask(name: name)
                return { task.end() }
            },
            waitForFirstFrame: { instance, stop in
                // Looked at about once a frame (a frame count read under a lock), not every
                // 50 ms, which held each resume up by 25 ms on average.
                let started = ContinuousClock.now
                while instance.video.frameCount == 0, ContinuousClock.now - started < .seconds(15), !stop() {
                    try? await Task.sleep(for: .milliseconds(8))
                }
            },
            planSaveImport: { url, game in
                try await Task.detached(priority: .userInitiated) {
                    try importer.planImport(from: url, for: game)
                }.value
            },
            installSave: { plan, source, overwrite, gameID in
                try await Task.detached(priority: .userInitiated) {
                    try LibrarySaveImporter.install(plan, from: source, overwrite: overwrite, gameIDs: [gameID])
                }.value
            }
        ))
    }

    private var showTouchControls: Bool {
        ControllerHandover.showsTouchControls(
            hasController: controllers.hasController,
            touchWithController: touchWithController
        )
    }

    public var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack {
                Color.black
                if landscape {
                    landscapeLayout(size: geo.size, safeArea: geo.safeAreaInsets)
                } else {
                    portraitLayout(size: geo.size, bottomInset: geo.safeAreaInsets.bottom)
                }
                statusOverlay
            }
            // Behind the open menu the game and its controls aren't there for VoiceOver (and
            // accessibility hit-testing): a touch on a menu row must not land on the game screen.
            .accessibilityHidden(session.menuOpen)
            // A controller coming or going fades the touch controls in or out (and moves the
            // picture to its new place) rather than switching at once; the game keeps running.
            .animation(.easeInOut(duration: ControllerHandover.fade), value: showTouchControls)
            // A finger held through a rotation keeps its old-layout origin (stick, D-pad);
            // drop it so nothing stays pinned until the finger lifts.
            .onChange(of: landscape) { input.releaseAll() }
            .onChange(of: landscape, initial: true) { _, now in isLandscape = now }
            // With a controller, a tap anywhere shows fast-forward / pause / sound for a moment.
            .simultaneousGesture(TapGesture().onEnded { revealChrome() })
            .coordinateSpace(.named(PadSurface.space))
            .overlayPreferenceValue(PadRegionKey.self) { regions in
                // Not over the loading / failed card, where the pad is not live yet.
                if !session.menuOpen && session.phase == .running {
                    PadTouchSurface(
                        regions: regions,
                        hapticsEnabled: haptics,
                        releaseCount: input.releaseCount
                    ) { output in
                        input.applyTouch(output)
                        // DS Touch Screen with a controller: a touch there also shows the buttons.
                        if !chromeRevealed { revealChrome() }
                    }
                }
            }
            .overlay {
                if session.menuOpen {
                    menuOverlay
                }
            }
            // Above the menu: most toasts ("State saved", load results) come from it.
            .overlay {
                if let toast = session.toast {
                    toastView(toast.text)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .id(toast.id)
                }
            }
        }
        .environment(input)
        .background {
            DisplayCornerReader { displayCorner = $0 }
                .ignoresSafeArea()
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        // An auto-hidden home indicator comes back on every touch, which during play is
        // constant. Deferring only the bottom edge keeps it hidden (a first swipe up shows
        // it, a second goes home) while Control Center and notifications stay one swipe.
        // Every edge, not just the bottom: in landscape the stick and D-pad sit by the edges, and a
        // far pull into an edge's gesture zone could hand the touch to iOS (the stick stopped).
        .defersSystemGestures(on: .all)
        .toolbar(.hidden, for: .navigationBar)
        // Also disables the edge swipe-back that used to fire from the D-pad.
        .navigationBarBackButtonHidden(true)
        .task {
            casting.beginGame(title: game.displayName, aspect: CGFloat(system.screenAspect))
            session.onDismiss = { dismiss() }
            startControllers()
            session.refreshSaveEntries()
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "RetroPlayTestPlayStallLoad") {
                while !Task.isCancelled && !session.didLeave {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                return
            }
            #endif
            await session.boot()
        }
        .controllerScope(.game, context: nil, active: true)
        .controllerScope(.playOverlay, context: .playStatus, active: session.phase != .running)
        .controllerScope(.playOverlay, context: .pauseMenu, active: session.menuOpen && session.phase == .running)
        .controllerScope(.systemModal, context: nil, active: showSaveImporter)
        .onChange(of: navigator.event) { _, event in
            guard let event, event.context == .playStatus else { return }
            switch session.phase {
            case .loading:
                if event.command == .back, !session.didLeave {
                    Task { await session.leave(autoSave: false) }
                }
            case .failed:
                if event.command == .confirm || event.command == .back {
                    dismiss()
                }
            case .running:
                break
            }
        }
        .onDisappear {
            casting.endGame()
            Task { await session.leave(autoSave: true) }
        }
        .fileImporter(
            isPresented: $showSaveImporter,
            // PSP saves are SAVEDATA folders, which the picker only selects with folders alone.
            allowedContentTypes: system == .psp
                ? SaveImportContentTypes.folderContentTypes
                : SaveImportContentTypes.allowedContentTypes,
            allowsMultipleSelection: false
        ) { result in
            session.handleSaveImportSelection(result)
        }
        .controllerAlert(
            "Reset Game?",
            isPresented: Binding(
                get: { !showSaveImporter && confirmRestart },
                set: { newValue in
                    if newValue || !showSaveImporter { confirmRestart = newValue }
                }
            ),
            actions: {
                [
                    ControllerAlertAction("Cancel", role: .cancel),
                    ControllerAlertAction("Reset", role: .destructive) {
                        session.submitLoadCommand(.restartFromScratch)
                    },
                ]
            },
            message: "Every save state for this game is deleted and it starts over. In-game saves are kept."
        )
        // Only the buttons dismiss these; each action owns its cleanup, so autoDismiss is off
        // (a cancel here would end file access before Replace).
        .controllerAlert(
            { _ in "Replace Save?" },
            presenting: Binding(get: { showSaveImporter ? nil : session.pendingImport }, set: { _ in }),
            actions: { pending in
                [
                    ControllerAlertAction("Cancel", role: .cancel) { session.cancelPendingImport() },
                    ControllerAlertAction("Replace", role: .destructive) {
                        session.pendingImport = nil
                        session.commitSaveImport(pending, overwrite: true)
                    },
                ]
            },
            message: {
                "Replace the existing save \($0.plan.destinationURL.lastPathComponent) with \($0.plan.sourceDescription)?"
            },
            autoDismiss: false
        )
        .controllerAlert(
            { _ in "Import Save" },
            presenting: Binding(get: { showSaveImporter ? nil : session.saveImportMessage }, set: { _ in }),
            actions: { _ in
                [ControllerAlertAction("OK", role: .cancel) { session.saveImportMessage = nil }]
            },
            message: { $0 },
            autoDismiss: false
        )
        .controllerAlert(
            { _ in "Play" },
            presenting: Binding(get: { showSaveImporter ? nil : session.alertMessage }, set: { _ in }),
            actions: { _ in
                [ControllerAlertAction("OK", role: .cancel) { session.alertMessage = nil }]
            },
            message: { $0 },
            autoDismiss: false
        )
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active: session.scenePhaseChanged(.active)
            case .inactive: session.scenePhaseChanged(.inactive)
            case .background: session.scenePhaseChanged(.background)
            @unknown default: break
            }
        }
        .onChange(of: session.menuOpen) { _, open in
            if !open { confirmRestart = false }
        }
        // The toast shows for a moment and is read out.
        .task(id: session.toast?.id) {
            guard let shown = session.toast else { return }
            AccessibilityNotification.Announcement(shown.text).post()
            try? await Task.sleep(for: .seconds(1.6))
            session.clearToast(shown)
        }
        // A new core: watch for its first frame (the slow-start hint, smoke runs).
        .task(id: session.core.map { ObjectIdentifier($0) }) { await watchFirstFrame() }
        .onChange(of: soundOn) { _, _ in session.applyAudioSettings() }
        .onChange(of: respectSilentSwitch) { _, _ in session.applyAudioSettings() }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.26, bounce: 0.12), value: session.menuOpen)
        .animation(.easeOut(duration: 0.2), value: session.toast)
    }

    // MARK: - Layouts

    private static let portraitBarHeight: CGFloat = 52
    /// The backing's inset from the screen's sides, and from its bottom edge.
    private static let backingSideInset: CGFloat = 6
    private static let backingBottomInset: CGFloat = 6

    /// Portrait game screen height: full width, but DS screens are tall, so they're capped
    /// to leave the pad room for full-size controls.
    private static func portraitScreenHeight(_ system: SystemID, in size: CGSize) -> CGFloat {
        let maxScreenHeight = size.height * (system == .nds ? 0.54 : 0.5)
        return min(size.width / CGFloat(system.screenAspect), maxScreenHeight)
    }

    /// The controls' portrait scale on this phone, worked out from the landscape geometry
    /// (Face ID iPhones: about 59 pt top safe area in portrait; the pad runs through the
    /// home-indicator strip to the bottom edge).
    private static func portraitScale(_ system: SystemID, landscape size: CGSize, safeArea: EdgeInsets) -> CGFloat {
        let portrait = CGSize(
            width: size.height + safeArea.top + safeArea.bottom,
            height: size.width + safeArea.leading + safeArea.trailing - 59
        )
        // Less the gaps above and below the backing (`portraitLayout`).
        let padHeight = portrait.height - portraitScreenHeight(system, in: portrait) - portraitBarHeight
            - 6 - backingBottomInset
        return ConsolePadPortrait.scale(for: system, in: CGSize(width: portrait.width, height: padHeight))
    }

    /// Portrait: one game screen, which slides between its places (centred with a controller,
    /// at the top over the touch controls) while the controls fade in or out over it, so a
    /// controller coming or going never cross-fades the picture.
    private func portraitLayout(size: CGSize, bottomInset: CGFloat) -> some View {
        let aspect = CGFloat(system.screenAspect)
        let screenHeight: CGFloat
        if !showTouchControls {
            screenHeight = min(size.height, size.width / aspect)
        } else if system == .nds {
            screenHeight = min(size.width / aspect, size.height * 0.8)
        } else {
            screenHeight = Self.portraitScreenHeight(system, in: size)
        }
        return ZStack(alignment: .top) {
            screen
                .frame(width: screenHeight * aspect, height: screenHeight)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: showTouchControls ? .top : .center)
            Group {
                if !showTouchControls {
                    portraitControllerLayout(size: size, bottomInset: bottomInset)
                } else if system == .nds {
                    portraitDSLayout(size: size, bottomInset: bottomInset)
                } else {
                    portraitPadLayout(size: size, bottomInset: bottomInset)
                }
            }
            .transition(.opacity)
        }
    }

    /// A controller is playing: just the game, centred; the in-game buttons show on a tap.
    private func portraitControllerLayout(size: CGSize, bottomInset: CGFloat) -> some View {
        quickButtons()
            .frame(height: Self.portraitBarHeight, alignment: .top)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, Self.backingBottomInset)
            .ignoresSafeArea(edges: .bottom)
    }

    /// DS: both screens at full width, the controls over the lower part in clear glass, as
    /// in landscape (no backing). Where a control overlaps the Touch Screen, the control wins.
    private func portraitDSLayout(size: CGSize, bottomInset: CGFloat) -> some View {
        let aspect = CGFloat(system.screenAspect)
        let screenHeight = min(size.width / aspect, size.height * 0.8)
        let barHeight = Self.portraitBarHeight
        // The controls' own height; when the screens leave less room they overlap them.
        let room = size.height + bottomInset - screenHeight - barHeight - Self.backingBottomInset
        let padHeight = max(room, 300)
        // The screens are drawn by `portraitLayout`; the controls lie over their lower part.
        return ZStack(alignment: .top) {
            VStack(spacing: 0) {
                ConsolePadPortrait(system: system, size: CGSize(width: size.width, height: padHeight))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(height: padHeight)
                    .opacity(Self.overlayControlsOpacity)
                quickButtons()
                    .frame(height: barHeight, alignment: .top)
            }
            .environment(\.padGlass, true)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, Self.backingBottomInset)
            .ignoresSafeArea(edges: .bottom)
        }
    }

    private func portraitPadLayout(size: CGSize, bottomInset: CGFloat) -> some View {
        let aspect = CGFloat(system.screenAspect)
        let screenHeight = Self.portraitScreenHeight(system, in: size)
        let screenWidth = screenHeight * aspect
        let barHeight = Self.portraitBarHeight
        // The backing runs to the bottom edge (through the home-indicator strip, hidden while
        // playing); fast-forward / pause / sound sit at its foot, below every game control.
        let backingHeight = max(0, size.height + bottomInset - screenHeight - 6 - Self.backingBottomInset)
        let padHeight = max(0, backingHeight - barHeight)
        // Concentric with the screen's corners; 0 when the display's radius isn't known.
        let backingRadius = displayCorner > 0 ? displayCorner - Self.backingSideInset : 0

        // The screen is drawn by `portraitLayout`; its place is kept here.
        return VStack(spacing: 6) {
            Color.clear
                .frame(width: screenWidth, height: screenHeight)
                .frame(maxWidth: .infinity)
            VStack(spacing: 0) {
                ConsolePadPortrait(system: system, size: CGSize(width: size.width, height: padHeight))
                    // Button letters mirror the hardware; past xxxLarge they overflow the pad.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(height: padHeight)
                    // Shoulders sit `ConsolePadPortrait.edgeInset` in from the backing's top
                    // and side, so their outer corner is that much tighter than the backing's.
                    .environment(\.padOuterCornerRadius,
                                 backingRadius > 0 ? backingRadius - ConsolePadPortrait.edgeInset : nil)
                // Own row, so the buttons never sit inside a pad control's touch area; well
                // clear of the backing's rounded bottom.
                quickButtons()
                    .frame(height: barHeight, alignment: .top)
            }
            // Full width, the backing inset 6 pt inside it: centred on every iPhone width.
            .frame(width: size.width, height: backingHeight)
            .background {
                PadBacking(fill: system.padChassis, stroke: system.padChassisStroke, radius: backingRadius)
                    .padding(.horizontal, Self.backingSideInset)
            }
            .padding(.bottom, Self.backingBottomInset)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(edges: .bottom)
    }

    /// DS in landscape shows its two screens side by side.
    private var dsSideBySide: Bool { system == .nds && isLandscape }

    /// The picture's shape on screen: DS side by side is twice as wide and half as tall.
    private var landscapeScreenAspect: CGFloat {
        CGFloat(system.screenAspect) * (dsSideBySide ? 4 : 1)
    }

    private func landscapeLayout(size: CGSize, safeArea: EdgeInsets) -> some View {
        let aspect = landscapeScreenAspect
        // The controls also use the home-indicator strip (it's hidden while playing).
        let sizing = ConsolePad.landscapeLayout(
            for: system,
            in: CGSize(width: size.width, height: size.height + safeArea.bottom),
            portraitScale: Self.portraitScale(system, landscape: size, safeArea: safeArea)
        )
        let scale = sizing.scale
        let pad = ConsolePad(system: system, scale: scale, large: sizing.large, landscape: true)
        let edgeInset: CGFloat = 8
        // Fit: the screen sits between the two control columns so no control covers the
        // game. Fill: it runs the full height (through the home-indicator strip) under the pad,
        // or the full width, edge to edge, when it's wider than the phone (DS side by side).
        let fit = showTouchControls && !landscapeFill
        let availableWidth = fit
            ? size.width - 2 * (pad.landscapeColumnWidth + edgeInset + 4)
            : size.width + safeArea.leading + safeArea.trailing
        let fullHeight = size.height + safeArea.top + safeArea.bottom
        // Fitted, the picture also stays above the bottom-centre row (which uses the
        // home-indicator strip too).
        let rowReserve = fit ? LandscapeCentreRow.pictureReserve(bottomSafeArea: safeArea.bottom) : 0
        let screenHeight = min(fit ? size.height - rowReserve : fullHeight, max(0, availableWidth) / aspect)
        let rowGap = LandscapeCentreRow.gap(width: size.width, columnWidth: pad.landscapeColumnWidth + pad.landscapeRowClearance, edgeInset: edgeInset)
        let screenWidth = screenHeight * aspect
        let chromeOpacity = Self.overlayControlsOpacity
        // The columns run the full height less 6 pt top and bottom (through the home strip).
        let lifts = pad.landscapeCentreLifts(columnHeight: size.height + safeArea.bottom - 12)

        return ZStack {
            // Full-height picture: a live but black-looking layer in the bars (see AmbientScreenView).
            if !fit, let core = session.core, !casting.isExternalDisplayConnected {
                AmbientScreenView(store: core.video, paused: session.menuOpen)
                    .ignoresSafeArea()
            }
            // An overlay, so a picture wider than the safe area (DS side by side, edge to edge)
            // can't widen the layout and push the controls aside.
            Color.clear
                .overlay {
                    screen
                        .frame(width: screenWidth, height: screenHeight)
                        // Filled, the picture is centred on the whole screen, not the safe
                        // area (landscape insets differ side to side).
                        .offset(x: fit ? 0 : (safeArea.trailing - safeArea.leading) / 2)
                }
                .padding(.bottom, rowReserve)
                .ignoresSafeArea(edges: fit ? [] : .vertical)
            if showTouchControls {
                // The thumb controls live in the side columns; fast-forward / pause / sound
                // sit at the bottom centre as in portrait, with SELECT / START (and the other
                // small buttons) either side of them.
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        // Centred over the D-pad / stick below.
                        pad.leftShoulders
                            .opacity(Self.overlayControlsOpacity)
                            .frame(width: pad.landscapeColumnWidth)
                        Spacer(minLength: 6)
                        pad.leftMain
                            .opacity(Self.overlayControlsOpacity)
                        // DS: D-pad and face buttons at mid-height, level with each other.
                        Color.clear
                            .frame(height: lifts.left)
                        Spacer(minLength: 0)
                            .frame(maxHeight: 8)
                    }
                    .frame(width: pad.landscapeColumnWidth, alignment: .leading)
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 0) {
                        // Centred over the face buttons below.
                        pad.rightShoulders
                            .opacity(Self.overlayControlsOpacity)
                            .frame(width: pad.landscapeColumnWidth)
                        Spacer(minLength: 6)
                        pad.rightMain
                            .opacity(Self.overlayControlsOpacity)
                        // PSP: face buttons level with the D-pad.
                        Color.clear
                            .frame(height: pad.landscapeFaceLift + lifts.right)
                        Spacer(minLength: 0)
                            .frame(maxHeight: 8)
                    }
                    .frame(width: pad.landscapeColumnWidth, alignment: .trailing)
                }
                .padding(.horizontal, edgeInset)
                .padding(.vertical, 6)
                .ignoresSafeArea(edges: .bottom)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                // Over the game every control is see-through, light ones included.
                .environment(\.padGlass, true)
                landscapeCentreRow(pad, gap: rowGap, chromeOpacity: chromeOpacity)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, LandscapeCentreRow.bottomPadding)
                    .ignoresSafeArea(edges: .bottom)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .environment(\.padGlass, true)
            } else {
                quickButtons()
                    .opacity(chromeOpacity)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 4)
            }
        }
    }

    /// Landscape bottom centre: fast-forward / pause / sound in the middle of the screen, the
    /// system's small buttons split either side, all within `gap` (between the thumb
    /// columns), in the roomiest `LandscapeCentreRow.styles` that fits.
    private func landscapeCentreRow(_ pad: ConsolePad, gap: CGFloat, chromeOpacity: Double) -> some View {
        let styles = LandscapeCentreRow.styles
        func row(_ style: LandscapeCentreRow.Style) -> some View {
            // The group in the exact middle, each side as wide as the wider one, so it stays
            // centred when one side has more buttons (the 7800's PAUSE and RESET).
            CentreRowLayout(spacing: style.sideSpacing) {
                pad.centreButtons(.leading, spacing: style.sideSpacing, scale: style.buttonScale)
                    .opacity(Self.overlayControlsOpacity)
                    // Their labels stay at the default text size here: past it, the 7800's
                    // switches run into its face buttons in this wide face.
                    .dynamicTypeSize(...DynamicTypeSize.large)
                quickButtons(buttonWidth: style.buttonWidth, spacing: style.buttonSpacing)
                    .fixedSize()
                    .opacity(chromeOpacity)
                pad.centreButtons(.trailing, spacing: style.sideSpacing, scale: style.buttonScale)
                    .opacity(Self.overlayControlsOpacity)
                    // Their labels stay at the default text size here: past it, the 7800's
                    // switches run into its face buttons in this wide face.
                    .dynamicTypeSize(...DynamicTypeSize.large)
            }
        }
        return ViewThatFits(in: .horizontal) {
            row(styles[0])
            row(styles[1])
            row(styles[2])
            row(styles[3])
            row(styles[4])
        }
        .frame(width: gap)
        .frame(height: LandscapeCentreRow.height)
    }

    private var screen: some View {
        ZStack {
            if session.phase == .loading {
                // Starting up: a large spinner in the middle of the game's own screen.
                Color.black
                ProgressView()
                    .controlSize(.large)
                    .scaleEffect(1.5)
                    .tint(.white)
                    .accessibilityLabel("Starting \(game.displayName)")
            } else if let core = session.core {
                if PhonePlaybackPresentation.resolve(
                    hasActiveGame: true,
                    hasExternalDisplay: casting.isExternalDisplayConnected
                ) == .castingRemote {
                    castingRemoteNote
                } else {
                    GameScreenView(store: core.video, smoothing: smoothScreen, sideBySide: dsSideBySide, paused: session.menuOpen)
                }
            } else {
                Color.black
            }
            if system == .nds {
                // The DS Touch Screen, touched directly: the bottom half of the stacked frame,
                // or the right half side by side.
                if dsSideBySide {
                    HStack(spacing: 0) {
                        Color.clear
                        Color.clear
                            .padRegion("nds.touchscreen", .touchscreen)
                    }
                } else {
                    VStack(spacing: 0) {
                        Color.clear
                        Color.clear
                            .padRegion("nds.touchscreen", .touchscreen)
                    }
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(game.displayName) screen")
    }

    /// Fast-forward, pause and sound: one size, centred, reachable without covering the game.
    /// `maxWidth` is the room they get (a landscape control column); they shrink to fit it.
    private func quickButtons(maxWidth: CGFloat = .infinity, buttonWidth: CGFloat = 48, spacing: CGFloat = 10) -> some View {
        let width = min(buttonWidth, (maxWidth - 2 * spacing) / 3)
        return HStack(spacing: spacing) {
            // On: inverted (white fill, dark glyph).
            chromeButton("forward.fill", tint: session.fastForward ? .black : .white, width: width,
                         fill: session.fastForward ? .white : nil) {
                session.setFastForward(!session.fastForward)
            }
            .accessibilityLabel(session.fastForward ? "Fast forward on" : "Fast forward off")
            chromeButton("pause.fill", tint: .white, width: width) {
                session.setMenuOpen(true)
            }
            .accessibilityLabel("Pause menu")
            chromeButton(soundOn ? "speaker.wave.2.fill" : "speaker.slash.fill", tint: .white, width: width) {
                soundOn.toggle()
            }
            .accessibilityLabel(soundOn ? "Sound on" : "Sound off")
        }
        .frame(maxWidth: .infinity)
        .disabled(session.core == nil || session.phase != .running)
        .opacity(chromeShown ? 1 : 0)
        .allowsHitTesting(chromeShown)
        .animation(.easeOut(duration: 0.25), value: chromeShown)
    }

    /// The in-game buttons: always with touch controls; with a controller, for a few seconds
    /// after a tap.
    private var chromeShown: Bool { showTouchControls || chromeRevealed }

    private func revealChrome() {
        guard !showTouchControls else { return }
        chromeRevealed = true
        chromeHideTask?.cancel()
        chromeHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            chromeRevealed = false
        }
    }

    private func chromeButton(
        _ symbol: String,
        tint: Color,
        width: CGFloat,
        fill: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            action()
            revealChrome()
        } label: {
            ChromeButtonLabel(symbol: symbol, tint: tint, width: width, fill: fill)
        }
        // Shrinks while pressed, like the game controls.
        .buttonStyle(PadPressButtonStyle())
    }

    private var castingRemoteNote: some View {
        ContentUnavailableView {
            Label {
                Text("Playing on AirPlay")
                    .font(RetroPlayFont.titleFace(.headline))
                    .foregroundStyle(.white)
                    .retroPlayTitleGlitch("Playing on AirPlay")
            } icon: {
                Image(systemName: "airplayvideo")
                    .foregroundStyle(RetroPlayTheme.accent)
            }
        } description: {
            Text("This iPhone is the controller.")
                .font(RetroPlayFont.subheadline)
                .foregroundStyle(.white.opacity(0.7))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white.opacity(0.06))
    }

    @ViewBuilder
    private var statusOverlay: some View {
        switch session.phase {
        case .loading:
            // The spinner sits on the game screen; a slow or stuck load must not trap the
            // player, so a close button waits in the corner.
            Button("Cancel", systemImage: "xmark", role: .cancel) {
                Task { await session.leave(autoSave: false) }
            }
            .labelStyle(.iconOnly)
            .font(.body.weight(.semibold))
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .tint(.white)
            .disabled(session.didLeave)
            .accessibilityIdentifier("play.cancelLoading")
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(16)
        case .running:
            if !sawFirstFrame && slowStartHint {
                Text("Still waiting for the first frame…")
                    .font(RetroPlayFont.subheadline)
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: Capsule())
            }
        case .failed(let message):
            ContentUnavailableView {
                Label {
                    Text("Couldn't start \(game.displayName)")
                        .font(RetroPlayFont.titleFace(.title3))
                        .foregroundStyle(.white)
                        .retroPlayTitleGlitch("Couldn't start \(game.displayName)")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                }
            } description: {
                Text(message)
                    .font(RetroPlayFont.subheadline)
                    .foregroundStyle(.white.opacity(0.75))
            } actions: {
                Button("Back to Library") { dismiss() }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .buttonBorderShape(.capsule)
                    .controllerFocusRing(navigator.isConnected && navigator.context == .playStatus, in: Capsule())
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 420)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .padding()
        }
    }

    private func toastView(_ text: String) -> some View {
        Text(text)
            .font(RetroPlayFont.subheadline)
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: Capsule())
            .allowsHitTesting(false)
    }

    // MARK: - Menu

    private var menuOverlay: some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .accessibilityHidden(true)
                .onTapGesture { if !session.leaving { session.setMenuOpen(false) } }
                .transition(.opacity)
            PlayMenuView(
                title: game.displayName,
                systemName: system.displayName,
                supportsSaveState: session.core?.supportsSaveState ?? false,
                saveEntries: session.saveEntries,
                inGameSaveDate: session.inGameSaveDate,
                busy: session.busy || session.leaving || session.importingSave,
                leaving: session.leaving,
                hasController: controllers.hasController,
                controllerName: controllers.controllerName,
                haptics: $haptics,
                smoothScreen: $smoothScreen,
                touchWithController: $touchWithController,
                landscapeFill: $landscapeFill,
                pspResolution: system == .psp ? $pspResolution : nil,
                confirmRestart: $confirmRestart,
                onResume: { session.setMenuOpen(false) },
                onSave: { Task { await session.quickSave() } },
                onLoadCommand: { session.submitLoadCommand($0) },
                onImportSave: { if !session.importingSave { showSaveImporter = true } },
                onQuit: { if !session.importingSave { Task { await session.leave(autoSave: true) } } }
            )
            .padding(.horizontal, 20)
            .padding(.vertical, isLandscape ? 10 : 20)
            .transition(reduceMotion ? .opacity : .scale(scale: 0.94).combined(with: .opacity))
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) {
            if !session.leaving { session.setMenuOpen(false) }
        }
        .transition(.identity)
    }

    // MARK: - Actions

    private func startControllers() {
        controllers.onState = { [session] pad in
            session.applyPhysicalInput(pad)
        }
        controllers.onMenu = { [navigator, session] in
            if session.menuOpen {
                guard navigator.context == .pauseMenu else { return }
            } else {
                guard navigator.context == nil else { return }
            }
            session.toggleMenuFromController()
        }
        controllers.onMenuKey = { [navigator] key, pressed in
            navigator.handleKey(key, pressed: pressed)
        }
        controllers.onKeyboardReset = { [navigator] in
            navigator.clearHeldKeys()
        }
        controllers.start()
    }

    /// The UI's own wait: once the core has drawn, the "still waiting" hint goes (or, after 8 s,
    /// shows), and a smoke run presses its buttons.
    private func watchFirstFrame() async {
        sawFirstFrame = false
        slowStartHint = false
        guard let instance = session.core else { return }
        let started = ContinuousClock.now
        while !Task.isCancelled, session.core === instance {
            if instance.video.frameCount > 0 {
                sawFirstFrame = true
                slowStartHint = false
                #if DEBUG
                runSmokeIfRequested()
                #endif
                return
            }
            if ContinuousClock.now - started > .seconds(8) {
                slowStartHint = true
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    #if DEBUG
    /// Mac/Simulator smoke runs (`-RetroPlaySmokeSystem <system>`): press Start then A.
    private func runSmokeIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-RetroPlaySmokeSystem")
            || UserDefaults.standard.object(forKey: "RetroPlaySmokeSystem") != nil
        else { return }
        NSLog("RP_SMOKE play first frame system=%@ rom=%@", system.rawValue, romURL.lastPathComponent)
        if UserDefaults.standard.bool(forKey: "RetroPlaySmokePortrait") {
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
            }
        }
        let presses: [UInt32]
        switch system {
        case .gba: presses = [GBAInput.start.bits, GBAInput.a.bits]
        case .nds: presses = [NDSInput.start.rawValue, NDSInput.a.rawValue]
        case .n64: presses = [N64Input.start.rawValue, N64Input.a.rawValue]
        case .psp: presses = [PSPInput.start.rawValue, PSPInput.cross.rawValue]
        case .nes, .snes, .atari7800: presses = [RetroPadInput.start.rawValue, RetroPadInput.a.rawValue]
        case .genesis: presses = [RetroPadInput.start.rawValue, RetroPadInput.Genesis.a.rawValue]
        case .ps1: presses = [RetroPadInput.start.rawValue, RetroPadInput.PS1.cross.rawValue]
        }
        Task { @MainActor in
            for bits in presses {
                try? await Task.sleep(for: .milliseconds(1500))
                input.pulse(bits, duration: .milliseconds(300))
            }
            NSLog("RP_SMOKE %@ pulsed Start+A", system.rawValue)
        }
        // `-RetroPlaySmokeMenu YES`: open the pause menu after the presses, for screenshots.
        // `-RetroPlaySmokeMenuKeys up,down,down`: feed keys into `GameControllerInput.handleKey`
        // once the menu is open (XCUITest `typeKey` does not deliver to `GCKeyboard.coalesced`).
        if UserDefaults.standard.bool(forKey: "RetroPlaySmokeMenu") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                session.setMenuOpen(true)
                if let sequence = UserDefaults.standard.string(forKey: "RetroPlaySmokeMenuKeys"),
                   !sequence.isEmpty {
                    try? await Task.sleep(for: .milliseconds(1500))
                    for token in sequence.split(separator: ",") {
                        guard let key = Self.smokeKeyCode(String(token)) else { continue }
                        controllers.handleKey(key, pressed: true)
                        try? await Task.sleep(for: .milliseconds(80))
                        controllers.handleKey(key, pressed: false)
                        try? await Task.sleep(for: .milliseconds(150))
                    }
                }
            }
        }
    }

    private static func smokeKeyCode(_ token: String) -> GCKeyCode? {
        switch token.trimmingCharacters(in: .whitespaces).lowercased() {
        case "up": return .upArrow
        case "down": return .downArrow
        case "left": return .leftArrow
        case "right": return .rightArrow
        case "return": return .returnOrEnter
        case "space": return .spacebar
        case "escape": return .escape
        default: return nil
        }
    }
    #endif
}

/// The portrait pad's backing: its bottom corners follow the screen's rounded corners, and
/// the top corners match them.
private struct PadBacking: View {
    let fill: Color
    let stroke: Color
    /// Concentric with the display's corners when known (all four corners alike).
    let radius: CGFloat

    var body: some View {
        if radius > 0 {
            backing(RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            backing(ConcentricRectangle(corners: .concentric(minimum: 28), isUniform: true))
        }
    }

    private func backing(_ shape: some Shape) -> some View {
        shape
            .fill(fill.opacity(0.55))
            .overlay { shape.stroke(stroke.opacity(0.15), lineWidth: 1).padding(0.5) }
    }
}

/// Reads the display's corner radius: a full-window view whose corners are concentric with
/// the screen's (UIKit) reports its effective radius.
private struct DisplayCornerReader: UIViewRepresentable {
    let onChange: (CGFloat) -> Void

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.onChange = onChange
        return view
    }

    func updateUIView(_ view: Probe, context: Context) {
        view.onChange = onChange
    }

    final class Probe: UIView {
        var onChange: ((CGFloat) -> Void)?
        private var reported: CGFloat = -1

        override init(frame: CGRect) {
            super.init(frame: frame)
            cornerConfiguration = .uniformCorners(radius: .containerConcentric())
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard window != nil else { return }
            let radius = effectiveRadius(corner: .bottomLeft)
            guard radius != reported else { return }
            reported = radius
            let onChange = onChange
            DispatchQueue.main.async { onChange?(radius) }
        }
    }
}

/// One in-game chrome button: glass, or filled when the button is on. Its corners match the
/// pad's flat-sided buttons.
private struct ChromeButtonLabel: View {
    let symbol: String
    let tint: Color
    let width: CGFloat
    let fill: Color?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.padGlass) private var overGame

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 32 * padCornerFraction, style: .continuous)
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(tint.opacity(isEnabled ? 1 : 0.4))
            .frame(width: width, height: 32)
            .padSurface(shape, tint: fill ?? .clear, clear: overGame && fill == nil) {
                if let fill {
                    shape.fill(fill)
                } else {
                    shape.fill(.ultraThinMaterial)
                }
                shape.strokeBorder(Color.white.opacity(0.15), lineWidth: 1)
            }
            .contentShape(shape)
    }
}

/// Three views in a row: the middle one centred, the first ending and the last starting
/// `spacing` from it. Its width counts the wider side twice, so a parent (ViewThatFits) only
/// picks it when both sides fit with the middle one centred.
struct CentreRowLayout: Layout {
    var spacing: CGFloat

    private func sizes(_ subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(.unspecified) }
    }

    private func side(_ sizes: [CGSize]) -> CGFloat {
        let widest = max(sizes[0].width, sizes[2].width)
        return widest > 0 ? widest + spacing : 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let sizes = sizes(subviews)
        return CGSize(width: sizes[1].width + 2 * side(sizes), height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let sizes = sizes(subviews)
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        subviews[1].place(at: middle, anchor: .center, proposal: ProposedViewSize(sizes[1]))
        subviews[0].place(at: CGPoint(x: middle.x - sizes[1].width / 2 - spacing, y: middle.y),
                          anchor: .trailing, proposal: ProposedViewSize(sizes[0]))
        subviews[2].place(at: CGPoint(x: middle.x + sizes[1].width / 2 + spacing, y: middle.y),
                          anchor: .leading, proposal: ProposedViewSize(sizes[2]))
    }
}
