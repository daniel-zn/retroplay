// SPDX-License-Identifier: GPL-3.0-or-later
import RetroPlayCore
import SwiftUI
import UIKit

/// The library as one row of 3D boxes you swipe through natively: the middle cover faces you
/// strictly in front, and the others turn on their left hinges in balanced stacks on each side.
/// Built on native `ScrollView` + `.viewAligned` snapping + SwiftUI `rotation3DEffect`.
struct LibraryCoverFlowView<Header: View>: View {
    let games: [LibraryGame]
    /// The system filter shown; each remembers its own middle game.
    let filter: SystemTab
    let onSelect: (LibraryGame) -> Void
    let artworkProvider: (LibraryGame) -> CoverArt?
    var onRequestDelete: ((LibraryGame) -> Void)?
    var lastPlayed: [UUID: Date] = [:]
    var missingGameIDs: Set<UUID> = []
    /// Takes controller moves (left / right, A).
    var controllerNavigation = false
    /// True while a game is presented over the library: silences interface sounds.
    var isGameOpen = false
    /// Bumped when a cover changes (box art downloaded, player's pictures).
    var artRevision = 0
    /// Revision incremented whenever `games` changes, avoiding O(n) comparisons per swipe tick.
    var gamesRevision: Int? = nil
    /// Precomputed `game.id -> index` map matching `games`.
    var gameIndexByID: [UUID: Int]? = nil
    /// Reads covers near the middle one ahead of time (index shown, reach either way).
    var prefetchCovers: (_ index: Int, _ reach: Int) -> Void = { _, _ in }
    /// Shared with `RetroPlayRootView` so launching from search drains tick audio before game setup.
    var tickPlayer: CoverFlowTickPlayer
    /// Pull-down trigger that opens the library search screen.
    var onPullToSearch: (() -> Void)? = nil
    @ViewBuilder let header: () -> Header

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(ControllerNavigator.self) private var navigator
    @AppStorage(PlaySettingsKey.interfaceSounds) private var interfaceSounds = true

    @State private var pendingScrollID: UUID?
    @State private var scroll = CoverFlowScrollState()
    @State private var cachedBoxBounds: (tallestAspect: Double, deepest: Double) = (0.71 * 0.97, 0)
    @State private var settledID: UUID?
    @State private var listKey: ListKey?
    @State private var captionHeight: CGFloat = 0

    private struct PendingScrollRequest: Equatable {
        let listKey: ListKey?
        let target: UUID?
    }

    private func layoutMatches(
        _ geom: ScrollGeomState?,
        width: CGFloat,
        margin: CGFloat,
        metrics: CoverFlow.Metrics
    ) -> Bool {
        guard let geom, width > 0 else { return false }
        let expectedWidth = CGFloat(games.count) * CGFloat(metrics.step)
        let expectedContainer = min(width, CGFloat(metrics.step))
        // On landscape iPhones with horizontal safe-area insets, SwiftUI adds the safe-area
        // inset on top of `.contentMargins(.horizontal, margin)`, so `leadingInset` equals
        // `margin + safeAreaLeading` while staying symmetric.
        return abs(CGFloat(geom.leadingInset) - CGFloat(geom.trailingInset)) <= 1
            && CGFloat(geom.leadingInset) >= margin - 1
            && abs(CGFloat(geom.containerWidth) - expectedContainer) <= 1
            && abs(CGFloat(geom.contentWidth) - expectedWidth) <= 1
    }

    /// Consumes and runs `pendingScrollID` once the carousel is idle and geometry matches the
    /// current list. Returns `true` if a pending scroll was flushed.
    @discardableResult
    private func flushPendingScroll(
        geom: ScrollGeomState?,
        width: CGFloat,
        margin: CGFloat,
        metrics: CoverFlow.Metrics,
        proxy: ScrollViewProxy
    ) -> Bool {
        guard let target = pendingScrollID,
              scroll.phase == .idle,
              layoutMatches(geom, width: width, margin: margin, metrics: metrics) else {
            return false
        }
        pendingScrollID = nil
        proxy.scrollTo(target, anchor: .center)
        return true
    }

    private struct TickAudioState: Equatable {
        let enabled: Bool
        let inGame: Bool
        let active: Bool
    }

    private struct ListKey: Equatable {
        let filter: SystemTab
        let ids: [UUID]
    }

    private struct ListTrigger: Equatable {
        let filter: SystemTab
        let revision: Int?
        let fallbackIDs: [UUID]?
    }

    private var compactCaption: Bool { verticalSizeClass == .compact }

    private func clampedIndex(_ raw: Int) -> Int {
        guard !games.isEmpty else { return 0 }
        return min(max(0, raw), games.count - 1)
    }

