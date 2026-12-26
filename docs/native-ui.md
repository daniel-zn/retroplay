# Native UI Survey

Survey of RetroPlay's SwiftUI and UIKit surfaces across the iOS 26 app (`App/Sources/RetroPlayApp/`). Each custom or hand-styled piece is listed with its native replacement, whether swapping changes the intended look, and the decision taken (**Swap** vs **Keep**).

## Summary of Swaps

| Piece | File | Native Replacement | Look Impact | Decision |
|---|---|---|---|---|
| `RetroPlayPrimaryButtonStyle` | `Theme/RetroPlayTheme.swift` | `.buttonStyle(.glassProminent)` + `.controlSize(.large)` + `.buttonBorderShape(.capsule)` | Kept (matches `PlayMenuView` Resume and `PlayView` Back to Library) | **Swap** (delete custom style) |
| `EmptyFilterView` | `Library/LibraryHomeComponents.swift` | `ContentUnavailableView` with `actions:` | Kept (uses system empty-state layout and accessibility with app's glitching title) | **Swap** |
| `MenuIconButton` | `PlayMenuView.swift` | Native `Button` with `.buttonStyle(.glass)` + `.buttonBorderShape(.circle)` | Kept (interactive Liquid Glass circle beside AirPlay) | **Swap** (delete `MenuIconButton`) |
| `MenuTileButtonStyle` | `PlayMenuView.swift` | Native `Button` (with `role: .destructive` on Quit / Reset) + `.buttonStyle(.glass)` + `.buttonBorderShape(.roundedRectangle(radius: 14))` | Kept / improved (native interactive glass + automatic disabled dimming + destructive role) | **Swap** (delete `MenuTileButtonStyle`) |
| `SaveRowButtonStyle` | `PlayMenuView.swift` | Native `Button` with `.buttonStyle(.glass)` + `.buttonBorderShape(.roundedRectangle(radius: 12))` | Kept / improved (native interactive glass + automatic disabled dimming) | **Swap** (delete `SaveRowButtonStyle` and `View.menuGlass`) |
| `SettingsIconLabel` | `SettingsView.swift` | Native `Label { Text(...) } icon: { ... }` (instead of `HStack`) | Kept / improved (native `List` separator alignment, spacing, and VoiceOver handling) | **Swap** |
| `SaveImportSheet` list & footer chrome | `Library/SaveImportSheet.swift` | Native inset-grouped `List` (drop redundant `systemGroupedBackground` / `secondarySystemGroupedBackground` overrides), `.safeAreaBar(edge: .bottom)`, `.buttonStyle(.glassProminent)` / `.buttonStyle(.glass)`, and `.scrollEdgeEffectStyle(.soft, for: .bottom)` | Kept / improved (native sheet grouped cards and soft bottom blur behind floating glass buttons) | **Swap** |
| `RetroPlayTheme.card` light mode | `Theme/RetroPlayTheme.swift` | `.secondarySystemGroupedBackground` (replacing `.secondarySystemBackground`, which matched `.systemGroupedBackground` in light mode) | Improved (restores native grouped card separation in light-mode Settings, Legal, Licenses, Kept Saves, and Onboarding; dark mode unchanged) | **Swap** |
| `PlayView` status & toast overlays | `PlayView.swift` | `.glassEffect(.regular, in: ...)` (replacing `.ultraThinMaterial`), `ContentUnavailableView` for `.failed` and `castingRemoteNote`, and `Button("Cancel", systemImage: "xmark", role: .cancel)` with `.buttonBorderShape(.circle)` | Improved (consistent iOS 26 Liquid Glass and native unavailable-state semantics) | **Swap** |
| `LibraryOnboardingView` primary CTA & rows | `Library/LibraryHomeComponents.swift` | `.buttonStyle(.glassProminent)` + `.controlSize(.large)` + `.buttonBorderShape(.capsule)`, combined accessibility elements on system rows | Kept | **Swap** |

---

## Area-by-Area Audit

### 1. Library, Cover Flow Chrome, Tabs and System Picker

- **Library navigation (`AppEntry.swift`)**
  - Uses native `NavigationStack`, `.fullScreenCover(item:)`, `.fileImporter`, `.sheet`, `.alert`, and `.scrollEdgeEffectStyle(.soft, for: .top)`. Pull-down / Command-F search (`PullToSearch.swift`) overlays the library in place via a `ZStack` cross-fade so the library bar and scroll state stay untouched and alerts, sheets, and `PlayView` always sit above search. Already native.
- **System picker & sorting (`LibraryFilterMenu`, `Library/LibraryHomeComponents.swift`)**
  - Uses native `Menu` inside `ToolbarItemGroup(placement: .topBarTrailing)` with `Section`, `Picker(.menu)` for sort order, and `Toggle` rows for system tabs with two-line subtitle game counts. Already native.
- **Cover Flow 3D shelf and retail boxes (`Library/RetailPackageViews.swift`, `Library/LibraryCoverFlowView.swift`, `Library/GameTileView.swift`)**
  - **Native scrolling**: horizontal `ScrollView` with `.scrollTargetLayout()`, `.scrollTargetBehavior(.viewAligned(limitBehavior: .never))` (the default limit cuts flicks short in compact widths), `.contentMargins`, `.scrollPosition`, and `.onScrollGeometryChange` / `.onScrollPhaseChange`.
  - **Keep custom**: SwiftUI hinged 3D box transforms (`rotation3DEffect` via `visualEffect`), retail package geometry, and generated fallback cover artwork (`GameArtworkView`) *are* RetroPlay's signature Cover Flow look.
- **Library grid (`Library/LibraryGridView.swift`, `Library/GameTileView.swift`)**
  - Uses native `ScrollView`, `LazyVGrid`, `.scrollPosition`, `.contextMenu`, `Menu`/`Button` with `role: .destructive`.
  - **`RetroPlayPressStyle` (`Theme/RetroPlayTheme.swift`)** — **Keep custom**: subtle 0.96 spring press feedback on cover art tiles/cards has no direct SwiftUI button style equivalent without altering border/tint chrome.
  - **`SystemBadge` (`Library/GameTileView.swift`)** — **Keep custom**: tinted uppercase system pill (`Text` + `.background(..., in: Capsule())`) is a lightweight brand badge with no native system replacement.
  - **`SectionHeading` (`Library/LibraryHomeComponents.swift`)** — **Keep custom**: displays the italic glitching section title with trailing sort text above `LazyVGrid` (which is not a `List` `Section`).
- **Empty states (`LibraryOnboardingView`, `EmptyFilterView`, `Library/LibraryHomeComponents.swift`)**
  - **`EmptyFilterView`** — **Swap** from hand-built `VStack` to native `ContentUnavailableView` (keeping the italic glitching heading and side-by-side `.buttonStyle(.glass)` / `.buttonStyle(.glassProminent)` buttons).
  - **`LibraryOnboardingView`** — **Swap** primary "Import Games" button from `RetroPlayPrimaryButtonStyle` to native `.buttonStyle(.glassProminent)` + `.controlSize(.large)` + `.buttonBorderShape(.capsule)`, and combine each system row's accessibility children. **Keep** the 9-system format reference card layout (richer than a plain `ContentUnavailableView`).

### 2. Toolbars and Menus

- **Library top bar (`AppEntry.swift`, `Library/LibraryHomeComponents.swift`)**
  - Uses one native `ToolbarItemGroup(placement: .topBarTrailing)` containing `LibraryImportsButton` (when copying), `LibraryImportMenu` (`Menu`), `LibraryFilterMenu` (`Menu`), and `LibraryTopBarButton` (`Button`). Already native.
  - **`LibraryTopBarIcon`** — **Keep**: explicitly sets `.font(.body)` (because the app root sets `.environment(\.font, RetroPlayFont.body)`) and `.foregroundStyle(RetroPlayTheme.accent)` (because iOS 26 scrolled bars otherwise recolour plain tinted items white).
  - **Import progress popover (`LibraryImportsButton` / `LibraryImportList`)** — Uses native `.popover` + `.presentationCompactAdaptation(.popover)`, `.symbolEffect(.variableColor.iterative)`, native linear `ProgressView(value:)`, and native `Button("Cancel", systemImage: "xmark.circle.fill", role: .cancel)`. Already native.
  - **Save-scan bottom status (`AppEntry.swift`, `LibraryImportStatus`)** — Uses native `ToolbarItem(placement: .status)` (with `ProgressView().controlSize(.small)`) and `ToolbarItem(placement: .bottomBar)` (with `Button("Stop", systemImage: "xmark", role: .cancel)`). Already native.
- **Navigation bar title chrome (`Theme/NavigationBarTitleChrome.swift`)**
  - **`RetroPlayNavigationBarChrome` / `NavigationBarTitleChrome` (`UIViewControllerRepresentable`)** — **Keep custom**: SwiftUI has no modifier for custom `UIFont` + kerning on navigation bar titles/subtitles or per-item `UINavigationBarAppearance` transparent configuration (guarded by `NavigationBarBackgroundUITests` and `LargeTitleUITests`).
  - **`RetroPlayLargeTitle` (`ToolbarItem(placement: .largeTitle)`)** — **Keep custom**: renders the signature italic glitching large title (`TitleGlitchText`), automatically falling back to plain `.navigationTitle` when VoiceOver or Reduce Motion is enabled.

### 3. Sheets and Settings

- **Sheet presentations (`AppEntry.swift`)**
  - Uses native `.sheet`, `.presentationDragIndicator(.visible)`, `.interactiveDismissDisabled`, and `.fileImporter`. Already native.
- **Settings (`SettingsView.swift`), Waiting Saves (`KeptSavesView.swift`), Open Source Licenses (`OpenSourceLicensesView.swift`)**
  - Already use native `NavigationStack`, `List`, `Section`, `Toggle`, `Picker(.segmented)`, `LabeledContent`, `NavigationLink`, `Link`, `DisclosureGroup`, `EditButton`, `.onDelete`, `.textSelection(.enabled)`, and `RetroPlayUnavailableView` (`ContentUnavailableView`).
  - **`SettingsIconLabel` (`SettingsView.swift`)** — **Swap** its internal `HStack(spacing: 12)` to native `Label { Text(...) } icon: { Image(...) }` so `List` aligns row separators to the label text edge, uses native icon-to-text spacing, and handles VoiceOver automatically across `SettingsView`, `OpenSourceLicensesView`, and `ComponentLicenseView`.
  - **True-black canvas & card colours (`.scrollContentBackground(.hidden)` + `.background(RetroPlayTheme.canvas)` + `.listRowBackground(RetroPlayTheme.card)`)** — **Keep** in `SettingsView`, `KeptSavesView`, `OpenSourceLicensesView`, `ComponentLicenseView`, and `recentSearchesList`: RetroPlay's dark theme intentionally uses true black (`#000000`) canvas even inside sheets (where iOS's elevated sheet grouped background defaults to dark grey), and `NavigationBarBackgroundUITests` verifies the canvas runs seamlessly under the transparent navigation bar.
  - **`RetroPlaySectionHeader` (`Theme/RetroPlayTypographyComponents.swift`)** — **Keep**: applies `RetroPlayFont.footnote` and `RetroPlayTheme.secondaryText` consistently across Settings, Licenses, and Save Import sections.

