// SPDX-License-Identifier: GPL-3.0-or-later
import UIKit
import SwiftUI
import RetroPlayCore

// MARK: - Activity

/// "Last played" per game. Play auto-saves a state on exit, so the newest save
/// state's date is when the game was last played — no extra bookkeeping needed.
enum LibraryActivity {
    static func lastPlayed(for games: [LibraryGame]) async -> [UUID: Date] {
        await Task.detached(priority: .utility) {
            SaveStateStore.newestDates(for: games)
        }.value
    }
}

// MARK: - Sort

/// The sorted library, worked out again only when the games, the filter, the order or the
/// play dates change: the root view is evaluated again for every cover that downloads, and
/// sorting 2,000 games by name each time took milliseconds of the main thread.
@MainActor
final class LibrarySortCache {
    private struct Key {
        let games: [LibraryGame]
        let system: SystemID?
        let sort: LibrarySort
        let lastPlayed: [UUID: Date]
    }
    private var key: Key?
    private var result: [LibraryGame] = []
    private(set) var sortedRevision = 0
    private(set) var sortedIndexByID: [UUID: Int] = [:]
    private var countsGames: [LibraryGame]?
    private var countsResult: [SystemTab: Int] = [:]

    func sorted(_ games: [LibraryGame], system: SystemID?, sort: LibrarySort, lastPlayed: [UUID: Date]) -> [LibraryGame] {
        if let key, key.system == system, key.sort == sort, key.games == games, key.lastPlayed == lastPlayed {
            return result
        }
        key = Key(games: games, system: system, sort: sort, lastPlayed: lastPlayed)
        result = Perf.measure("LibrarySort") {
            sort.sorted(system.map { system in games.filter { $0.systemID == system } } ?? games, lastPlayed: lastPlayed)
        }
        sortedRevision += 1
        var indexByID: [UUID: Int] = [:]
        indexByID.reserveCapacity(result.count)
        for (idx, game) in result.enumerated() {
            indexByID[game.id] = idx
        }
        sortedIndexByID = indexByID
        return result
    }

    func tabCounts(for games: [LibraryGame]) -> [SystemTab: Int] {
        if let countsGames, countsGames == games {
            return countsResult
        }
        countsGames = games
        var bySystem: [SystemID: Int] = [:]
        for game in games {
            bySystem[game.systemID, default: 0] += 1
        }
        var counts: [SystemTab: Int] = [.all: games.count]
        for tab in SystemTab.allCases {
            if let system = tab.systemID { counts[tab] = bySystem[system] ?? 0 }
        }
        countsResult = counts
        return counts
    }
}

// MARK: - Layout

/// How the library shows its games (Settings → Library Layout). Search always uses the grid.
enum LibraryLayout: String, CaseIterable, Identifiable {
    case grid
    case coverFlow

    /// The user-defaults key it's remembered under.
    static let storageKey = "retroplay.libraryLayout"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grid: return "Grid"
        case .coverFlow: return "Cover Flow"
        }
    }
}

struct SectionHeading: View {
    let title: String
    var trailing: String? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title.uppercased())
                .font(RetroPlayFont.titleFace(.caption))
                .foregroundStyle(RetroPlayTheme.primaryText(for: colorScheme))
                .retroPlayTitleGlitch(title)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if let trailing {
                Text(trailing)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .font(RetroPlayFont.caption2)
                    .foregroundStyle(RetroPlayTheme.secondaryText(for: colorScheme))
            }
        }
    }
}

// MARK: - Top bar

/// An icon button in the library's top bar, kept magenta whether the bar is clear (at the top)
/// or has its scrolled background.
struct LibraryTopBarButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            LibraryTopBarIcon(symbol: symbol)
        }
        .accessibilityLabel(title)
        .accessibilityIdentifier("library.\(title.lowercased())")
    }
}

/// A top-bar icon: the plain symbol, laid out and spaced by the bar itself.
struct LibraryTopBarIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            // System body size, as toolbar symbols normally are (and growing with Dynamic
            // Type), not the app's text font set as the environment default.
            .font(.body)
            // The bar's scrolled look recolours plain tinted items white; an explicit style
            // keeps the accent.
            .foregroundStyle(RetroPlayTheme.accent)
    }
}