    /// Tallest cover aspect and deepest box across the systems present in `games`.
    private func computeBoxBounds() -> (tallestAspect: Double, deepest: Double) {
        guard !games.isEmpty else { return (0.71 * 0.97, 0) }
        var seen = Set<SystemID>(minimumCapacity: SystemID.allCases.count)
        let allCount = SystemID.allCases.count
        var minAspect = Double.infinity
        var maxDepth = 0.0
        for game in games {
            if seen.insert(game.systemID).inserted {
                minAspect = min(minAspect, Double(RetroPlayTheme.boxArtAspect(game.systemID)))
                maxDepth = max(maxDepth, CoverFlow.boxDepth(game.systemID))
                if seen.count == allCount { break }
            }
        }
        return ((minAspect.isFinite ? minAspect : 0.71) * 0.97, maxDepth)
    }

    var body: some View {
        #if DEBUG
        let _ = LibraryWorkProbe.coverFlow += 1
        #endif
        // Non-scrolling vertical ScrollView matching LibraryGridView's root hierarchy so UIKit
        // keeps the large title on upward drags; pull-to-search uses a downward drag gesture.
        ScrollView(.vertical) {
            GeometryReader { proxy in
                content(size: proxy.size)
            }
            .containerRelativeFrame([.horizontal, .vertical])
        }
        .scrollIndicators(.hidden)
        .scrollDisabled(true)
        .pullToSearch(enabled: onPullToSearch != nil, usesScrollView: false) {
            onPullToSearch?()
        }
        .scrollClipDisabled()
        .background(RetroPlayTheme.canvas(for: colorScheme).ignoresSafeArea())
        .overlay(alignment: .bottomLeading) {
            CoverFlowFeedbackProbe(scroll: scroll, count: games.count)
        }
        .onChange(
            of: ListTrigger(
                filter: filter,
                revision: gamesRevision,
                fallbackIDs: gamesRevision == nil ? games.map(\.id) : nil
            ),
            initial: true
        ) { _, _ in
            listChanged(from: listKey, to: ListKey(filter: filter, ids: games.map(\.id)))
        }
        .onChange(
            of: TickAudioState(enabled: interfaceSounds, inGame: isGameOpen, active: scenePhase == .active),
            initial: true
        ) { _, state in
            tickPlayer.updateState(enabled: state.enabled, inGame: state.inGame, active: state.active)
        }
        .onDisappear {
            tickPlayer.stopEngine()
        }
    }