### 4. Save Import, Pause Menu and Alerts

- **Save import sheet (`Library/SaveImportSheet.swift`)**
  - **Swap**:
    1. Remove redundant `.scrollContentBackground(.hidden)`, `groupedBackground` (`Color(uiColor: .systemGroupedBackground)`), and `rowBackground` (`Color(uiColor: .secondarySystemGroupedBackground)`) overrides — these duplicated native inset-grouped `List` styling.
    2. Replace `RetroPlayPrimaryButtonStyle()` with native `.buttonStyle(.glassProminent)` + `.controlSize(.large)` + `.buttonBorderShape(.capsule)`.
    3. Style the secondary "Only Add N New Saves" button with native `.buttonStyle(.glass)` + `.controlSize(.large)` + `.buttonBorderShape(.capsule)`.
    4. Replace `.safeAreaInset(edge: .bottom)` and the opaque footer backing with native `.safeAreaBar(edge: .bottom)` + `.scrollEdgeEffectStyle(.soft, for: .bottom)` so scrolled rows blur cleanly behind the floating Liquid Glass action buttons.
- **Pause menu (`PlayMenuView.swift`)**
  - **Swap**:
    1. Replace `MenuIconButton` with native `Button` + `.buttonStyle(.glass)` + `.buttonBorderShape(.circle)` (deleting `MenuIconButton` and its unused `active`/`activeColor`/`tint` properties).
    2. Replace `MenuTileButtonStyle` with native `Button` (`role: .destructive` for Quit Game and Reset) + `.buttonStyle(.glass)` + `.buttonBorderShape(.roundedRectangle(radius: 14))`.
    3. Replace `SaveRowButtonStyle` with native `Button` + `.buttonStyle(.glass)` + `.buttonBorderShape(.roundedRectangle(radius: 12))`.
    4. Delete `View.menuGlass(_:tint:)`; apply `.glassEffect(.regular.interactive(), in: Circle())` directly to `AirPlayRoutePicker` (a `UIViewRepresentable` wrapping `AVRoutePickerView`, which is not a SwiftUI `Button`).
  - **Keep custom**:
    - The floating glass pause card overlay (`GlassEffectContainer` + `ScrollView` + `.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28))` over dimmed gameplay) *is* RetroPlay's intended look — a `.sheet` would hide the paused game in portrait/landscape and break `PauseMenuFitUITests` and controller menu focus.
    - `SaveMenuRow` (`HStack` inside `ScrollView`, since the floating card is not a `List`).
    - Already uses native `DisclosureGroup`, `Toggle`, `Picker(.segmented)`, `.buttonStyle(.glassProminent)` (Resume), `.alert`, and `AVRoutePickerView` (`CastingSupport.swift`).
