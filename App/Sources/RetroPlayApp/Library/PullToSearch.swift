// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Pull-down search trigger for resting library views. The search field is not part of the
/// resting layout; pulling down past the top moves the library with the finger, fires one
/// haptic at the threshold, and opens search. Grid reads native `ScrollView` overscroll;
/// Cover Flow keeps its outer vertical `ScrollView` disabled so upward drags cannot collapse
/// the large title, and reads a direction-locked UIKit `UIPanGestureRecognizer` so downward
/// pulls cancel cover taps while horizontal swipes pass straight to the carousel.
struct PullToSearchModifier: ViewModifier {
    static let triggerOffset: CGFloat = 52
    static let restTolerance: CGFloat = 2

    let enabled: Bool
    let usesScrollView: Bool
    let onTrigger: () -> Void

    @State private var tracker = OverscrollTracker()
    @State private var pullOffset: CGFloat = 0
    @State private var triggerCount = 0

    func body(content: Content) -> some View {
        if enabled {
            Group {
                if usesScrollView {
                    content
                        .scrollBounceBehavior(.always)
                        .onScrollGeometryChange(for: ScrollSample.self) { geometry in
                            let offset = geometry.contentOffset.y + geometry.contentInsets.top
                            // Stay constant while scrolled down so normal Grid scrolling never updates state.
                            if offset > Self.restTolerance {
                                return ScrollSample(atTop: false, pull: 0)
                            }
                            return ScrollSample(atTop: true, pull: max(0, -offset))
                        } action: { _, sample in
                            handle(sample)
                        }
                        .onScrollPhaseChange { _, phase in
                            tracker.phaseChanged(to: phase)
                        }
                } else {
                    content
                        .offset(y: pullOffset)
                        .gesture(
                            PullDownPanGesture(
                                onChanged: { pull in
                                    let sample = tracker.dragChanged(pull: pull)
                                    handle(sample)
                                    let targetOffset: CGFloat = tracker.didTrigger
                                        ? 0
                                        : min(sample.pull * 0.35, 24)
                                    if !tracker.didTrigger && targetOffset != pullOffset {
                                        pullOffset = targetOffset
                                    }
                                },
                                onEnded: {
                                    tracker.dragEnded()
                                    withAnimation(.spring(duration: 0.25)) {
                                        pullOffset = 0
                                    }
                                }
                            )
                        )
                }
            }
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: triggerCount)
            .accessibilityAction(named: Text("Search Library"), onTrigger)
        } else {
            content
        }
    }

    private func handle(_ sample: ScrollSample) {
        tracker.lastSample = sample
        guard tracker.shouldTrigger(for: sample) else { return }
        tracker.didTrigger = true
        if !usesScrollView && pullOffset != 0 {
            withAnimation(.spring(duration: 0.25)) {
                pullOffset = 0
            }
        }
        triggerCount += 1
        onTrigger()
    }

    private struct ScrollSample: Equatable {
        let atTop: Bool
        let pull: CGFloat
    }

    @MainActor
    private final class OverscrollTracker {
        var lastSample = ScrollSample(atTop: true, pull: 0)
        var startedAtTop = false
        var didTrigger = false
        var isInteracting = false

        func phaseChanged(to phase: ScrollPhase) {
            let interacting = phase == .interacting
            if interacting && !isInteracting {
                startedAtTop = lastSample.atTop
                didTrigger = false
            } else if !interacting && isInteracting {
                startedAtTop = false
                didTrigger = false
            }
            isInteracting = interacting
        }

        func dragChanged(pull: CGFloat) -> ScrollSample {
            if !isInteracting {
                isInteracting = true
                startedAtTop = true
                didTrigger = false
            }
            return ScrollSample(atTop: true, pull: max(0, pull))
        }

        func dragEnded() {
            isInteracting = false
            startedAtTop = false
            didTrigger = false
        }

        func shouldTrigger(for sample: ScrollSample) -> Bool {
            isInteracting && startedAtTop && !didTrigger && sample.pull >= PullToSearchModifier.triggerOffset
        }
    }
}

/// Direction-locked downward pan recognizer for Cover Flow. Measures from `touchesBegan`
/// (before UIKit's ~10 pt hysteresis consumes the initial motion) and fails immediately on
/// upward, horizontal, or diagonal drags so the carousel scrolls untouched while downward
/// pulls cancel child cover taps.
private struct PullDownPanGesture: UIGestureRecognizerRepresentable {
    let onChanged: (CGFloat) -> Void
    let onEnded: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> DirectionalPanGestureRecognizer {
        let pan = DirectionalPanGestureRecognizer()
        pan.cancelsTouchesInView = true
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: DirectionalPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed:
            onChanged(max(0, recognizer.totalTranslation.y))
        case .ended, .cancelled, .failed:
            onEnded()
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? DirectionalPanGestureRecognizer else { return false }
            let t = pan.totalTranslation
            return t.y > 0 && t.y > abs(t.x) * 1.5
        }
    }
}

final class DirectionalPanGestureRecognizer: UIPanGestureRecognizer {
    private var startLocation: CGPoint?
    private weak var trackedTouch: UITouch?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        maximumNumberOfTouches = 1
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if trackedTouch == nil, let touch = touches.first {
            trackedTouch = touch
            startLocation = touch.location(in: view)
        }
        super.touchesBegan(touches, with: event)
    }

    override func reset() {
        trackedTouch = nil
        startLocation = nil
        super.reset()
    }

    var totalTranslation: CGPoint {
        guard let startLocation, let trackedTouch else { return translation(in: view) }
        let current = trackedTouch.location(in: view)
        return CGPoint(x: current.x - startLocation.x, y: current.y - startLocation.y)
    }
}

extension View {
    func pullToSearch(enabled: Bool = true, usesScrollView: Bool = true, onTrigger: @escaping () -> Void) -> some View {
        modifier(PullToSearchModifier(enabled: enabled, usesScrollView: usesScrollView, onTrigger: onTrigger))
    }
}