    private func content(size: CGSize) -> some View {
        let landscape = size.width > size.height
        let carouselTop: CGFloat = landscape ? 4 : 8
        let carouselBottom: CGFloat = 12
        let captionBottom: CGFloat = landscape ? 10 : 16
        let verticalPadding = carouselTop + carouselBottom
        let room = max(40, size.height - captionHeight - verticalPadding)
        let bounds = listKey == nil ? computeBoxBounds() : cachedBoxBounds
        let fitMin = min(landscape ? 64.0 : 110.0, (room * bounds.tallestAspect).rounded(.down))
        let metrics = CoverFlow.Metrics.fitting(
            width: size.width,
            height: room,
            tallestAspect: bounds.tallestAspect,
            deepestBox: bounds.deepest,
            minimum: max(0, fitMin)
        )
        let margin = max(0, (size.width - metrics.step) / 2)

        return VStack(spacing: 0) {
            header()
            if !games.isEmpty {
                Spacer(minLength: 0)
                carousel(metrics: metrics, width: size.width, margin: margin)
                    .padding(.top, carouselTop)
                    .padding(.bottom, carouselBottom)
                VStack(spacing: 0) {
                    CoverFlowCaptionRoom(compact: compactCaption, colorScheme: colorScheme)
                        .fixedSize(horizontal: false, vertical: true)
                        .overlay {
                            CoverFlowCaption(
                                games: games,
                                scroll: scroll,
                                lastPlayed: lastPlayed,
                                missingGameIDs: missingGameIDs,
                                compact: compactCaption,
                                colorScheme: colorScheme
                            )
                        }
                        .padding(.horizontal, 24)
                        .padding(.bottom, captionBottom)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { captionHeight = $0 }
                    if !landscape {
                        Spacer(minLength: 0)
                    }
                }
                .zIndex(1)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func carousel(metrics: CoverFlow.Metrics, width: CGFloat, margin: CGFloat) -> some View {
        #if DEBUG
        let _ = LibraryWorkProbe.carousel += 1
        #endif
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(games.enumerated()), id: \.element.id) { index, game in
                        CoverFlowInteractionSlot(
                            index: index,
                            game: game,
                            missing: missingGameIDs.contains(game.id),
                            lastPlayedText: coverFlowLastPlayedText(lastPlayed[game.id]),
                            metrics: metrics,
                            scroll: scroll,
                            voiceOverEnabled: voiceOverEnabled,
                            onSelect: selectGame,
                            onMove: { move(to: $0, animated: true, proxy: proxy) },
                            onRequestDelete: onRequestDelete
                        )
                        .allowsHitTesting(false)
                        .id(game.id)
                    }
                }
                .scrollTargetLayout()
                .overlay(alignment: .leading) {
                    CoverFlowStage(
                        games: games,
                        metrics: metrics,
                        viewportWidth: width,
                        scroll: scroll,
                        lastPlayed: lastPlayed,
                        artworkProvider: artworkProvider,
                        artRevision: artRevision,
                        missingGameIDs: missingGameIDs,
                        reduceMotion: reduceMotion,
                        voiceOverEnabled: voiceOverEnabled,
                        prefetchCovers: prefetchCovers,
                        onSelect: selectGame,
                        onMove: { move(to: $0, animated: true, proxy: proxy) },
                        onRequestDelete: onRequestDelete
                    )
                    .frame(width: CGFloat(games.count) * CGFloat(metrics.step), height: metrics.coverHeight, alignment: .leading)
                    .accessibilityHidden(true)
                }
            }
            .scrollIndicators(.hidden)
            .scrollDisabled(false)
            .scrollClipDisabled()
            .contentMargins(.horizontal, margin, for: .scrollContent)
            // The default limit stops every flick after a few covers on iPhone widths and brakes
            // it early; without it a flick coasts like any native scroll, still landing on a cover.
            .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
            .onScrollGeometryChange(for: ScrollGeomState.self) { geometry in
                let offset = geometry.contentOffset.x + geometry.contentInsets.leading
                let s = metrics.step > 0 ? offset / metrics.step : 0
                let anchor = min(max(Int(floor(s)), 0), max(0, games.count - 1))
                return ScrollGeomState(
                    index: metrics.index(forOffset: offset, count: games.count),
                    layerIndex: metrics.layerIndex(forOffset: offset, count: games.count),
                    windowAnchor: anchor,
                    leadingInset: Int(geometry.contentInsets.leading.rounded()),
                    trailingInset: Int(geometry.contentInsets.trailing.rounded()),
                    containerWidth: Int(geometry.containerSize.width.rounded()),
                    contentWidth: Int(geometry.contentSize.width.rounded())
                )
            } action: { _, state in
                scroll.lastGeom = state
                // Wait until UIKit applies the current list's centering content margins and width
                // before scrolling, otherwise scrollTo resolves against stale insets and lands off.
                flushPendingScroll(geom: state, width: width, margin: margin, metrics: metrics, proxy: proxy)
                if scroll.layerIndex != state.layerIndex {
                    scroll.layerIndex = state.layerIndex
                }
                if scroll.windowAnchor != state.windowAnchor {
                    scroll.windowAnchor = state.windowAnchor
                }
                if scroll.index != state.index {
                    scroll.index = state.index
                    coverStepped(to: state.index)
                }
            }
            .task(id: PendingScrollRequest(listKey: listKey, target: pendingScrollID)) {
                // Handles same-margin, same-count updates (such as Recently Played reordering)
                // where geometry does not change, after SwiftUI commits the updated ForEach.
                guard !Task.isCancelled else { return }
                flushPendingScroll(geom: scroll.lastGeom, width: width, margin: margin, metrics: metrics, proxy: proxy)
            }
            .onScrollPhaseChange { old, phase in
                scroll.phase = phase
                if phase == .interacting, old != .interacting {
                    pendingScrollID = nil
                    interactionStarted()
                }
                if phase == .idle {
                    if !flushPendingScroll(geom: scroll.lastGeom, width: width, margin: margin, metrics: metrics, proxy: proxy),
                       pendingScrollID == nil,
                       old == .interacting || old == .decelerating {
                        settle(at: clampedIndex(scroll.index))
                    }
                }
            }
            .onChange(of: navigator.event) { _, event in
                guard controllerNavigation, let event, event.context == .library else { return }
                handle(event.command, proxy: proxy)
            }
            .frame(width: width, height: metrics.coverHeight)
        }
    }

    // MARK: Focus

    private func move(to index: Int, animated: Bool, proxy: ScrollViewProxy? = nil) {
        guard games.indices.contains(index) else { return }
        let id = games[index].id
        pendingScrollID = nil
        if animated, let proxy {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                proxy.scrollTo(id, anchor: .center)
            }
        } else {
            // Defer non-animated list/filter scrolls until geometry matches the new list's
            // margins and content width (or the post-commit task runs for same-size reorders).
            pendingScrollID = id
        }
        settle(at: index)
    }

    private func settle(at index: Int) {
        guard games.indices.contains(index) else { return }
        let id = games[index].id
        settledID = id
        scroll.setFocusMemory(id, for: filter.rawValue)
    }

    private func selectGame(_ game: LibraryGame) {
        tickPlayer.stopEngine(wait: true)
        onSelect(game)
    }

    private func listChanged(from old: ListKey?, to new: ListKey) {
        listKey = new
        cachedBoxBounds = computeBoxBounds()
        let sameFilter = old?.filter == new.filter
        let remembered = scroll.focusMemory(for: new.filter.rawValue)
        let target = CoverFlow.focus(
            in: new.ids,
            current: settledID,
            currentIndex: sameFilter ? settledID.flatMap { old?.ids.firstIndex(of: $0) } : nil,
            remembered: remembered
        )
        guard let target, let index = new.ids.firstIndex(of: target) else {
            settledID = nil
            scroll.index = 0
            scroll.layerIndex = 0
            scroll.windowAnchor = 0
            scroll.lastGeom = nil
            pendingScrollID = nil
            tickPlayer.reset(to: nil)
            return
        }
        // `scroll.index`, `scroll.layerIndex`, and `scroll.windowAnchor` are derived solely
        // from the ScrollView's real offset so caption, layering, tap, and controller A always
        // agree with the centred cover.
        tickPlayer.reset(to: index)
        move(to: index, animated: false)
    }

    private func interactionStarted() {
        tickPlayer.warmUp()
    }

    private func coverStepped(to index: Int) {
        guard scroll.phase != .idle else { return }
        scroll.scrollStepCount += 1
        tickPlayer.indexChanged(to: index)
    }

    /// D-pad / stick left and right move a cover; A plays the middle one.
    private func handle(_ command: ControllerNavCommand, proxy: ScrollViewProxy) {
        guard !games.isEmpty else { return }
        let current = clampedIndex(scroll.index)
        switch command {
        case .left: move(to: max(0, current - 1), animated: true, proxy: proxy)
        case .right: move(to: min(games.count - 1, current + 1), animated: true, proxy: proxy)
        case .confirm: selectGame(games[current])
        case .up, .down, .back, .previousPage, .nextPage: break
        }
    }
}