- **Alerts (`AppEntry.swift`, `KeptSavesView.swift`, `PlayMenuView.swift`, `PlayView.swift`)**
  - All alerts already use native SwiftUI `.alert` with `role: .cancel` and `role: .destructive` buttons.

### 5. Buttons, Lists and Search

- **Buttons**:
  - **`RetroPlayPrimaryButtonStyle`** — **Swap** to native `.buttonStyle(.glassProminent)` + `.controlSize(.large)` + `.buttonBorderShape(.capsule)` across `LibraryOnboardingView`, `EmptyFilterView`, and `SaveImportSheet`, and delete `RetroPlayPrimaryButtonStyle`.
  - **`MenuIconButton`, `MenuTileButtonStyle`, `SaveRowButtonStyle`** — **Swap** to native `.buttonStyle(.glass)` + `.buttonBorderShape(...)` in `PlayMenuView`, and delete all three.
  - **`PlayView` loading cancel button** — **Swap** to `Button("Cancel", systemImage: "xmark", role: .cancel)` with `.labelStyle(.iconOnly)`, `.buttonStyle(.glass)`, and `.buttonBorderShape(.circle)`.
- **Lists**:
  - `SettingsView`, `KeptSavesView`, `OpenSourceLicensesView`, `ComponentLicenseView`, `SaveImportSheet`, and `recentSearchesList` all use native `List`.
