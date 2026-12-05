import Foundation
import Observation
import SwiftUI
import UIKit

/// Abstraction over `UIImpactFeedbackGenerator` so view binding, preparation, and intensity can be unit-tested.
@MainActor
protocol ImpactFeedbackGenerating: AnyObject {
    func prepare()
    func impactOccurred(intensity: CGFloat)
}

extension UIImpactFeedbackGenerator: ImpactFeedbackGenerating {}

/// Retains a single view-bound `.rigid` `UIImpactFeedbackGenerator` at intensity `1.0`
/// and warms up the Taptic Engine on window bind and foreground activation.
@MainActor
final class HapticFeedbackController {
    static let shared = HapticFeedbackController(notificationCenter: .default)

    static let dayToggleStyle: UIImpactFeedbackGenerator.FeedbackStyle = .rigid
    static let dayToggleIntensity: CGFloat = 1.0
    /// UIKit keeps a prepared generator warm for roughly 1–2 seconds; re-prepare if older than 1.5s.
    static let preparationFreshnessInterval: TimeInterval = 1.5

    private(set) var impactGenerator: (any ImpactFeedbackGenerating)?
    private(set) weak var boundHostView: UIView?

    private let makeViewBoundGenerator: (UIView) -> any ImpactFeedbackGenerating
    private let notificationCenter: NotificationCenter?
    private let now: () -> Date

    private nonisolated(unsafe) var observerTokens: [any NSObjectProtocol] = []
    private var lastDayTogglePreparedAt: Date?

    init(
        impactGenerator: (any ImpactFeedbackGenerating)? = nil,
        makeViewBoundGenerator: ((UIView) -> any ImpactFeedbackGenerating)? = nil,
        notificationCenter: NotificationCenter? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.impactGenerator = impactGenerator
        self.makeViewBoundGenerator =
            makeViewBoundGenerator ?? { view in
                UIImpactFeedbackGenerator(style: Self.dayToggleStyle, view: view)
            }
        self.notificationCenter = notificationCenter
        self.now = now

        if let center = notificationCenter {
            observerTokens = [
                observe(UIApplication.didBecomeActiveNotification, on: center) { $0.warmUp() },
                observe(UIApplication.willResignActiveNotification, on: center) { $0.lastDayTogglePreparedAt = nil }
            ]
        }
    }

    deinit {
        if let center = notificationCenter {
            for token in observerTokens {
                center.removeObserver(token)
            }
        }
    }

    func bindHostView(_ view: UIView) {
        guard view.window != nil else { return }
        if boundHostView === view, impactGenerator != nil { return }

        detachCurrentGenerator()
        boundHostView = view
        impactGenerator = makeViewBoundGenerator(view)
        warmUp()
    }

    func unbindHostView(_ view: UIView) {
        guard boundHostView === view else { return }
        detachCurrentGenerator()
    }

    func prepareDayToggle() {
        guard let impactGenerator else { return }
        impactGenerator.prepare()
        lastDayTogglePreparedAt = now()
    }

    func triggerDayToggle() {
        guard let impactGenerator else { return }
        if !isPreparationFresh(lastDayTogglePreparedAt, at: now()) {
            impactGenerator.prepare()
        }
        impactGenerator.impactOccurred(intensity: Self.dayToggleIntensity)
        lastDayTogglePreparedAt = nil
    }

    // MARK: - Private Helpers

    /// Wakes the Taptic Engine without mutating `lastDayTogglePreparedAt` so cold triggers still prepare defensively.
    private func warmUp() {
        impactGenerator?.prepare()
    }

    private func detachCurrentGenerator() {
        if let oldInteraction = impactGenerator as? any UIInteraction {
            (oldInteraction.view ?? boundHostView)?.removeInteraction(oldInteraction)
        }
        lastDayTogglePreparedAt = nil
        boundHostView = nil
        impactGenerator = nil
    }

    private func observe(
        _ name: Notification.Name,
        on center: NotificationCenter,
        action: @escaping @Sendable @MainActor (HapticFeedbackController) -> Void
    ) -> any NSObjectProtocol {
        center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    if let self { action(self) }
                }
            } else {
                Task { @MainActor [weak self] in
                    if let self { action(self) }
                }
            }
        }
    }

    private func isPreparationFresh(_ preparedAt: Date?, at currentTime: Date) -> Bool {
        guard let preparedAt else { return false }
        let elapsed = currentTime.timeIntervalSince(preparedAt)
        return elapsed >= 0 && elapsed <= Self.preparationFreshnessInterval
    }
}

/// Manages `HoldDayCircle` press state, haptic preparation/firing order, and pop animation reset.
@MainActor
@Observable
final class HoldDayCircleCoordinator {
    private(set) var isPressing = false
    private(set) var justPopped = false

    private let haptics: HapticFeedbackController
    private let popDuration: Duration
    private var popResetTask: Task<Void, Never>?

    init(
        haptics: HapticFeedbackController? = nil,
        popDuration: Duration = .milliseconds(140)
    ) {
        self.haptics = haptics ?? .shared
        self.popDuration = popDuration
    }

    func handlePressingChanged(_ pressing: Bool) {
        guard pressing != isPressing else { return }
        isPressing = pressing
        if pressing {
            haptics.prepareDayToggle()
        }
    }

    func completeHold(onToggle: () -> Void) {
        // Fire haptic before onToggle() so SwiftData/widget work cannot delay Taptic Engine dispatch.
        haptics.triggerDayToggle()
        onToggle()

        justPopped = true
        let duration = popDuration
        popResetTask?.cancel()
        popResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.justPopped = false
        }
    }

    func reset() {
        popResetTask?.cancel()
        popResetTask = nil
        isPressing = false
        justPopped = false
    }
}

/// Persistent host anchor view on `HomeView`'s `NavigationStack` for view-bound `UIImpactFeedbackGenerator`.
struct HapticHostBridge: UIViewRepresentable {
    let controller: HapticFeedbackController

    @MainActor
    init(controller: HapticFeedbackController? = nil) {
        self.controller = controller ?? .shared
    }

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.controller = controller
        return view
    }

    func updateUIView(_ uiView: HostView, context: Context) {
        uiView.controller = controller
        if uiView.window != nil {
            controller.bindHostView(uiView)
        }
    }

    static func dismantleUIView(_ uiView: HostView, coordinator: ()) {
        uiView.controller?.unbindHostView(uiView)
    }

    final class HostView: UIView {
        weak var controller: HapticFeedbackController?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            accessibilityElementsHidden = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                controller?.bindHostView(self)
            } else {
                controller?.unbindHostView(self)
            }
        }
    }
}