private let coverFlowFocusKey = "retroplay.coverFlowFocus"
// Separate suite so saving the remembered cover never posts UserDefaults.didChangeNotification
// on UserDefaults.standard and triggers @AppStorage rebuilds in LibraryHomeView mid-settle.
@MainActor
private let coverFlowFocusDefaults = UserDefaults(suiteName: "com.danielzn.retroplay.coverFlow")

private struct ScrollGeomState: Equatable {
    let index: Int
    let layerIndex: Int
    let windowAnchor: Int
    let leadingInset: Int
    let trailingInset: Int
    let containerWidth: Int
    let contentWidth: Int
}

/// Observable scroll state isolated from `LibraryCoverFlowView.body` so crossing a cover
/// updates only the caption, layer order, tap area, feedback, and visible window.
@MainActor
@Observable
private final class CoverFlowScrollState {
    var index = 0
    var layerIndex = 0
    var windowAnchor = 0
    var scrollStepCount = 0
    var phase: ScrollPhase = .idle
    @ObservationIgnored var lastGeom: ScrollGeomState?
    @ObservationIgnored private var loadedFocusMemory: CoverFlow.Memory?

    private func focusMemory() -> CoverFlow.Memory {
        if let loadedFocusMemory { return loadedFocusMemory }
        let args = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        let raw = (args[coverFlowFocusKey] as? String)
            ?? coverFlowFocusDefaults?.string(forKey: coverFlowFocusKey)
            ?? UserDefaults.standard.string(forKey: coverFlowFocusKey)
            ?? ""
        let memory = CoverFlow.Memory(raw: raw)
        loadedFocusMemory = memory
        return memory
    }

    func focusMemory(for filter: String) -> UUID? {
        focusMemory()[filter]
    }

    func setFocusMemory(_ id: UUID, for filter: String) {
        var memory = focusMemory()
        guard memory[filter] != id else { return }
        memory[filter] = id
        loadedFocusMemory = memory
        coverFlowFocusDefaults?.set(memory.raw, forKey: coverFlowFocusKey)
    }
}

