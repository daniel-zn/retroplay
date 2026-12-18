// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// Navigation bar chrome: transparent bar on iOS 26 (no background or hairline; content passes
/// under the glass buttons and scrollEdgeEffectStyle keeps the title readable), with the app's
/// italic title font. Also sets `UINavigationBar.appearance()` so it sticks before a local VC mounts.
@MainActor
enum RetroPlayNavigationBarChrome {
    private static var lastAppliedColorScheme: ColorScheme?

    static func apply(colorScheme: ColorScheme, force: Bool = false) {
        if !force, lastAppliedColorScheme == colorScheme { return }
        lastAppliedColorScheme = colorScheme
        let foreground: UIColor = colorScheme == .dark ? .white : .label
        let secondary = UIColor(RetroPlayTheme.secondaryText(for: colorScheme))

        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.backgroundColor = .clear
        appearance.shadowColor = .clear
        appearance.titleTextAttributes = [
            .foregroundColor: foreground,
            .font: RetroPlayFont.uiTitleFont(.headline),
            .kern: RetroPlayFont.uiKern,
        ]
        appearance.largeTitleTextAttributes = [
            .foregroundColor: foreground,
            .font: RetroPlayFont.uiLargeTitleFont(),
            .kern: RetroPlayFont.uiKern,
        ]
        appearance.subtitleTextAttributes = [
            .foregroundColor: secondary,
            .font: RetroPlayFont.uiFont(.caption),
            .kern: RetroPlayFont.uiKern,
        ]
        appearance.largeSubtitleTextAttributes = [
            .foregroundColor: secondary,
            .font: RetroPlayFont.uiFont(.footnote),
            .kern: RetroPlayFont.uiKern,
        ]

        let applyToBar: (UINavigationBar) -> Void = { bar in
            bar.standardAppearance = appearance
            bar.scrollEdgeAppearance = appearance
            bar.compactAppearance = appearance
            bar.compactScrollEdgeAppearance = appearance
            // Bar buttons stay accent-tinted whether scrolled or not.
            bar.tintColor = UIColor(RetroPlayTheme.accent)
            bar.isTranslucent = true
        }

        applyToBar(UINavigationBar.appearance())
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                applyRecursively(in: window, apply: applyToBar)
            }
        }
    }

    static func applyTitleFonts(to item: UINavigationItem, bar: UINavigationBar) {
        let titleFont = RetroPlayFont.uiTitleFont(.headline)
        let largeTitleFont = RetroPlayFont.uiLargeTitleFont()
        let subtitleFont = RetroPlayFont.uiFont(.caption)
        let largeSubtitleFont = RetroPlayFont.uiFont(.footnote)
        /// Returns a copy with the fonts, or nil if already patched (avoiding redundant relayout that strands popovers).
        func patched(_ appearance: UINavigationBarAppearance?) -> UINavigationBarAppearance? {
            guard let appearance,
                  appearance.titleTextAttributes[.font] as? UIFont != titleFont
                    || appearance.largeTitleTextAttributes[.font] as? UIFont != largeTitleFont
                    || appearance.subtitleTextAttributes[.font] as? UIFont != subtitleFont
                    || appearance.largeSubtitleTextAttributes[.font] as? UIFont != largeSubtitleFont
            else { return nil }
            let copy = appearance.copy()
            copy.titleTextAttributes[.font] = titleFont
            copy.largeTitleTextAttributes[.font] = largeTitleFont
            copy.titleTextAttributes[.kern] = RetroPlayFont.uiKern
            copy.largeTitleTextAttributes[.kern] = RetroPlayFont.uiKern
            copy.subtitleTextAttributes[.font] = subtitleFont
            copy.largeSubtitleTextAttributes[.font] = largeSubtitleFont
            return copy
        }
        func patch(_ path: ReferenceWritableKeyPath<UINavigationItem, UINavigationBarAppearance?>, fallback: UINavigationBarAppearance?) {
            if let updated = patched(item[keyPath: path] ?? fallback) {
                item[keyPath: path] = updated
            }
        }
        patch(\.standardAppearance, fallback: bar.standardAppearance)
        patch(\.scrollEdgeAppearance, fallback: bar.scrollEdgeAppearance)
        patch(\.compactAppearance, fallback: bar.compactAppearance)
        patch(\.compactScrollEdgeAppearance, fallback: bar.compactScrollEdgeAppearance)
    }

    /// Height (in points) that the search drawer currently adds below the navigation bar's title
    /// row, or `0` when the search field is hidden or search is actively presented.
    static func revealedSearchDrawerHeight(
        in navigationController: UINavigationController,
        item: UINavigationItem
    ) -> CGFloat {
        guard let searchController = item.searchController, !searchController.isActive else { return 0 }
        let bar = navigationController.navigationBar
        let searchBar = searchController.searchBar
        let field = searchBar.searchTextField
        guard let window = bar.window, field.window === window else { return 0 }
        var rect = field.bounds
        var view: UIView = field
        while view !== window {
            if view.isHidden || view.alpha <= 0.01 { return 0 }
            guard let parent = view.superview else { return 0 }
            rect = view.convert(rect, to: parent)
            if parent.clipsToBounds { rect = rect.intersection(parent.bounds) }
            if rect.isNull || rect.height <= 0.5 { return 0 }
            view = parent
        }
        rect = window.convert(rect, to: bar).intersection(bar.bounds)
        guard !rect.isNull, rect.height > 0.5,
              rect.minY >= searchBar.bounds.height * 0.5 else { return 0 }
        let reveal = bar.bounds.maxY - rect.minY
        return reveal > 1 ? reveal : 0
    }

    private static func applyRecursively(in root: UIView, apply: (UINavigationBar) -> Void) {
        if let bar = root as? UINavigationBar { apply(bar) }
        for sub in root.subviews { applyRecursively(in: sub, apply: apply) }
    }
}