- **Search (`AppEntry.swift`, `Library/PullToSearch.swift`, `Library/LibrarySearchCommand.swift`, `Library/LibraryHomeComponents.swift`)**:
  - No Search button at rest: `PullToSearchModifier` triggers from a top overscroll in Grid (and a direction-locked downward `UIPanGestureRecognizer` via `UIGestureRecognizerRepresentable` in Cover Flow, whose outer vertical `ScrollView` stays disabled so upward drags cannot collapse the large title), with one haptic at the trigger, a `"Search Library"` accessibility action, and Command-F.
  - The search overlay cross-fades in place with a Liquid Glass `TextField` capsule (`.accessibilityAddTraits(.isSearchField)`, `@FocusState`, `.onSubmit`, clear button), native circular `.buttonStyle(.glass)` close button, `.scrollDismissesKeyboard(.interactively)`, `RetroPlayUnavailableView` (`ContentUnavailableView`), and native `List` + `.onDelete` for recent searches (`PullToSearchUITests`, `LibrarySearchUITests`).
  - Alerts, sheets, and `PlayView` are attached above the `ZStack` so missing-game/delete alerts and modals stay in front of search without dismissing it.
  - **Keep custom**:
    - `PullToSearchModifier` (`Library/PullToSearch.swift`) — avoids UIKit's pull-down `UISearchBar` drawer reopening itself on rotation or returning from a game.
    - `keyboardSwipeDownDismiss` (`LibraryHomeComponents.swift`) — required on non-scrolling `ContentUnavailableView` search states where `.scrollDismissesKeyboard` does not fire.