/// Visual and touch-interactive overlay keeping every cover that can touch the viewport mounted
/// (with a small buffer for fast flicks and rubber-banding), decoupled from `LazyHStack` culling
/// so outer drawn covers in landscape stay tappable and long-pressable with exact layer order.
private struct CoverFlowStage: View {
    let games: [LibraryGame]
    let metrics: CoverFlow.Metrics
    let viewportWidth: CGFloat
    let scroll: CoverFlowScrollState
    let lastPlayed: [UUID: Date]
    let artworkProvider: (LibraryGame) -> CoverArt?
    let artRevision: Int
    let missingGameIDs: Set<UUID>
    let reduceMotion: Bool
    let voiceOverEnabled: Bool
    let prefetchCovers: (_ index: Int, _ reach: Int) -> Void
    let onSelect: (LibraryGame) -> Void
    let onMove: (Int) -> Void
    let onRequestDelete: ((LibraryGame) -> Void)?

    var body: some View {
        let reach = metrics.visibleReach(viewportWidth: Double(viewportWidth))
        let prefetchReach = max(reach.left, reach.right) + 6
        let anchor = games.isEmpty ? 0 : min(max(0, scroll.windowAnchor), games.count - 1)
        let start = max(0, anchor - reach.left - 3)
        let end = games.isEmpty ? -1 : min(games.count - 1, anchor + reach.right + 3)

        ZStack(alignment: .leading) {
            if start <= end {
                ForEach(Array(zip(start...end, games[start...end])), id: \.1.id) { index, game in
                    let cover = artworkProvider(game)
                    let drawn = metrics.coverSize(aspect: Double(CoverArt.aspect(cover, game: game)))
                    let spineDepth = (metrics.coverWidth * CoverFlow.boxDepth(game.systemID)).rounded()
                    let canvas = max(drawn.width, metrics.coverHeight) * 1.15
                    let missing = missingGameIDs.contains(game.id)
                    CoverFlowStageSlot(
                        index: index,
                        game: game,
                        cover: cover,
                        missing: missing,
                        played: lastPlayed[game.id] != nil,
                        boxWidth: drawn.width,
                        boxHeight: drawn.height,
                        spineDepth: spineDepth,
                        canvasSize: canvas,
                        metrics: metrics,
                        scroll: scroll,
                        reduceMotion: reduceMotion,
                        voiceOverEnabled: voiceOverEnabled,
                        onSelect: onSelect,
                        onMove: onMove,
                        onRequestDelete: onRequestDelete
                    )
                    .offset(x: CGFloat(index) * CGFloat(metrics.step))
                    .zIndex(CoverFlow.layer(index: index, centeredAt: scroll.layerIndex))
                }
            }
        }
        .onChange(of: scroll.windowAnchor, initial: true) { _, newAnchor in
            guard !games.isEmpty else { return }
            prefetchCovers(min(max(0, newAnchor), games.count - 1), prefetchReach)
        }
    }
}

/// One mounted visual cover with its hit-test span, tap, and context menu matching drawn order.
private struct CoverFlowStageSlot: View {
    let index: Int
    let game: LibraryGame
    let cover: CoverArt?
    let missing: Bool
    let played: Bool
    let boxWidth: Double
    let boxHeight: Double
    let spineDepth: Double
    let canvasSize: Double
    let metrics: CoverFlow.Metrics
    let scroll: CoverFlowScrollState
    let reduceMotion: Bool
    let voiceOverEnabled: Bool
    let onSelect: (LibraryGame) -> Void
    let onMove: (Int) -> Void
    let onRequestDelete: ((LibraryGame) -> Void)?

    var body: some View {
        let activate: () -> Void = {
            if index == scroll.index || voiceOverEnabled {
                onSelect(game)
            } else {
                onMove(index)
            }
        }

        CoverFlowBox(
            game: game,
            cover: cover,
            missing: missing,
            boxWidth: boxWidth,
            boxHeight: boxHeight,
            slotHeight: metrics.coverHeight,
            spineDepth: spineDepth,
            canvasSize: canvasSize,
            metrics: metrics,
            reduceMotion: reduceMotion
        )
        .equatable()
        .frame(width: metrics.step, height: metrics.coverHeight)
        .contentShape(CoverFlowTapArea(span: metrics.restTapSpan(offset: index - scroll.index, spineDepth: spineDepth)))
        // Use onTapGesture instead of Button so a vertical drag starting on the centre
        // cover cancels instead of firing touchUpInside.
        // Ignore taps while scrolling or decelerating so tapping a passing cover only stops it.
        .onTapGesture {
            guard scroll.phase == .idle else { return }
            activate()
        }
        .contextMenu {
            libraryGameContextMenu(
                game,
                played: played,
                onSelect: onSelect,
                onRequestDelete: onRequestDelete
            )
        } preview: {
            CoverFlowPreview(game: game, cover: cover, missing: missing)
                .frame(width: boxWidth, height: boxHeight)
                .accessibilityHidden(true)
                .overlay {
                    Rectangle().fill(.clear)
                        .accessibilityElement()
                        .accessibilityLabel(game.displayName)
                        .accessibilityIdentifier("library.coverPreview")
                }
        }
    }
}