/// The bottom bar's status while saves are found: a spinner and what it's doing.
struct LibraryImportStatus: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(text)
                .font(RetroPlayFont.footnote)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// The top bar's button while games copy in: a spinning progress symbol; tapped, a popover
/// lists each copy with its progress, how it ended, and a cancel.
struct LibraryImportsButton: View {
    @ObservedObject var imports: GameImports
    /// Its status is on screen, from showing until it has wholly gone: the button (the
    /// popover's anchor) stays until then.
    @Binding var statusOnScreen: Bool
    @State private var showsStatus = false

    var body: some View {
        Button { showsStatus = true } label: {
            LibraryTopBarIcon(symbol: "progress.indicator")
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: imports.isRunning)
        }
        .accessibilityLabel("Imports")
        .accessibilityValue(summary)
        .accessibilityIdentifier("library.imports")
        .popover(isPresented: $showsStatus) {
            LibraryImportList(imports: imports)
                .presentationCompactAdaptation(.popover)
                .onAppear { statusOnScreen = true }
                .onDisappear { statusOnScreen = false }
        }
    }

    private var summary: String {
        let running = imports.items.filter(\.isRunning).count
        return "Importing \(gameCountText(running))"
    }
}

/// Each game of this round of imports: its name, then its copy's progress or how it ended.
private struct LibraryImportList: View {
    @ObservedObject var imports: GameImports

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(imports.items) { item in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name)
                                .lineLimit(2)
                            Text(detail(item))
                                .font(RetroPlayFont.footnote)
                                .monospacedDigit()
                                .foregroundStyle(isFailed(item) ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("library.imports.item")
                        Spacer(minLength: 0)
                        if item.isRunning {
                            Button("Cancel", systemImage: "xmark.circle.fill", role: .cancel) {
                                imports.cancel(item.id)
                            }
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Cancel \(item.name)")
                            .accessibilityIdentifier("library.imports.cancel")
                        }
                    }
                    if item.isRunning {
                        ProgressView(value: item.fraction ?? 0)
                            .accessibilityIdentifier("library.imports.progress")
                    }
                }
            }
        }
        .padding(20)
        .frame(minWidth: 280, maxWidth: 360)
    }

    private func isFailed(_ item: GameImports.Item) -> Bool {
        if case .failed = item.state { return true }
        return false
    }

    private func detail(_ item: GameImports.Item) -> String {
        switch item.state {
        case .waiting:
            return "Waiting"
        case .copying:
            let copied = item.copied.formatted(.byteCount(style: .file))
            guard let total = item.total, let fraction = item.fraction else { return copied }
            return "\(copied) of \(total.formatted(.byteCount(style: .file))) · \(fraction.formatted(.percent.precision(.fractionLength(0))))"
        case .done:
            return "Imported"
        case .failed(let reason):
            return reason
        case .cancelled:
            return "Cancelled"
        }
    }
}

/// "+": add games, or saves for games already in the library. A menu like the filter's, so
/// both open the same way from the same bar.
struct LibraryImportMenu: View {
    let onImportGames: () -> Void
    let onImportSaves: () -> Void

    var body: some View {
        Menu {
            Button(action: onImportGames) {
                Label {
                    Text("Games")
                    Text("ROMs and discs")
                } icon: {
                    Image(systemName: "gamecontroller")
                }
            }
            .accessibilityIdentifier("library.import.games")
            Button(action: onImportSaves) {
                Label {
                    Text("Saves")
                    Text("A folder to search for saves")
                } icon: {
                    Image(systemName: "sdcard")
                }
            }
            .accessibilityIdentifier("library.import.saves")
        } label: {
            LibraryTopBarIcon(symbol: "plus")
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Import")
        .accessibilityIdentifier("library.import")
    }
}

/// The sort (first, so it's in reach however many systems follow) and the system filter, in
/// one menu behind a top-bar button. The filters list
/// their game counts and mark the one showing; L1 / R1 on a controller step through the same
/// list.
struct LibraryFilterMenu: View {
    @Binding var selection: SystemTab
    @Binding var sort: LibrarySort
    let tabs: [SystemTab]
    let counts: [SystemTab: Int]

