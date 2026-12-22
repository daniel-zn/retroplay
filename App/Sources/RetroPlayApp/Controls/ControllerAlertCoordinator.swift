// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One action on a native SwiftUI `.alert`, shared between touch, VoiceOver, and game-controller
/// navigation so the button list has a single source of truth.
struct ControllerAlertAction {
    let title: String
    let role: ButtonRole?
    let action: () -> Void

    init(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void = {}) {
        self.title = title
        self.role = role
        self.action = action
    }
}

/// Pure action ordering and focus-stepping helpers for controller-driven alert cards.
enum ControllerAlertCoordinator {
    /// Orders actions to match iOS's standard 2-button alert layout (cancel/safe first on the
    /// left, destructive or default after on the right) so initial focus is always safe.
    static func orderedActions(_ actions: [ControllerAlertAction]) -> [ControllerAlertAction] {
        let cancels = actions.filter { $0.role == .cancel }
        let others = actions.filter { $0.role != .cancel }
        return cancels + others
    }

    /// Computes the next focused action index for a directional command.
    static func nextIndex(from current: Int, count: Int, command: ControllerNavCommand) -> Int {
        guard count > 0 else { return 0 }
        let clamped = min(max(current, 0), count - 1)
        switch command {
        case .left, .up: return max(0, clamped - 1)
        case .right, .down: return min(count - 1, clamped + 1)
        default: return clamped
        }
    }

    /// Picks the action invoked by `B` (Back): the `.cancel` action if present, else the first action.
    static func cancelAction(in actions: [ControllerAlertAction]) -> ControllerAlertAction? {
        actions.first { $0.role == .cancel } ?? actions.first
    }
}

private struct ControllerAlertModifier<Item>: ViewModifier {
    private enum PresentationMode {
        case system
        case controller
    }

    @Environment(ControllerNavigator.self) private var navigator
    let title: (Item) -> String
    @Binding var item: Item?
    let actions: (Item) -> [ControllerAlertAction]
    let message: (Item) -> String
    let autoDismiss: Bool

    @State private var scopeID = UUID()
    @State private var presentationMode: PresentationMode?
    @State private var focusedIndex = 0

    private var isPresented: Bool { item != nil }
    private var alertTitle: String { item.map(title) ?? "" }

    func body(content: Content) -> some View {
        let systemPresented = Binding<Bool>(
            get: { item != nil && presentationMode == .system },
            set: { now in
                if !now, autoDismiss { item = nil }
            }
        )
        content
            .alert(alertTitle, isPresented: systemPresented, presenting: item) { current in
                let list = actions(current)
                ForEach(Array(list.enumerated()), id: \.offset) { _, act in
                    Button(role: act.role, action: act.action) {
                        Text(act.title)
                    }
                }
            } message: { current in
                Text(message(current))
            }
            // If a controller connects while a native system alert is already on screen, keep the
            // native alert put and suppress lower scopes until it is dismissed.
            .controllerScope(.alert, context: nil, active: isPresented && presentationMode == .system)
            .overlay {
                if let current = item, presentationMode == .controller {
                    let ordered = ControllerAlertCoordinator.orderedActions(actions(current))
                    ControllerAlertCard(
                        title: title(current),
                        message: message(current),
                        actions: ordered,
                        focusedIndex: min(max(focusedIndex, 0), max(ordered.count - 1, 0)),
                        showFocusRing: navigator.isConnected,
                        onTrigger: { trigger($0) },
                        onCancel: {
                            if let cancel = ControllerAlertCoordinator.cancelAction(in: ordered) {
                                trigger(cancel)
                            }
                        }
                    )
                    .controllerScope(.alert, context: .alert, active: true, id: scopeID)
                }
            }
            .onChange(of: isPresented, initial: true) { _, shown in
                if shown {
                    if presentationMode == nil {
                        presentationMode = navigator.isConnected ? .controller : .system
                    }
                    focusedIndex = 0
                } else {
                    presentationMode = nil
                    focusedIndex = 0
                }
            }
            .onChange(of: alertTitle) { _, _ in
                if isPresented { focusedIndex = 0 }
            }
            .onChange(of: navigator.event) { _, event in
                guard let event,
                      event.context == .alert,
                      event.scopeID == scopeID,
                      presentationMode == .controller,
                      let current = item else { return }
                handle(event.command, for: current)
            }
    }