/// VoiceOver slot inside `LazyHStack` so VoiceOver always walks games in list order across the
/// entire library while visual boxes, taps, and context menus live in `CoverFlowStage`.
private struct CoverFlowInteractionSlot: View {
    let index: Int
    let game: LibraryGame
    let missing: Bool
    let lastPlayedText: String?
    let metrics: CoverFlow.Metrics
    let scroll: CoverFlowScrollState
    let voiceOverEnabled: Bool
    let onSelect: (LibraryGame) -> Void
    let onMove: (Int) -> Void
    let onRequestDelete: ((LibraryGame) -> Void)?

    var body: some View {
        let spineDepth = (metrics.coverWidth * CoverFlow.boxDepth(game.systemID)).rounded()
        let activate: () -> Void = {
            if index == scroll.index || voiceOverEnabled {
                onSelect(game)
            } else {
                onMove(index)
            }
        }

        Color.clear
            .frame(width: metrics.step, height: metrics.coverHeight)
            // Keep the visual tap span on the accessibility element so VoiceOver highlights the
            // drawn cover width while `.allowsHitTesting(false)` lets touches reach CoverFlowStage.
            .contentShape(CoverFlowTapArea(span: metrics.restTapSpan(offset: index - scroll.index, spineDepth: spineDepth)))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { activate() }
            .accessibilityAction(named: Text("Play"), activate)
            .libraryGameAccessibility(game, missing: missing, onRequestDelete: onRequestDelete)
            .accessibilityValue(lastPlayedText ?? "")
    }
}

/// Hosts selection haptics and debug position probes without subscribing `LibraryCoverFlowView`
/// to per-cover scroll updates.
private struct CoverFlowFeedbackProbe: View {
    let scroll: CoverFlowScrollState
    let count: Int

    var body: some View {
        #if DEBUG
        let liveIndex = count == 0 ? 0 : min(max(0, scroll.index), count - 1)
        ZStack {
            Rectangle()
                .fill(.white.opacity(0.02))
                .frame(width: 2, height: 2)
                .accessibilityElement()
                .accessibilityIdentifier("coverFlow.position")
                .accessibilityValue("\(liveIndex)")
            Rectangle()
                .fill(.white.opacity(0.02))
                .frame(width: 2, height: 2)
                .accessibilityElement()
                .accessibilityIdentifier("coverFlow.feedback")
                .accessibilityValue("\(scroll.scrollStepCount)")
        }
        .allowsHitTesting(false)
        .sensoryFeedback(.selection, trigger: scroll.scrollStepCount)
        #else
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .sensoryFeedback(.selection, trigger: scroll.scrollStepCount)
        #endif
    }
}

/// Caption for the centred game: updates directly in place while scrolling (no overlapping
/// cross-fades or restarted glitch tasks) and runs the title glitch once settled.
private struct CoverFlowCaption: View {
    let games: [LibraryGame]
    let scroll: CoverFlowScrollState
    let lastPlayed: [UUID: Date]
    let missingGameIDs: Set<UUID>
    let compact: Bool
    let colorScheme: ColorScheme

    private var focusedGame: LibraryGame? {
        guard !games.isEmpty else { return nil }
        return games[min(max(0, scroll.index), games.count - 1)]
    }

    var body: some View {
        let settled = scroll.phase == .idle
        ZStack {
            if let game = focusedGame {
                coverFlowCaptionBlock(
                    title: game.displayName,
                    system: game.systemID.displayName,
                    detail: missingGameIDs.contains(game.id)
                        ? "File missing"
                        : (coverFlowLastPlayedText(lastPlayed[game.id]) ?? "Not played yet"),
                    systemColor: RetroPlayTheme.systemTint(game.systemID),
                    detailColor: missingGameIDs.contains(game.id)
                        ? Color.orange
                        : RetroPlayTheme.secondaryText(for: colorScheme),
                    compact: compact,
                    colorScheme: colorScheme,
                    reservesSpace: false,
                    glitch: settled
                )
            }
        }
        .frame(maxWidth: 560)
        .accessibilityHidden(!Self.captionAccessibleForTests)
        .accessibilityIdentifier("coverFlow.caption")
    }

    private static var captionAccessibleForTests: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "RetroPlayTestCaptionAccessible")
        #else
        false
        #endif
    }
}

/// Reserved space sharing the exact fonts and spacing of `CoverFlowCaption` so covers never
/// jump and the caption stays clear of the covers and bottom bar at every Dynamic Type size.
private struct CoverFlowCaptionRoom: View {
    let compact: Bool
    let colorScheme: ColorScheme

