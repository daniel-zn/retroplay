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
    /// False while a sheet or alert (Files picker, Replace Save?) is presented above the menu.
    var acceptsExternalInput: Bool = true
    let hasController: Bool
    /// The connected controller, named under Options (not over the game).
    var controllerName: String? = nil

    @Binding var haptics: Bool
    @Binding var smoothScreen: Bool
    @Binding var touchWithController: Bool
    @Binding var landscapeFill: Bool
    /// PSP only: internal resolution (`PSPRenderResolution` raw value).
    var pspResolution: Binding<Int>? = nil

    let onResume: () -> Void
    let onSave: () -> Void
    /// A save row loads that save; Reset deletes every save state and starts over.
    let onLoadCommand: (PlayLoadCommand) -> Void
    let onImportSave: () -> Void
    let onQuit: () -> Void

    @State private var confirmRestart = false
    @State private var showSaves = false
    @State private var showOptions = false
    /// The menu's content height, so the scroll view is no taller than what it holds.
    @State private var contentHeight: CGFloat = 0
    /// Section waiting to scroll into view once its rows finish laying out.
    @State private var pendingReveal: MenuItem?
    /// The controller / keyboard cursor.
    @State private var focus: MenuItem?
    /// Tracks whether keyboard navigation activated the cursor (so controller disconnect keeps it).
    @State private var usedKeyboard = false
    @Environment(ControllerNavigator.self) private var navigator
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// Landscape on phones: tighter vertical rhythm and a wider card so top-level actions
    /// fit without scrolling even at large Dynamic Type.
    private var isCompactHeight: Bool { verticalSizeClass == .compact }

    /// Everything the controller/keyboard cursor can land on, top to bottom.
    fileprivate enum MenuItem: Hashable {
        case resume, save, saves, saveEntry(Int), importSave, reset
        case options, haptics, smooth, resolution, touchWithController, fill, quit
    }

    private var menuItems: [MenuItem] {
        var items: [MenuItem] = [.resume]
        if supportsSaveState { items.append(.save) }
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
        .background { keyboardShortcuts }
        .onAppear {
            if navigator.isConnected { focus = .resume }
        }
        .onChange(of: navigator.isConnected) { _, connected in
            if connected {
                if focus == nil { focus = .resume }
            } else if !usedKeyboard {
                focus = nil
            }
        }
        .onChange(of: menuItems) { _, items in
            guard let current = focus, !items.contains(current) else { return }
            switch current {
            case .saveEntry, .importSave, .reset:
                focus = items.contains(.saves) ? .saves : items.first
            case .haptics, .smooth, .resolution, .touchWithController, .fill:
                focus = items.contains(.options) ? .options : items.first
            default:
                focus = items.first
            }
        }
        .onChange(of: navigator.event) { _, event in
            guard let event, event.context == .pauseMenu, !confirmRestart else { return }
            handle(event.command)
        }
        .alert("Reset Game?", isPresented: $confirmRestart) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) { onLoadCommand(.restartFromScratch) }
        } message: {
            Text("Every save state for this game is deleted and it starts over. In-game saves are kept.")
        }
    }

    /// Height/width of the circular quick actions (Save State, AirPlay).
    private var quickActionSize: CGFloat { isCompactHeight ? 44 : 52 }
    /// Inner icon box inside `.buttonStyle(.glass).buttonBorderShape(.circle)` so its outer
    /// circle matches `quickActionSize` (glass adds 7 pt padding on each side).
    private var quickActionIconFrame: CGFloat { quickActionSize - 14 }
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
            HStack(spacing: 12) {
                VStack(spacing: 4) {
                    Button(action: onSave) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: isCompactHeight ? 17 : 19, weight: .semibold))
                            .frame(width: quickActionIconFrame, height: quickActionIconFrame)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .tint(.white)
                    .accessibilityLabel("Save State")
                    .accessibilityHint("Saves your current progress")
                    .disabled(!supportsSaveState || busy)
                    .menuFocus(.save, current: focus, in: Circle())
                    Text("Save State")
                        .font(RetroPlayFont.caption)
                        .foregroundStyle(.white.opacity(supportsSaveState && !busy ? 0.75 : 0.35))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .accessibilityHidden(true)
                }
                .frame(width: isCompactHeight ? 96 : 104)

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
                .frame(width: isCompactHeight ? 96 : 104)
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
                        .menuFocus(.haptics, current: focus, cornerRadius: 6)
                    Toggle("Smooth Screen", isOn: $smoothScreen)
                        .menuFocus(.smooth, current: focus, cornerRadius: 6)
                    if let pspResolution {
                        resolutionPicker(pspResolution)
                            .menuFocus(.resolution, current: focus, cornerRadius: 6)
                    }
                    if hasController {
                        Toggle("Touch Controls with Controller", isOn: $touchWithController)
                            .menuFocus(.touchWithController, current: focus, cornerRadius: 6)
                    }
                    Toggle("Fill Screen in Landscape", isOn: $landscapeFill)
                        .menuFocus(.fill, current: focus, cornerRadius: 6)
                }
                .padding(.top, 8)
                // Inside the group: it clips its rows to its own bounds, and both UISwitch and the
                // 5 pt controller/keyboard focus ring draw past the row frame.
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
            } label: {
                Label("Options", systemImage: "slider.horizontal.3")
                    .foregroundStyle(.white)
                    .menuFocus(.options, current: focus, cornerRadius: 6)
            }
            .font(RetroPlayFont.headline)
            .padding(.horizontal, 4)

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
    /// Hardware keyboard navigation: arrows move focus (and adjust PSP resolution / switch
    /// between Import and Reset), Return or Space activates. Escape is handled by
    /// `GameControllerInput`.
    private func handleKeyboard(_ command: ControllerNavCommand) {
        guard acceptsExternalInput, !leaving, !confirmRestart else { return }
        usedKeyboard = true
        if command == .confirm, focus == nil {
            activate(.resume)
            return
        }
        handle(command)
    }

    /// Up / down move the cursor, left / right move across side-by-side actions or step PSP
    /// resolution, A does what a tap would, B resumes the game.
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
            } else if current == .resolution {
                stepResolution(-1)
            }
        case .right:
            if current == .importSave, items.contains(.reset) {
                focus = .reset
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
            // DisclosureGroup clips its expanded content to its own bounds; leave room for the
            // 5 pt controller/keyboard focus ring on all edges.
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
        } label: {
            Label(PlaySavesMenuContent.title, systemImage: "tray.full")
                .foregroundStyle(.white)
                .menuFocus(.saves, current: focus, cornerRadius: 6)
        }
        .font(RetroPlayFont.headline)
        .padding(.horizontal, 4)
    }

    /// Native SwiftUI keyboard shortcuts for moving focus and activating items in the pause
    /// menu. Escape is owned by `GameControllerInput` so it toggles the menu once without
    /// racing. Kept mounted for the lifetime of the menu so modal dismissals never drop
    /// shortcut registration; `handleKeyboard` ignores input while a sheet/alert is active.
    private var keyboardShortcuts: some View {
        Group {
            Button("") { handleKeyboard(.up) }
                .keyboardShortcut(.upArrow, modifiers: [])
            Button("") { handleKeyboard(.down) }
                .keyboardShortcut(.downArrow, modifiers: [])
            Button("") { handleKeyboard(.left) }
                .keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { handleKeyboard(.right) }
                .keyboardShortcut(.rightArrow, modifiers: [])
            Button("") { handleKeyboard(.confirm) }
                .keyboardShortcut(.return, modifiers: [])
            Button("") { handleKeyboard(.confirm) }
                .keyboardShortcut(.space, modifiers: [])
        }
        .buttonStyle(.plain)
        .labelsHidden()
        .frame(width: 1, height: 1)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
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