    private func handle(_ command: ControllerNavCommand, for current: Item) {
        let ordered = ControllerAlertCoordinator.orderedActions(actions(current))
        guard !ordered.isEmpty else { return }
        switch command {
        case .left, .right, .up, .down:
            focusedIndex = ControllerAlertCoordinator.nextIndex(
                from: focusedIndex, count: ordered.count, command: command
            )
        case .confirm:
            let idx = min(max(focusedIndex, 0), ordered.count - 1)
            trigger(ordered[idx])
        case .back:
            if let cancel = ControllerAlertCoordinator.cancelAction(in: ordered) {
                trigger(cancel)
            }
        case .previousPage, .nextPage:
            break
        }
    }

    private func trigger(_ chosen: ControllerAlertAction) {
        if autoDismiss {
            item = nil
        }
        chosen.action()
    }
}

/// Liquid Glass modal alert card shown only when a game controller is connected at presentation
/// time (iOS `UIAlertController` has no public API that highlights controller focus clearly).
private struct ControllerAlertCard: View {
    let title: String
    let message: String
    let actions: [ControllerAlertAction]
    let focusedIndex: Int
    let showFocusRing: Bool
    let onTrigger: (ControllerAlertAction) -> Void
    let onCancel: () -> Void

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isCompactHeight: Bool { verticalSizeClass == .compact }

    private var stackButtonsVertically: Bool {
        actions.count != 2 || (dynamicTypeSize.isAccessibilitySize && !isCompactHeight)
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            card(scrollable: false)
            card(scrollable: true)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            Color.black.opacity(0.42)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .accessibilityHidden(true)
        }
    }

    private func card(scrollable: Bool) -> some View {
        VStack(spacing: isCompactHeight ? 14 : 18) {
            if scrollable {
                ScrollView(.vertical) {
                    headerAndMessage
                        .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.visible)
                .scrollBounceBehavior(.basedOnSize)
            } else {
                headerAndMessage
                    .fixedSize(horizontal: false, vertical: true)
            }

            actionButtons
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, isCompactHeight ? 16 : 22)
        .frame(maxWidth: isCompactHeight ? 480 : 340)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("controllerAlert")
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onCancel)
    }

    private var headerAndMessage: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(RetroPlayFont.titleFace(.title3))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if !message.isEmpty {
                Text(message)
                    .font(RetroPlayFont.subheadline)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        if !stackButtonsVertically {
            HStack(spacing: 12) {
                actionButton(at: 0)
                actionButton(at: 1)
            }
        } else {
            VStack(spacing: 10) {
                ForEach(Array(actions.enumerated()), id: \.offset) { index, _ in
                    actionButton(at: index)
                }
            }
        }
    }

    private func actionButton(at index: Int) -> some View {
        let act = actions[index]
        let focused = showFocusRing && focusedIndex == index
        let destructive = act.role == .destructive
        return Button(role: act.role) {
            onTrigger(act)
        } label: {
            Text(act.title)
                .font(RetroPlayFont.headline)
                .foregroundStyle(destructive ? .red : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .controlSize(isCompactHeight && dynamicTypeSize.isAccessibilitySize ? .regular : .large)
        .tint(destructive ? .red : .primary)
        .controllerFocusRing(focused, in: Capsule())
    }
}

extension View {
    /// Presents a native SwiftUI `.alert` when no controller is connected, or the shared Liquid
    /// Glass controller alert card when a controller is connected at presentation time.
    func controllerAlert<Item>(
        _ title: @escaping (Item) -> String,
        presenting item: Binding<Item?>,
        actions: @escaping (Item) -> [ControllerAlertAction],
        message: @escaping (Item) -> String,
        autoDismiss: Bool = true
    ) -> some View {
        modifier(ControllerAlertModifier(
            title: title,
            item: item,
            actions: actions,
            message: message,
            autoDismiss: autoDismiss
        ))
    }

    /// Presents a native SwiftUI `.alert` (or controller alert card when a controller is connected
    /// at presentation time) driven by `isPresented`.
    func controllerAlert(
        _ title: String,
        isPresented: Binding<Bool>,
        actions: @escaping () -> [ControllerAlertAction],
        message: String
    ) -> some View {
        let itemBinding = Binding<Bool?>(
            get: { isPresented.wrappedValue ? true : nil },
            set: { if $0 == nil { isPresented.wrappedValue = false } }
        )
        return modifier(ControllerAlertModifier(
            title: { _ in title },
            item: itemBinding,
            actions: { _ in actions() },
            message: { _ in message },
            autoDismiss: true
        ))
    }
}