    var body: some View {
        coverFlowCaptionBlock(
            title: " ",
            system: " ",
            detail: " ",
            systemColor: .clear,
            detailColor: .clear,
            compact: compact,
            colorScheme: colorScheme,
            reservesSpace: true,
            glitch: false
        )
        .hidden()
    }
}

@MainActor
private func coverFlowCaptionBlock(
    title: String,
    system: String,
    detail: String,
    systemColor: Color,
    detailColor: Color,
    compact: Bool,
    colorScheme: ColorScheme,
    reservesSpace: Bool,
    glitch: Bool
) -> some View {
    VStack(spacing: compact ? 4 : 10) {
        Text(verbatim: title)
            .font(RetroPlayFont.titleFace(compact ? .headline : .title3))
            .foregroundStyle(RetroPlayTheme.primaryText(for: colorScheme))
            .multilineTextAlignment(.center)
            .lineSpacing(0)
            .lineLimit(compact ? 1 : 2, reservesSpace: reservesSpace)
            .truncationMode(.tail)
            .captionGlitch(title, enabled: glitch)
        HStack(spacing: 8) {
            Text(verbatim: system)
                .foregroundStyle(systemColor)
            Text("·")
                .foregroundStyle(RetroPlayTheme.secondaryText(for: colorScheme))
            Text(verbatim: detail)
                .foregroundStyle(detailColor)
        }
        .font(RetroPlayFont.subheadline)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }
    .frame(maxWidth: 560)
}

private func coverFlowLastPlayedText(_ date: Date?) -> String? {
    date.map { "Played " + $0.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)) }
}