### 6. Scroll Edge Effects and Liquid Glass

- **Scroll edge effects**:
  - `RetroPlayRootView` (`AppEntry.swift`), `SettingsView` (inherited by `KeptSavesView` and `OpenSourceLicensesView`), and `SaveImportSheet` all use native `.scrollEdgeEffectStyle(.soft, for: .top)`.
  - `SaveImportSheet` adds `.scrollEdgeEffectStyle(.soft, for: .bottom)` for its bottom glass action buttons.
- **Liquid Glass**:
  - Toolbar items (`ToolbarItemGroup`), prominent CTAs (`.buttonStyle(.glassProminent)`), pause menu buttons (`.buttonStyle(.glass)`), pause menu card (`GlassEffectContainer` + `.glassEffect`), AirPlay button (`.glassEffect(.regular.interactive(), in: Circle())`), and pad controls (`padSurface` using `.glassEffect`) all use iOS 26 Liquid Glass.
  - **`PlayView` overlays** (`.running` slow-start hint, `.failed` card, `toastView`) — **Swap** from `.ultraThinMaterial` to `.glassEffect(.regular, in: ...)` so in-game overlays match iOS 26 Liquid Glass throughout.

### 7. Play Screen, Touch Pads, Typography and Controller Focus (Kept Custom by Design)

- **Emulator display (`GameScreenView.swift`)** — **Keep custom**: `CADisplayLink`-driven `CALayer` / `IOSurface` presenter (`GameScreenUIView`) and 16×9 `AmbientScreenUIView` (prevents Liquid Glass trails over static black letterbox bars in landscape).
- **Console touch pads (`Controls/ConsolePad.swift`, `Controls/PadControls.swift`, `Controls/PadPrimitives.swift`, `Controls/PadTouchSurface.swift`)** — **Keep custom**: per-system hardware controller layouts, multi-touch `UIView` hit routing (`PadTouchSurface`), `PressablePlusShape` D-pad, `PadStick`, `PadBacking` (`ConcentricRectangle` + `DisplayCornerReader` for concentric shoulder button outer radii), `ChromeButtonLabel`, `PadPressButtonStyle`, and `CentreRowLayout` *are* the play experience.
- **Typography & title glitch (`Theme/RetroPlayFont.swift`, `Theme/TitleGlitchText.swift`)** — **Keep custom**: bundled `You're Gone` typeface and native `TextRenderer` glitch animation *are* RetroPlay's visual identity (automatically disabled under VoiceOver and Reduce Motion).
- **Controller navigation (`Controls/ControllerNavigator.swift`)** — **Keep custom**: `GCController` menu/library focus ring (`controllerFocusRing`) coordinates with emulator `GameControllerInput` without hijacking in-game controls.
