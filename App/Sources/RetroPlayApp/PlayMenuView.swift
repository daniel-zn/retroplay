// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import RetroPlayCore

/// Pause menu shown over the game (emulation is paused while it is open).
struct PlayMenuView: View {
    let title: String
    let systemName: String
    let supportsSaveState: Bool
    /// Newest first; slot 0 is the latest save.
    let saveEntries: [SaveStateStore.Entry]
    /// When the game's own in-game save (battery or PSP SAVEDATA) was last written; nil if it
    /// has none. Shown as a row the game loads by itself.
    var inGameSaveDate: Date? = nil
    let busy: Bool
    /// Quit was chosen and the exit save is running: the menu is locked and says so.
    let leaving: Bool
    let hasController: Bool
    /// The connected controller, named under Options (not over the game).
    var controllerName: String? = nil

    @Binding var haptics: Bool
    @Binding var smoothScreen: Bool
    @Binding var touchWithController: Bool
    @Binding var landscapeFill: Bool
    /// PSP only: internal resolution (`PSPRenderResolution` raw value).
    var pspResolution: Binding<Int>? = nil
    /// Owned by `PlayView` so the Reset confirmation alert pauses controller/keyboard menu input
    /// through the same `menuAcceptsControllerInput` gate as other modal sheets and alerts.
    @Binding var confirmRestart: Bool

    let onResume: () -> Void
    let onSave: () -> Void
    /// A save row loads that save; Reset deletes every save state and starts over.
    let onLoadCommand: (PlayLoadCommand) -> Void
    let onImportSave: () -> Void
    let onQuit: () -> Void

    @State private var showSaves = false
    @State private var showOptions = false
    /// The menu's content height, so the scroll view is no taller than what it holds.
    @State private var contentHeight: CGFloat = 0
    /// Section waiting to scroll into view once its rows finish laying out.
    @State private var pendingReveal: MenuItem?
    /// The controller / keyboard cursor.
    @State private var focus: MenuItem?
    @Environment(ControllerNavigator.self) private var navigator
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// Landscape on phones: tighter vertical rhythm and a wider card so top-level actions
    /// fit without scrolling even at large Dynamic Type.
    private var isCompactHeight: Bool { verticalSizeClass == .compact }

    /// Everything the controller/keyboard cursor can land on, top to bottom.
    fileprivate enum MenuItem: Hashable {
        case resume, save, quickLoad, saves, saveEntry(Int), importSave, reset
        case options, haptics, smooth, resolution, touchWithController, fill, quit
    }

    private var canQuickLoad: Bool { supportsSaveState && !busy && !saveEntries.isEmpty }

    private var menuItems: [MenuItem] {
        var items: [MenuItem] = [.resume]
        if supportsSaveState { items.append(.save) }
        if supportsSaveState && !saveEntries.isEmpty { items.append(.quickLoad) }
        items.append(.saves)
        if showSaves {
            items += saveEntries.indices.map(MenuItem.saveEntry)
            items += [.importSave, .reset]
        }
        items.append(.options)
        if showOptions {
            items += [.haptics, .smooth]
            if pspResolution != nil { items.append(.resolution) }
            if hasController { items.append(.touchWithController) }
            items.append(.fill)
        }
        if !leaving { items.append(.quit) }
        return items
    }