    var body: some View {
        Menu {
            Section {
                Picker(selection: $sort) {
                    ForEach(LibrarySort.allCases) { option in
                        Label(option.title, systemImage: option.symbol).tag(option)
                    }
                } label: {
                    Text("Sort By")
                    Text(sort.title)
                }
                .pickerStyle(.menu)
            }
            Section {
                ForEach(tabs) { tab in
                    // Toggles: the menu marks the one showing, and the second line is the
                    // row's subtitle.
                    Toggle(isOn: binding(for: tab)) {
                        Text(tab == .all ? "All Games" : tab.systemID?.displayName ?? tab.title)
                        Text(gameCountText(counts[tab] ?? 0))
                    }
                }
            }
        } label: {
            LibraryTopBarIcon(
                symbol: selection == .all
                    ? "line.3.horizontal.decrease"
                    : "line.3.horizontal.decrease.circle.fill"
            )
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Filter")
        .accessibilityIdentifier("library.filter")
        .accessibilityValue(
            "\(selection == .all ? "All games" : selection.title), sorted by \(sort.title)"
        )
    }

    private func binding(for tab: SystemTab) -> Binding<Bool> {
        Binding(
            get: { selection == tab },
            set: { on in
                guard on else { return }
                withAnimation(.easeOut(duration: 0.15)) { selection = tab }
            }
        )
    }
}

// MARK: - Empty states

/// First run: explain what to do and what's supported, with one big Import button.
struct LibraryOnboardingView: View {
    let onImport: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 14) {
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(RetroPlayTheme.accent)
                    .symbolEffect(.pulse, options: .repeating)
                Text("INSERT GAME")
                    .font(RetroPlayFont.titleFace(.title3))
                    .foregroundStyle(RetroPlayTheme.primaryText(for: colorScheme))
                    .retroPlayTitleGlitch("INSERT GAME")
                Text("Import games you own from Files. RetroPlay picks the system and core for you.")
                    .font(RetroPlayFont.subheadline)
                    .lineSpacing(2)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(RetroPlayTheme.secondaryText(for: colorScheme))
            }