struct NavigationBarTitleChrome: UIViewControllerRepresentable {
    let colorScheme: ColorScheme
    /// What the bar shows that SwiftUI rebuilds the item's appearance for (subtitle, items).
    let content: AnyHashable?
    /// Called once the hosting `UINavigationController` and screen controller are resolved.
    var onNavigationHost: (@MainActor (UINavigationController, UIViewController) -> Void)? = nil
    /// Called once a size / orientation transition finishes so geometry can re-measure after layout.
    var onTransitionEnd: (@MainActor () -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIViewController(context: Context) -> TitleFontController { TitleFontController() }

    func updateUIViewController(_ uiViewController: TitleFontController, context: Context) {
        uiViewController.onNavigationHost = onNavigationHost
        uiViewController.onTransitionEnd = onTransitionEnd
        uiViewController.applyTitleFonts()
        DispatchQueue.main.async { uiViewController.applyTitleFonts() }
        guard context.coordinator.lastColorScheme != colorScheme else { return }
        context.coordinator.lastColorScheme = colorScheme
        RetroPlayNavigationBarChrome.apply(colorScheme: colorScheme)
    }

    /// SwiftUI gives each screen its own `navigationItem` appearance, which wins over the bar's.
    final class TitleFontController: UIViewController {
        var onNavigationHost: (@MainActor (UINavigationController, UIViewController) -> Void)?
        var onTransitionEnd: (@MainActor () -> Void)?
        private weak var lastReportedHost: UIViewController?

        override func viewDidLoad() {
            super.viewDidLoad()
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
                DispatchQueue.main.async { self.applyTitleFonts() }
            }
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            applyTitleFonts()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            applyTitleFonts()
        }

        override func viewWillTransition(
            to size: CGSize,
            with coordinator: any UIViewControllerTransitionCoordinator
        ) {
            super.viewWillTransition(to: size, with: coordinator)
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                self?.onTransitionEnd?()
            }
        }

        func applyTitleFonts() {
            var current: UIViewController? = self
            while let vc = current {
                if let nav = vc.navigationController, nav.viewControllers.contains(vc) {
                    if let onNavigationHost, lastReportedHost !== vc {
                        lastReportedHost = vc
                        onNavigationHost(nav, vc)
                    }
                    RetroPlayNavigationBarChrome.applyTitleFonts(to: vc.navigationItem, bar: nav.navigationBar)
                    return
                }
                current = vc.parent
            }
        }
    }

    final class Coordinator {
        var lastColorScheme: ColorScheme?
    }
}

extension View {
    func retroPlayNavigationTitleChrome(
        for colorScheme: ColorScheme,
        content: AnyHashable? = nil,
        onNavigationHost: (@MainActor (UINavigationController, UIViewController) -> Void)? = nil,
        onTransitionEnd: (@MainActor () -> Void)? = nil
    ) -> some View {
        background(NavigationBarTitleChrome(
            colorScheme: colorScheme,
            content: content,
            onNavigationHost: onNavigationHost,
            onTransitionEnd: onTransitionEnd
        ))
            .onAppear { RetroPlayNavigationBarChrome.apply(colorScheme: colorScheme) }
            .onChange(of: colorScheme) { _, scheme in RetroPlayNavigationBarChrome.apply(colorScheme: scheme) }
    }

    /// Screen title: large under the bar's buttons, collapsing into the bar as the page scrolls,
    /// with the glitch effect when VoiceOver and Reduce Motion are off.
    func retroPlayLargeTitle(_ title: String, subtitle: String? = nil) -> some View {
        modifier(RetroPlayLargeTitle(title: title, subtitle: subtitle))
    }
}

private struct RetroPlayLargeTitle: ViewModifier {
    let title: String
    let subtitle: String?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var glitches: Bool {
        !voiceOver && !reduceMotion && (TitleGlitchLaunch.frame ?? 0) >= 0
    }

    func body(content: Content) -> some View {
        let titled = subtitled(content.navigationTitle(title))
            .navigationBarTitleDisplayMode(.large)
        if glitches {
            titled.toolbar {
                ToolbarItem(placement: .largeTitle) {
                    RetroPlayLargeTitleText(title: title, hasSubtitle: subtitle?.isEmpty == false)
                }
            }
        } else {
            titled
        }
    }

    @ViewBuilder
    private func subtitled(_ content: some View) -> some View {
        if let subtitle { content.navigationSubtitle(subtitle) } else { content }
    }
}

/// The large title's text, positioned where the system bar draws its own (`LargeTitleUITests`).
private struct RetroPlayLargeTitleText: View {
    let title: String
    let hasSubtitle: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let font = RetroPlayFont.uiLargeTitleFont(compatibleWith: traits)
        let grown = font.pointSize / RetroPlayFont.uiLargeTitleFont(
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).pointSize
        Text(title)
            .font(Font(font))
            .kerning(RetroPlayFont.uiKern)
            .foregroundStyle(RetroPlayTheme.primaryText(for: colorScheme))
            .lineLimit(1)
            .fixedSize()
            .retroPlayTitleGlitch(title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, ((hasSubtitle ? 21.7 : 8) * grown).rounded())
    }
}