    var body: some View {
        // One scroll view the height of its content, never taller than the room it's given
        // (the screen inside its safe area): it scrolls only once Saves and Options open past
        // that, as iOS's own floating menus do. The controller cursor and an opened section
        // are scrolled into view.
        GlassEffectContainer {
        ScrollViewReader { proxy in
            ScrollView {
                content
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.automatic)
            .frame(maxHeight: contentHeight > 0 ? contentHeight : .infinity)
            .frame(maxWidth: isCompactHeight ? 480 : 360)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("playMenu")
            .onChange(of: focus) { _, item in
                guard let item else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(item) }
            }
            .onChange(of: contentHeight) { oldHeight, newHeight in
                guard newHeight > oldHeight, let target = pendingReveal else { return }
                pendingReveal = nil
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(target, anchor: .top) }
            }
            .onChange(of: showSaves) { _, open in
                if open {
                    pendingReveal = .saves
                } else if pendingReveal == .saves {
                    pendingReveal = nil
                }
            }
            .onChange(of: showOptions) { _, open in
                if open {
                    pendingReveal = .options
                } else if pendingReveal == .options {
                    pendingReveal = nil
                }
            }
        }
        }
        // Past AX1 the menu no longer fits a phone-width card even stacked.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .environment(\.colorScheme, .dark)
        .onAppear {
            if navigator.isConnected { focus = .resume }
        }
        .onChange(of: navigator.isConnected) { _, connected in
            if connected {
                if focus == nil { focus = .resume }
            } else {
                focus = nil
            }
        }
        .onChange(of: menuItems) { _, items in
            guard let current = focus, !items.contains(current) else { return }
            switch current {
            case .quickLoad:
                focus = items.contains(.save) ? .save : items.first
            case .saveEntry, .importSave, .reset:
                focus = items.contains(.saves) ? .saves : items.first
            case .haptics, .smooth, .resolution, .touchWithController, .fill:
                focus = items.contains(.options) ? .options : items.first
            default:
                focus = items.first
            }
        }
        .onChange(of: navigator.event) { _, event in
            guard let event, event.context == .pauseMenu else { return }
            handle(event.command)
        }
        .alert("Reset Game?", isPresented: $confirmRestart) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) { onLoadCommand(.restartFromScratch) }
        } message: {
            Text("Every save state for this game is deleted and it starts over. In-game saves are kept.")
        }
    }

    /// Height/width of the circular quick actions (Save State, Quick Load, AirPlay).
    private var quickActionSize: CGFloat { isCompactHeight ? 44 : 52 }
    /// Minimum label height inside `.buttonStyle(.glass)` tiles so they match the row rhythm.
    private var tileLabelMinHeight: CGFloat { isCompactHeight ? 26 : 32 }

    private var content: some View {
        VStack(spacing: isCompactHeight ? 8 : 12) {
            VStack(spacing: isCompactHeight ? 2 : 4) {
                Text(title)
                    .font(RetroPlayFont.titleFace(.title3))
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .retroPlayTitleGlitch(title)
                Text(systemName)
                    .font(RetroPlayFont.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .padding(.bottom, isCompactHeight ? 0 : 4)

            Button(action: onResume) {
                Label("Resume", systemImage: "play.fill")
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(isCompactHeight ? .regular : .large)
            .menuFocus(.resume, current: focus, in: Capsule())

            // Quick actions: matching circular glass controls with short visual captions
            // (captions are hidden from VoiceOver since each button carries its own label).
            HStack(spacing: isCompactHeight ? 12 : 8) {
                QuickActionButton(
                    symbol: "square.and.arrow.down",
                    title: "Save State",
                    hint: "Saves your current progress",
                    enabled: supportsSaveState && !busy,
                    isCompactHeight: isCompactHeight,
                    size: quickActionSize,
                    focusItem: .save,
                    currentFocus: focus,
                    action: onSave
                )

                QuickActionButton(
                    symbol: "clock.arrow.circlepath",
                    title: "Quick Load",
                    hint: "Loads the latest save state",
                    enabled: canQuickLoad,
                    isCompactHeight: isCompactHeight,
                    size: quickActionSize,
                    focusItem: .quickLoad,
                    currentFocus: focus,
                    action: { onLoadCommand(.quickLoad) }
                )

                VStack(spacing: 4) {
                    AirPlayRoutePicker()
                        .frame(width: quickActionSize, height: quickActionSize)
                        .glassEffect(.regular.interactive(), in: Circle())
                        .accessibilityLabel("AirPlay display")
                    Text("AirPlay")
                        .font(RetroPlayFont.caption)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: isCompactHeight ? 112 : .infinity)
            }
            .padding(.vertical, isCompactHeight ? 0 : 2)

            savesGroup

            DisclosureGroup(isExpanded: $showOptions) {
                VStack(spacing: 10) {
                    if hasController {
                        Label(controllerName ?? "Controller connected", systemImage: "gamecontroller.fill")
                            .font(RetroPlayFont.subheadline)
                            .foregroundStyle(.white.opacity(0.7))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Toggle("Haptics", isOn: $haptics)
                        .menuFocus(.haptics, current: focus, cornerRadius: 10)
                    Toggle("Smooth Screen", isOn: $smoothScreen)
                        .menuFocus(.smooth, current: focus, cornerRadius: 10)
                    if let pspResolution {
                        resolutionPicker(pspResolution)
                            .menuFocus(.resolution, current: focus, cornerRadius: 10)
                    }
                    if hasController {
                        Toggle("Touch Controls with Controller", isOn: $touchWithController)
                            .menuFocus(.touchWithController, current: focus, cornerRadius: 10)
                    }
                    Toggle("Fill Screen in Landscape", isOn: $landscapeFill)
                        .menuFocus(.fill, current: focus, cornerRadius: 10)
                }
                .padding(.top, 8)
                .padding(.horizontal, 4)
                .padding(.bottom, 6)
            } label: {
                Label("Options", systemImage: "slider.horizontal.3")
                    .foregroundStyle(.white)
            }
            .disclosureGroupStyle(MenuDisclosureGroupStyle(focused: focus == .options, focusID: .options))
            .font(RetroPlayFont.headline)

            if leaving {
                HStack(spacing: 8) {
                    ProgressView()
                        .tint(.white)
                    Text("Saving…")
                        .font(RetroPlayFont.headline)
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: isCompactHeight ? 40 : 46)
                .accessibilityElement(children: .combine)
            } else {
                Button(role: .destructive, action: onQuit) {
                    Label("Quit Game", systemImage: "xmark")
                        .font(RetroPlayFont.headline)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, minHeight: tileLabelMinHeight)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .tint(.red)
                .disabled(busy)
                .menuFocus(.quit, current: focus)
            }
        }
        .disabled(leaving)
        .padding(.horizontal, isCompactHeight ? 18 : 20)
        .padding(.vertical, isCompactHeight ? 12 : 20)
    }
}

extension View {
    fileprivate func menuFocus(
        _ item: PlayMenuView.MenuItem,
        current: PlayMenuView.MenuItem?,
        cornerRadius: CGFloat = 14
    ) -> some View {
        controllerFocusRing(current == item, cornerRadius: cornerRadius).id(item)
    }

    fileprivate func menuFocus<S: InsettableShape>(
        _ item: PlayMenuView.MenuItem,
        current: PlayMenuView.MenuItem?,
        in shape: S
    ) -> some View {
        controllerFocusRing(current == item, in: shape).id(item)
    }
}

extension PlayMenuView {
    /// Up / down move the cursor, left / right move across side-by-side actions or step PSP
    /// resolution, A / Return / Space activates, B resumes the game.
    private func handle(_ command: ControllerNavCommand) {
        guard !leaving else { return }
        let items = menuItems
        guard let current = focus, let index = items.firstIndex(of: current) else {
            if command == .back { onResume() } else { focus = items.first }
            return
        }
        switch command {
        case .up: focus = items[max(0, index - 1)]
        case .down: focus = items[min(items.count - 1, index + 1)]
        case .left:
            if current == .reset, items.contains(.importSave) {
                focus = .importSave
            } else if current == .quickLoad, items.contains(.save) {
                focus = .save
            } else if current == .resolution {
                stepResolution(-1)
            }
        case .right:
            if current == .importSave, items.contains(.reset) {
                focus = .reset
            } else if current == .save, items.contains(.quickLoad) {
                focus = .quickLoad
            } else if current == .resolution {
                stepResolution(1)
            }
        case .confirm: activate(current)
        case .back: onResume()
        case .previousPage, .nextPage: break
        }
    }

    private func stepResolution(_ delta: Int) {
        guard let pspResolution else { return }
        let all = PSPRenderResolution.allCases
        let index = all.firstIndex { $0.rawValue == pspResolution.wrappedValue } ?? 0
        let next = min(max(index + delta, 0), all.count - 1)
        pspResolution.wrappedValue = all[next].rawValue
    }

    private func activate(_ item: MenuItem) {
        guard !leaving else { return }
        withAnimation(.easeOut(duration: 0.15)) {
            switch item {
            case .resume: onResume()
            case .save: if supportsSaveState && !busy { onSave() }
            case .quickLoad: if canQuickLoad { onLoadCommand(.quickLoad) }
            case .saves: showSaves.toggle()
            case .saveEntry(let index):
                if supportsSaveState, !busy, saveEntries.indices.contains(index) {
                    onLoadCommand(.loadEntry(saveEntries[index]))
                }
            case .reset: if !busy { confirmRestart = true }
            case .importSave: if !busy { onImportSave() }
            case .options: showOptions.toggle()
            case .haptics: haptics.toggle()
            case .smooth: smoothScreen.toggle()
            case .resolution:
                if let pspResolution {
                    let all = PSPRenderResolution.allCases
                    let index = all.firstIndex { $0.rawValue == pspResolution.wrappedValue } ?? 0
                    pspResolution.wrappedValue = all[(index + 1) % all.count].rawValue
                }
            case .touchWithController: touchWithController.toggle()
            case .fill: landscapeFill.toggle()
            case .quit: onQuit()
            }
        }
    }

    /// PSP internal resolution: Auto matches the screen; the others are fixed multiples.
    private func resolutionPicker(_ selection: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Resolution")
                .font(RetroPlayFont.subheadline)
                .foregroundStyle(.white.opacity(0.6))
                .accessibilityHidden(true)
            Picker("Resolution", selection: selection) {
                ForEach(PSPRenderResolution.allCases) { option in
                    Text(option.title)
                        .accessibilityLabel(option.accessibilityTitle)
                        .tag(option.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    /// Saves dropdown: the game's in-game save, every save state (newest first), battery-save
    /// import, and destructive Reset last.
    private var savesGroup: some View {
        DisclosureGroup(isExpanded: $showSaves) {
            VStack(spacing: 8) {
                if let inGameSaveDate {
                    SaveMenuRow(
                        symbol: "memorychip",
                        title: PlaySavesMenuContent.inGameTitle,
                        date: inGameSaveDate == .distantPast ? nil : inGameSaveDate,
                        subtitle: inGameSaveDate == .distantPast ? "Loaded automatically" : nil,
                        showChevron: false
                    )
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .accessibilityHint("Loaded automatically by the game")
                    .accessibilityIdentifier("pauseMenu.inGameSave")
                }
                if saveEntries.isEmpty, inGameSaveDate == nil {
                    Text(PlaySavesMenuContent.emptyTitle)
                        .font(RetroPlayFont.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(maxWidth: .infinity, minHeight: 36)
                } else {
                    ForEach(Array(saveEntries.enumerated()), id: \.element.id) { index, entry in
                        Button {
                            onLoadCommand(.loadEntry(entry))
                        } label: {
                            SaveMenuRow(
                                symbol: entry.slot == 0 ? "clock.fill" : "clock.arrow.circlepath",
                                title: PlaySavesMenuContent.name(for: entry),
                                date: entry.modifiedAt,
                                showChevron: true
                            )
                            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                            .accessibilityHint("Loads this save")
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.roundedRectangle(radius: 12))
                        .tint(.white)
                        .disabled(!supportsSaveState || busy)
                        .menuFocus(.saveEntry(index), current: focus, cornerRadius: 12)
                    }
                }

                HStack(spacing: 10) {
                    Button(action: onImportSave) {
                        Label("Import", systemImage: "square.and.arrow.down.on.square")
                            .font(RetroPlayFont.headline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .frame(maxWidth: .infinity, minHeight: tileLabelMinHeight)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.roundedRectangle(radius: 14))
                    .tint(.white)
                    .disabled(busy)
                    .accessibilityLabel(PlaySavesMenuContent.importTitle)
                    .menuFocus(.importSave, current: focus)
                    Button(role: .destructive) {
                        confirmRestart = true
                    } label: {
                        Label(PlaySavesMenuContent.resetTitle, systemImage: "arrow.counterclockwise")
                            .font(RetroPlayFont.headline)
                            .foregroundStyle(.red)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .frame(maxWidth: .infinity, minHeight: tileLabelMinHeight)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.roundedRectangle(radius: 14))
                    .tint(.red)
                    .disabled(busy)
                    .accessibilityHint("Deletes all save states and starts the game over")
                    .menuFocus(.reset, current: focus)
                }
            }
            .padding(.top, 8)
            .padding(.horizontal, 4)
            .padding(.bottom, 6)
        } label: {
            Label(PlaySavesMenuContent.title, systemImage: "tray.full")
                .foregroundStyle(.white)
        }
        .disclosureGroupStyle(MenuDisclosureGroupStyle(focused: focus == .saves, focusID: .saves))
        .font(RetroPlayFont.headline)
    }
}

/// Circular glass quick action with a short visual caption (hidden from VoiceOver since the
/// control carries its own label and hint). Glass adds 7 pt padding on each side of the circle,
/// so the inner icon box is `size - 14`.
private struct QuickActionButton: View {
    let symbol: String
    let title: String
    let hint: String
    let enabled: Bool
    let isCompactHeight: Bool
    let size: CGFloat
    let focusItem: PlayMenuView.MenuItem
    let currentFocus: PlayMenuView.MenuItem?
    let action: () -> Void

    var body: some View {
        VStack(spacing: 4) {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: isCompactHeight ? 17 : 19, weight: .semibold))
                    .frame(width: size - 14, height: size - 14)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .tint(.white)
            .accessibilityLabel(title)
            .accessibilityHint(hint)
            .disabled(!enabled)
            .menuFocus(focusItem, current: currentFocus, in: Circle())
            Text(title)
                .font(RetroPlayFont.caption)
                .foregroundStyle(.white.opacity(enabled ? 0.75 : 0.35))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: isCompactHeight ? 112 : .infinity)
    }
}

/// Full-row disclosure header so the controller/keyboard focus ring spans the whole row
/// (label + chevron), matching `Resume` and `Quit Game`.
private struct MenuDisclosureGroupStyle: DisclosureGroupStyle {
    let focused: Bool
    let focusID: PlayMenuView.MenuItem
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? .none : .easeOut(duration: 0.2)) {
                    configuration.isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    configuration.label
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
            .controllerFocusRing(focused, cornerRadius: 10)
            .id(focusID)

            if configuration.isExpanded {
                configuration.content
            }
        }
    }
}

/// A save row (the game's own battery/SAVEDATA save or one of its save states).
private struct SaveMenuRow: View {
    let symbol: String
    let title: String
    let date: Date?
    var subtitle: String? = nil
    let showChevron: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(RetroPlayFont.callout)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if let date {
                    Text(date, format: .dateTime.month(.abbreviated).day().hour().minute())
                        .font(RetroPlayFont.caption)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                } else if let subtitle {
                    Text(subtitle)
                        .font(RetroPlayFont.caption)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            Spacer(minLength: 0)
            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