            Button(action: onImport) {
                Label("Import Games", systemImage: "plus")
                    .font(RetroPlayFont.headline)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .buttonBorderShape(.capsule)

            VStack(spacing: 0) {
                ForEach(Array(SystemID.allCases.enumerated()), id: \.element) { index, system in
                    if index > 0 { Divider().opacity(0.5) }
                    HStack(spacing: 10) {
                        SystemBadge(system: system)
                        Text(system.displayName)
                            .font(RetroPlayFont.footnote)
                            .foregroundStyle(RetroPlayTheme.primaryText(for: colorScheme))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Spacer(minLength: 8)
                        Text(Self.formats(system))
                            .font(RetroPlayFont.caption)
                            .foregroundStyle(RetroPlayTheme.secondaryText(for: colorScheme))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    .padding(.vertical, 10)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, 14)
            .background(RetroPlayTheme.card(for: colorScheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Text("No ROMs are included. Unzip archives before importing.")
                .font(RetroPlayFont.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(RetroPlayTheme.secondaryText(for: colorScheme))
        }
        .padding(24)
        .frame(maxWidth: 440)
        .frame(maxWidth: .infinity)
    }

    static func formats(_ system: SystemID) -> String {
        switch system {
        case .gba: return ".gba"
        case .n64: return ".z64 .n64 .v64"
        case .nds: return ".nds"
        case .psp: return ".iso .cso .chd .pbp"
        case .nes: return ".nes"
        case .snes: return ".sfc .smc"
        case .genesis: return ".md .gen .bin"
        case .atari7800: return ".a78"
        case .ps1: return ".chd .pbp .cue/.bin .exe"
        }
    }
}

/// A system filter with no games in it.
struct EmptyFilterView: View {
    let tab: SystemTab
    let onImport: () -> Void
    let onShowAll: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ContentUnavailableView {
            Text("NO \(tab.title) GAMES")
                .font(RetroPlayFont.titleFace(.headline))
                .foregroundStyle(RetroPlayTheme.primaryText(for: colorScheme))
                .retroPlayTitleGlitch("NO \(tab.title) GAMES")
        } description: {
            if let system = tab.systemID {
                Text("Import \(LibraryOnboardingView.formats(system)) files to play \(system.displayName) games.")
                    .font(RetroPlayFont.subheadline)
                    .lineSpacing(2)
                    .foregroundStyle(RetroPlayTheme.secondaryText(for: colorScheme))
            }
        } actions: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    filterActions
                }
                VStack(spacing: 10) {
                    filterActions
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var filterActions: some View {
        Button("Show All", action: onShowAll)
            .font(RetroPlayFont.callout)
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .fixedSize()
        Button(action: onImport) {
            Label("Import", systemImage: "plus")
                .font(RetroPlayFont.headline)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .fixedSize()
    }
}

/// "1 game" / "3 games" for labels and VoiceOver.
func gameCountText(_ count: Int) -> String {
    count == 1 ? "1 game" : "\(count) games"
}

// MARK: - Keyboard

extension View {
    /// A downward swipe hides the keyboard, for screens with nothing to scroll
    /// (scrolling screens use `.scrollDismissesKeyboard`).
    func keyboardSwipeDownDismiss(_ dismiss: @escaping () -> Void) -> some View {
        contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 20).onEnded { value in
                    if value.translation.height > 30,
                       value.translation.height > abs(value.translation.width) {
                        dismiss()
                    }
                }
            )
    }
}

// MARK: - Scroll page geometry

/// The library's safe-area size and insets with the navigation bar at rest (large title,
/// search field hidden). Bar-only moves during scrolling don't change the window's total height,
/// so the library keeps its resting height while pulling down search, collapsing the title, or
/// returning from active search.
struct LibraryRestPage: Equatable {
    var width: CGFloat
    var height: CGFloat
    var top: CGFloat
    var bottom: CGFloat

    /// Returns this page adjusted for a search drawer that is `reveal` points open, keeping the
    /// total window height (`height + top + bottom`) invariant so orientation changes that open
    /// the search bar still record the true search-hidden resting height.
    func withoutSearchDrawer(_ reveal: CGFloat) -> Self {
        guard reveal > 0.5, top > reveal else { return self }
        return LibraryRestPage(width: width, height: height + reveal, top: top - reveal, bottom: bottom)
    }

    /// True when only the navigation bar above changed height (search showing/hiding or title
    /// collapsing) rather than the window changing size or orientation.
    func isBarOnlyChange(to new: Self) -> Bool {
        // The bar's move nudges the other edges by a point or so as it rounds.
        abs(new.width - width) < 0.5
            && abs(new.bottom - bottom) < 3
            && abs((new.height + new.top + new.bottom) - (height + top + bottom)) < 3
    }
}

/// Tracks whether the library has been scrolled or searched since it last took its window size
/// (a reference, so scrolling doesn't re-evaluate the view). Before the first scroll, a bar
/// height that holds for a moment (e.g. the subtitle arriving on launch) updates the resting
/// page; once scrolled or searched, bar moves are the pull's doing and don't overwrite the
/// resting height. Resting pages are remembered per window size and normalized against any
/// open search drawer so rotating into landscape (where UIKit can open the search bar) still
/// keeps enough scrollable height to hide the search bar cleanly.
@MainActor
final class LibraryRestPageHold {
    private(set) var pulled = false
    private var scrolling = false
    private var waiting: Task<Void, Never>?
    private var remembered: [LibraryRestPage] = []
    private var latestRaw: LibraryRestPage?

    /// Height currently added by an open search drawer below the title row; injectable for tests.
    var searchDrawerHeight: @MainActor () -> CGFloat = { 0 }
    /// Observed compact-height search drawer height (`rest.height - raw.height` while settled with
    /// the search drawer open). Reset on Dynamic Type changes.
    private(set) var compactDrawerHeight: CGFloat = 0

    func attachNavigationHost(_ navigationController: UINavigationController, viewController: UIViewController) {
        searchDrawerHeight = { [weak navigationController, weak viewController] in
            guard let navigationController, let viewController else { return 0 }
            return RetroPlayNavigationBarChrome.revealedSearchDrawerHeight(
                in: navigationController,
                item: viewController.navigationItem
            )
        }
    }

    func updatePage(
        _ current: LibraryRestPage?,
        to new: LibraryRestPage,
        isSearching: Bool = false,
        compact: Bool = false,
        immediate: Bool = false,
        apply: @escaping @MainActor (LibraryRestPage) -> Void
    ) {
        latestRaw = new
        guard !isSearching else { return }
        let normalized = new.withoutSearchDrawer(searchDrawerHeight())

        guard let old = current, old.isBarOnlyChange(to: normalized) else {
            if let saved = remembered.first(where: { $0.isBarOnlyChange(to: normalized) }) {
                recordCompactDrawerHeight(rest: saved, raw: new, compact: compact)
                apply(saved)
                markPulled()
                return
            }
            remember(normalized)
            recordCompactDrawerHeight(rest: normalized, raw: new, compact: compact)
            apply(normalized)
            pulled = false
            waiting?.cancel()
            return
        }
        if normalized != old {
            if immediate, !pulled {
                waiting?.cancel()
                remember(normalized)
                recordCompactDrawerHeight(rest: normalized, raw: new, compact: compact)
                apply(normalized)
                return
            }
            settle { [weak self] in
                guard let self else { return }
                let raw = self.latestRaw ?? new
                let settled = raw.withoutSearchDrawer(self.searchDrawerHeight())
                guard old.isBarOnlyChange(to: settled) else { return }
                self.remember(settled)
                self.recordCompactDrawerHeight(rest: settled, raw: raw, compact: compact)
                apply(settled)
            }
        } else {
            waiting?.cancel()
            recordCompactDrawerHeight(rest: old, raw: new, compact: compact)
        }
    }

    /// Recheck geometry captured during active search, before the navigation host attached,
    /// or after an orientation transition finishes laying out the navigation bar.
    func refresh(
        current: LibraryRestPage?,
        compact: Bool = false,
        immediate: Bool = false,
        apply: @escaping @MainActor (LibraryRestPage) -> Void
    ) {
        guard let raw = latestRaw else { return }
        updatePage(current, to: raw, compact: compact, immediate: immediate, apply: apply)
    }

    func phase(_ phase: ScrollPhase, current: LibraryRestPage? = nil, compact: Bool = false) {
        scrolling = phase.isScrolling
        if scrolling {
            markPulled()
        } else if phase == .idle, let current, let raw = latestRaw {
            recordCompactDrawerHeight(rest: current, raw: raw, compact: compact)
        }
    }

    func markPulled() {
        pulled = true
        waiting?.cancel()
    }

    func reset() {
        pulled = false
        scrolling = false
        waiting?.cancel()
        remembered.removeAll()
        latestRaw = nil
        compactDrawerHeight = 0
    }

    private func recordCompactDrawerHeight(
        rest: LibraryRestPage,
        raw: LibraryRestPage,
        compact: Bool
    ) {
        guard compact, !scrolling, rest.isBarOnlyChange(to: raw) else { return }
        let delta = rest.height - raw.height
        guard delta > 1, searchDrawerHeight() > 1 else { return }
        compactDrawerHeight = delta
    }

    private func remember(_ page: LibraryRestPage) {
        if let index = remembered.firstIndex(where: { $0.isBarOnlyChange(to: page) }) {
            remembered[index] = page
        } else {
            remembered.append(page)
        }
    }

    private func settle(_ take: @escaping @MainActor () -> Void) {
        guard !pulled else { return }
        waiting?.cancel()
        waiting = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, !self.pulled else { return }
            take()
        }
    }
}