/// Pure SwiftUI hinged 3D retail box: front cover (with system case bezel) and left
/// `PackageSpine` joined at their shared hinge inside one square canvas so both faces share
/// the exact same perspective vanishing point. Pitch is flat (0°).
private struct CoverFlowBox: View, Equatable {
    let game: LibraryGame
    let cover: CoverArt?
    let missing: Bool
    let boxWidth: CGFloat
    let boxHeight: CGFloat
    let slotHeight: CGFloat
    let spineDepth: CGFloat
    let canvasSize: CGFloat
    let metrics: CoverFlow.Metrics
    let reduceMotion: Bool

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.game.id == rhs.game.id
            && lhs.cover?.image === rhs.cover?.image
            && lhs.cover?.isBoxArt == rhs.cover?.isBoxArt
            && lhs.missing == rhs.missing
            && lhs.boxWidth == rhs.boxWidth
            && lhs.boxHeight == rhs.boxHeight
            && lhs.slotHeight == rhs.slotHeight
            && lhs.spineDepth == rhs.spineDepth
            && lhs.canvasSize == rhs.canvasSize
            && lhs.metrics == rhs.metrics
            && lhs.reduceMotion == rhs.reduceMotion
    }

    nonisolated private static func pose(
        metrics: CoverFlow.Metrics,
        spineDepth: CGFloat,
        fallbackWidth: CGFloat,
        proxy: GeometryProxy
    ) -> CoverFlow.Pose {
        let midX = proxy.frame(in: .scrollView(axis: .horizontal)).midX
        let vw = proxy.bounds(of: .scrollView(axis: .horizontal))?.width ?? fallbackWidth
        return metrics.pose(distance: midX - vw / 2, spineDepth: spineDepth)
    }

    var body: some View {
        #if DEBUG
        let _ = LibraryWorkProbe.coverBoxes += 1
        #endif
        let metrics = self.metrics
        let spineDepth = self.spineDepth
        let fallbackWidth = self.canvasSize
        let reduceMotion = self.reduceMotion
        let package = RetailPackage.of(game.systemID)
        let bezel = min(spineDepth * package.edgeRounding, spineDepth * 0.5, boxWidth * 0.2)
        let outerColor: Color = package.plastic?.color
            ?? cover.flatMap({ $0.isBoxArt ? CoverEdgeColor.left(of: $0.image) : nil }).map({ Color(uiColor: $0) })
            ?? RetroPlayTheme.systemTint(game.systemID)
        let innerRadius = max(bezel * 0.4, 2)
        let hingeAnchor = UnitPoint(x: 0.5 - (boxWidth * 0.5) / canvasSize, y: 0.5)
        let yBottomShift = (slotHeight - boxHeight) * 0.5
        let spineFront = min(bezel, spineDepth * 0.5)
        let spineBack = min(bezel * 0.6, spineDepth * 0.3)

        ZStack {
            // Front face with retail case bezel; dim with an alpha-blended tint layer instead of
            // `.brightness`, which forces an offscreen filter pass per face on every frame.
            ZStack {
                GameArtworkView(
                    game: game,
                    artwork: cover?.image,
                    isBoxArt: cover?.isBoxArt ?? false,
                    cornerRadius: innerRadius,
                    labelTitleSize: 16
                )
                .padding(bezel)
                .background {
                    RoundedRectangle(cornerRadius: bezel, style: .continuous)
                        .fill(outerColor)
                }
                .overlay(alignment: .topTrailing) {
                    if missing {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white, .orange)
                            .padding(bezel + 6)
                    }
                }
                Color.black
                    .clipShape(RoundedRectangle(cornerRadius: bezel, style: .continuous))
                    .visualEffect { content, proxy in
                        content.opacity(Self.pose(metrics: metrics, spineDepth: spineDepth, fallbackWidth: fallbackWidth, proxy: proxy).dimming)
                    }
            }
            .opacity(missing ? 0.45 : 1)
            .frame(width: boxWidth, height: boxHeight)
            .frame(width: canvasSize, height: canvasSize)
            .visualEffect { content, proxy in
                let pose = Self.pose(metrics: metrics, spineDepth: spineDepth, fallbackWidth: fallbackWidth, proxy: proxy)
                let angle = reduceMotion ? 0 : pose.rotation
                return content
                    .rotation3DEffect(
                        .degrees(angle),
                        axis: (x: 0, y: 1, z: 0),
                        anchor: hingeAnchor,
                        perspective: CoverFlow.perspective
                    )
            }

            if !reduceMotion {
                // Left spine face joined at the exact same hinge and vanishing point.
                ZStack {
                    PackageSpine(
                        system: game.systemID,
                        title: game.displayName,
                        cover: cover,
                        cornerRadius: bezel
                    )
                    .frame(width: spineDepth, height: boxHeight)
                    .offset(x: -(boxWidth + spineDepth) * 0.5)
                    .frame(width: canvasSize, height: canvasSize)
                    Color.black
                        .clipShape(UnevenRoundedRectangle(
                            topLeadingRadius: spineBack,
                            bottomLeadingRadius: spineBack,
                            bottomTrailingRadius: spineFront,
                            topTrailingRadius: spineFront,
                            style: .continuous
                        ))
                        .frame(width: spineDepth, height: boxHeight)
                        .offset(x: -(boxWidth + spineDepth) * 0.5)
                        .frame(width: canvasSize, height: canvasSize)
                        .visualEffect { content, proxy in
                            content.opacity(Self.pose(metrics: metrics, spineDepth: spineDepth, fallbackWidth: fallbackWidth, proxy: proxy).dimming)
                        }
                }
                .opacity(missing ? 0.45 : 1)
                .visualEffect { content, proxy in
                    let pose = Self.pose(metrics: metrics, spineDepth: spineDepth, fallbackWidth: fallbackWidth, proxy: proxy)
                    return content
                        .opacity(pose.rotation > 0.5 ? 1 : 0)
                        .rotation3DEffect(
                            .degrees(pose.rotation - 90.0),
                            axis: (x: 0, y: 1, z: 0),
                            anchor: hingeAnchor,
                            perspective: CoverFlow.perspective
                        )
                }
            }
        }
        .frame(width: canvasSize, height: canvasSize)
        .offset(y: yBottomShift)
        .visualEffect { content, proxy in
            content.offset(x: Self.pose(metrics: metrics, spineDepth: spineDepth, fallbackWidth: fallbackWidth, proxy: proxy).xShift)
        }
        .allowsHitTesting(false)
    }
}

private extension View {
    @ViewBuilder
    func captionGlitch(_ text: String, enabled: Bool) -> some View {
        if enabled {
            retroPlayTitleGlitch(text)
        } else {
            self
        }
    }
}

/// One cover facing front for the long-press preview.
private struct CoverFlowPreview: View {
    let game: LibraryGame
    let cover: CoverArt?
    let missing: Bool

    var body: some View {
        GameArtworkView(
            game: game,
            artwork: cover?.image,
            isBoxArt: cover?.isBoxArt ?? false,
            cornerRadius: 10,
            labelTitleSize: 16
        )
        .opacity(missing ? 0.45 : 1)
        .overlay(alignment: .topTrailing) {
            if missing {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white, .orange)
                    .padding(8)
            }
        }
    }
}

/// Hit-test region matching the cover's drawn horizontal span at rest so tapping anywhere on
/// the centre cover always plays it instead of hitting a neighbour's layout slot.
private struct CoverFlowTapArea: Shape {
    let span: (left: Double, right: Double)

    func path(in rect: CGRect) -> Path {
        Path(CGRect(
            x: rect.midX + span.left,
            y: rect.minY,
            width: max(span.right - span.left, 1),
            height: rect.height
        ))
    }
}
