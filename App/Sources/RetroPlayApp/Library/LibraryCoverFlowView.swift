// SPDX-License-Identifier: GPL-3.0-or-later
import RetroPlayCore
import SwiftUI
import UIKit

/// The library as one row of 3D boxes you swipe through natively: the middle cover faces you
/// strictly in front, and the others turn on their left hinges in balanced stacks on each side.
/// Built on native `ScrollView` + `.viewAligned` paging + SwiftUI `rotation3DEffect`.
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
    @ViewBuilder let header: () -> Header

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(ControllerNavigator.self) private var navigator
    @AppStorage("retroplay.coverFlowFocus") private var memoryRaw = ""
    @AppStorage(PlaySettingsKey.interfaceSounds) private var interfaceSounds = true

    @State private var scrollPosition = ScrollPosition(idType: UUID.self)
    @State private var lastGeom: ScrollGeomState?
    @State private var pendingScrollID: UUID?
    /// The cover index derived solely from the ScrollView's real horizontal offset.
    @State private var scrolledIndex = 0
    private var liveIndex: Int {
        guard !games.isEmpty else { return 0 }
        return min(max(0, scrolledIndex), games.count - 1)
    }
    @State private var scrollStepCount = 0
    @State private var settledID: UUID?
    @State private var listKey: ListKey?
    @State private var captionHeight: CGFloat = 0
    @State private var tickPlayer = CoverFlowTickPlayer()
    @State private var scrollState = ScrollPhaseBox()

    private struct ScrollGeomState: Equatable {
        let index: Int
        let leadingInset: Int
        let contentWidth: Int
    }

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
        return abs(CGFloat(geom.leadingInset) - margin) <= 1
            && abs(CGFloat(geom.contentWidth) - expectedWidth) <= 1
    }

    /// Consumes and runs `pendingScrollID` once the carousel is idle and geometry matches the
    /// current list. Returns `true` if a pending scroll was flushed.
    @discardableResult
    private func flushPendingScroll(
        geom: ScrollGeomState?,
        width: CGFloat,
        margin: CGFloat,
        metrics: CoverFlow.Metrics
    ) -> Bool {
        guard let target = pendingScrollID,
              scrollState.phase == .idle,
              layoutMatches(geom, width: width, margin: margin, metrics: metrics) else {
            return false
        }
        pendingScrollID = nil
        scrollPosition.scrollTo(id: target, anchor: .center)
        return true
    }

    @MainActor
    private final class ScrollPhaseBox {
        var phase: ScrollPhase = .idle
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

    private var focusedGame: LibraryGame? {
        guard !games.isEmpty else { return nil }
        return games[min(liveIndex, games.count - 1)]
    }

    /// Tallest cover aspect and deepest box across the systems present in `games`.
    private var boxBounds: (tallestAspect: Double, deepest: Double) {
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
        // keeps the large title when cancelling search in Cover Flow; games present via
        // fullScreenCover so the library's navigation bar is never hidden or popped.
        ScrollView(.vertical) {
            GeometryReader { proxy in
                content(size: proxy.size)
            }
            .containerRelativeFrame([.horizontal, .vertical])
        }
        .scrollIndicators(.hidden)
        .scrollDisabled(true)
        .scrollClipDisabled()
        .background(RetroPlayTheme.canvas(for: colorScheme).ignoresSafeArea())
        #if DEBUG
        .overlay(alignment: .bottomLeading) {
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
                    .accessibilityValue("\(scrollStepCount)")
            }
            .allowsHitTesting(false)
        }
        #endif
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
        .onChange(of: liveIndex, initial: true) { _, index in
            prefetchCovers(index, 8)
        }
        .onChange(of: navigator.event) { _, event in
            guard controllerNavigation, let event, event.context == .library else { return }
            handle(event.command)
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
        .sensoryFeedback(.selection, trigger: scrollStepCount)
    }

    private func content(size: CGSize) -> some View {
        let landscape = size.width > size.height
        let carouselTop: CGFloat = landscape ? 4 : 8
        let carouselBottom: CGFloat = 12
        let captionBottom: CGFloat = landscape ? 10 : 16
        let verticalPadding = carouselTop + carouselBottom
        let room = max(40, size.height - captionHeight - verticalPadding)
        let bounds = boxBounds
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
                    captionRoom
                        .fixedSize(horizontal: false, vertical: true)
                        .overlay { caption }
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
        return ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(games) { game in
                    carouselItem(game: game, metrics: metrics)
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollDisabled(false)
        .scrollClipDisabled()
        .contentMargins(.horizontal, margin, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition($scrollPosition, anchor: .center)
        .onScrollGeometryChange(for: ScrollGeomState.self) { geometry in
            let idx = metrics.index(
                forOffset: geometry.contentOffset.x + geometry.contentInsets.leading,
                count: games.count
            )
            return ScrollGeomState(
                index: idx,
                leadingInset: Int(geometry.contentInsets.leading.rounded()),
                contentWidth: Int(geometry.contentSize.width.rounded())
            )
        } action: { _, state in
            lastGeom = state
            // Wait until UIKit applies the current list's centering content margins and width
            // before scrolling, otherwise scrollTo resolves against stale insets and lands off.
            flushPendingScroll(geom: state, width: width, margin: margin, metrics: metrics)
            if scrolledIndex != state.index {
                scrolledIndex = state.index
                coverStepped(to: state.index)
            }
        }
        .task(id: PendingScrollRequest(listKey: listKey, target: pendingScrollID)) {
            // Handles same-margin, same-count updates (such as Recently Played reordering)
            // where geometry does not change, after SwiftUI commits the updated ForEach.
            guard !Task.isCancelled else { return }
            flushPendingScroll(geom: lastGeom, width: width, margin: margin, metrics: metrics)
        }
        .onScrollPhaseChange { old, phase in
            scrollState.phase = phase
            if phase == .interacting, old != .interacting {
                pendingScrollID = nil
                interactionStarted()
            }
            if phase == .idle {
                if !flushPendingScroll(geom: lastGeom, width: width, margin: margin, metrics: metrics),
                   pendingScrollID == nil,
                   old == .interacting || old == .decelerating {
                    settle(at: liveIndex)
                }
            }
        }
        .frame(width: width, height: metrics.coverHeight)
    }

    private func carouselItem(game: LibraryGame, metrics: CoverFlow.Metrics) -> some View {
        let index = gameIndexByID?[game.id] ?? games.firstIndex(where: { $0.id == game.id }) ?? 0
        let cover = artworkProvider(game)
        let missing = missingGameIDs.contains(game.id)
        let drawn = metrics.coverSize(aspect: Double(CoverArt.aspect(cover, game: game)))
        let spineDepth = (metrics.coverWidth * CoverFlow.boxDepth(game.systemID)).rounded()
        let canvas = max(drawn.width, metrics.coverHeight) * 1.15

        let activate: () -> Void = {
            if index == liveIndex || voiceOverEnabled {
                onSelect(game)
            } else {
                move(to: index, animated: true)
            }
        }

        let box = CoverFlowBox(
            game: game,
            cover: cover,
            missing: missing,
            boxWidth: drawn.width,
            boxHeight: drawn.height,
            slotHeight: metrics.coverHeight,
            spineDepth: spineDepth,
            canvasSize: canvas,
            metrics: metrics,
            reduceMotion: reduceMotion
        )
        .frame(width: metrics.step, height: metrics.coverHeight)
        .contentShape(CoverFlowTapArea(span: metrics.restTapSpan(offset: index - liveIndex, spineDepth: spineDepth)))
        // Use onTapGesture instead of Button so a vertical drag starting on the centre
        // cover cancels instead of firing touchUpInside.
        // Ignore taps while scrolling or decelerating so tapping a passing cover only stops it.
        .onTapGesture {
            guard scrollState.phase == .idle else { return }
            activate()
        }

        return box
            .id(game.id)
            // Centre cover always strictly in front, including mid-scroll handoff.
            .zIndex(CoverFlow.layer(index: index, centeredAt: liveIndex))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { activate() }
            .accessibilityAction(named: Text("Play"), activate)
            .libraryGameAccessibility(game, missing: missing, onRequestDelete: onRequestDelete)
            .accessibilityValue(coverFlowLastPlayedText(lastPlayed[game.id]) ?? "")
            .contextMenu {
                libraryGameContextMenu(
                    game,
                    played: lastPlayed[game.id] != nil,
                    onSelect: onSelect,
                    onRequestDelete: onRequestDelete
                )
            } preview: {
                CoverFlowPreview(game: game, cover: cover, missing: missing)
                    .frame(width: drawn.width, height: drawn.height)
                    .accessibilityHidden(true)
                    .overlay {
                        Rectangle().fill(.clear)
                            .accessibilityElement()
                            .accessibilityLabel(game.displayName)
                            .accessibilityIdentifier("library.coverPreview")
                    }
            }
    }

    // MARK: Caption

    private var caption: some View {
        ZStack {
            if let game = focusedGame {
                captionBlock(
                    title: game.displayName,
                    system: game.systemID.displayName,
                    detail: subtitle(game),
                    systemColor: RetroPlayTheme.systemTint(game.systemID),
                    detailColor: missingGameIDs.contains(game.id)
                        ? Color.orange
                        : RetroPlayTheme.secondaryText(for: colorScheme),
                    reservesSpace: false
                )
                .id(game.id)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: 560)
        .animation(.easeOut(duration: 0.18), value: focusedGame?.id)
        .accessibilityHidden(!Self.captionAccessibleForTests)
        .accessibilityIdentifier("coverFlow.caption")
    }

    /// Reserved space sharing the exact fonts and spacing of `caption` so covers never jump
    /// and the caption stays clear of the covers and bottom bar at every Dynamic Type size.
    private var captionRoom: some View {
        captionBlock(
            title: " ",
            system: " ",
            detail: " ",
            systemColor: .clear,
            detailColor: .clear,
            reservesSpace: true
        )
        .hidden()
    }

    private func captionBlock(
        title: String,
        system: String,
        detail: String,
        systemColor: Color,
        detailColor: Color,
        reservesSpace: Bool
    ) -> some View {
        VStack(spacing: compactCaption ? 4 : 10) {
            Text(verbatim: title)
                .font(RetroPlayFont.titleFace(compactCaption ? .headline : .title3))
                .foregroundStyle(RetroPlayTheme.primaryText(for: colorScheme))
                .multilineTextAlignment(.center)
                .lineSpacing(0)
                .lineLimit(compactCaption ? 1 : 2, reservesSpace: reservesSpace)
                .truncationMode(.tail)
                .captionGlitch(title, enabled: !reservesSpace)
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

    private static var captionAccessibleForTests: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "RetroPlayTestCaptionAccessible")
        #else
        false
        #endif
    }

    private func subtitle(_ game: LibraryGame) -> String {
        if missingGameIDs.contains(game.id) { return "File missing" }
        return coverFlowLastPlayedText(lastPlayed[game.id]) ?? "Not played yet"
    }

    // MARK: Focus

    private func move(to index: Int, animated: Bool) {
        guard games.indices.contains(index) else { return }
        let id = games[index].id
        pendingScrollID = nil
        if animated {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                scrollPosition.scrollTo(id: id, anchor: .center)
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
        var memory = CoverFlow.Memory(raw: memoryRaw)
        if memory[filter.rawValue] != id {
            memory[filter.rawValue] = id
            memoryRaw = memory.raw
        }
    }

    private func listChanged(from old: ListKey?, to new: ListKey) {
        listKey = new
        let sameFilter = old?.filter == new.filter
        let target = CoverFlow.focus(
            in: new.ids,
            current: settledID,
            currentIndex: sameFilter ? settledID.flatMap { old?.ids.firstIndex(of: $0) } : nil,
            remembered: CoverFlow.Memory(raw: memoryRaw)[new.filter.rawValue]
        )
        guard let target, let index = new.ids.firstIndex(of: target) else {
            scrollPosition = ScrollPosition(idType: UUID.self)
            settledID = nil
            scrolledIndex = 0
            lastGeom = nil
            pendingScrollID = nil
            tickPlayer.reset(to: nil)
            return
        }
        // `liveIndex` is derived solely from the ScrollView's real offset (clamped to bounds),
        // so caption, layering, tap, and controller A always agree with the centred cover.
        tickPlayer.reset(to: index)
        move(to: index, animated: false)
    }

    private func interactionStarted() {
        tickPlayer.warmUp()
    }

    private func coverStepped(to index: Int) {
        guard scrollState.phase != .idle else { return }
        scrollStepCount += 1
        tickPlayer.indexChanged(to: index)
    }

    /// D-pad / stick left and right move a cover; A plays the middle one.
    private func handle(_ command: ControllerNavCommand) {
        guard !games.isEmpty else { return }
        let current = min(max(0, liveIndex), games.count - 1)
        switch command {
        case .left: move(to: max(0, current - 1), animated: true)
        case .right: move(to: min(games.count - 1, current + 1), animated: true)
        case .confirm: onSelect(games[current])
        case .up, .down, .back, .previousPage, .nextPage: break
        }
    }
}

private func coverFlowLastPlayedText(_ date: Date?) -> String? {
    date.map { "Played " + $0.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)) }
}

/// Pure SwiftUI hinged 3D retail box: front cover (with system case bezel) and left
/// `PackageSpine` joined at their shared hinge inside one square canvas so both faces share
/// the exact same perspective vanishing point. Pitch is flat (0°).
private struct CoverFlowBox: View {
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

        ZStack {
            // Front face with retail case bezel.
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
            .opacity(missing ? 0.45 : 1)
            .overlay(alignment: .topTrailing) {
                if missing {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white, .orange)
                        .padding(bezel + 6)
                }
            }
            .frame(width: boxWidth, height: boxHeight)
            .frame(width: canvasSize, height: canvasSize)
            .visualEffect { content, proxy in
                let pose = Self.pose(metrics: metrics, spineDepth: spineDepth, fallbackWidth: fallbackWidth, proxy: proxy)
                let angle = reduceMotion ? 0 : pose.rotation
                return content
                    .brightness(-pose.dimming)
                    .rotation3DEffect(
                        .degrees(angle),
                        axis: (x: 0, y: 1, z: 0),
                        anchor: hingeAnchor,
                        perspective: CoverFlow.perspective
                    )
            }

            if !reduceMotion {
                // Left spine face joined at the exact same hinge and vanishing point.
                PackageSpine(
                    system: game.systemID,
                    title: game.displayName,
                    cover: cover,
                    cornerRadius: bezel
                )
                .opacity(missing ? 0.45 : 1)
                .frame(width: spineDepth, height: boxHeight)
                .offset(x: -(boxWidth + spineDepth) * 0.5)
                .frame(width: canvasSize, height: canvasSize)
                .visualEffect { content, proxy in
                    let pose = Self.pose(metrics: metrics, spineDepth: spineDepth, fallbackWidth: fallbackWidth, proxy: proxy)
                    return content
                        .opacity(pose.rotation > 0.5 ? 1 : 0)
                        .brightness(-pose.dimming)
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
