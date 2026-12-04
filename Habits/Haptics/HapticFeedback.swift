import Foundation
import Observation
import UIKit

/// Abstraction over `UIImpactFeedbackGenerator` so retention, preparation, and intensity can be unit-tested.
@MainActor
protocol ImpactFeedbackGenerating: AnyObject {
    func prepare()
    func impactOccurred(intensity: CGFloat)
}

/// Abstraction over `UISelectionFeedbackGenerator` so retention and preparation can be unit-tested.
@MainActor
protocol SelectionFeedbackGenerating: AnyObject {
    func prepare()
    func selectionChanged()
}

/// Abstraction over `UINotificationFeedbackGenerator` so retention and preparation can be unit-tested.
@MainActor
protocol NotificationFeedbackGenerating: AnyObject {
    func prepare()
    func notificationOccurred(_ notificationType: UINotificationFeedbackGenerator.FeedbackType)
}

extension UIImpactFeedbackGenerator: ImpactFeedbackGenerating {}
extension UISelectionFeedbackGenerator: SelectionFeedbackGenerating {}
extension UINotificationFeedbackGenerator: NotificationFeedbackGenerating {}

/// Retains and prepares `UIFeedbackGenerator` instances across interactions so the Taptic Engine
/// does not drop or soften feedback due to premature deallocation or cold-start latency.
@MainActor
final class HapticFeedbackController {
    static let shared = HapticFeedbackController()

    static let dayToggleStyle: UIImpactFeedbackGenerator.FeedbackStyle = .rigid
    static let dayToggleIntensity: CGFloat = 1.0
    /// UIKit keeps a prepared generator warm for roughly 1–2 seconds; re-prepare if older than 1.5s.
    static let preparationFreshnessInterval: TimeInterval = 1.5

    let impactGenerator: any ImpactFeedbackGenerating
    let selectionGenerator: any SelectionFeedbackGenerating
    let notificationGenerator: any NotificationFeedbackGenerating

    private let now: () -> Date
    private var lastDayTogglePreparedAt: Date?
    private var lastSelectionPreparedAt: Date?
    private var lastNotificationPreparedAt: Date?

    init(
        impactGenerator: (any ImpactFeedbackGenerating)? = nil,
        selectionGenerator: (any SelectionFeedbackGenerating)? = nil,
        notificationGenerator: (any NotificationFeedbackGenerating)? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.impactGenerator = impactGenerator ?? UIImpactFeedbackGenerator(style: Self.dayToggleStyle)
        self.selectionGenerator = selectionGenerator ?? UISelectionFeedbackGenerator()
        self.notificationGenerator = notificationGenerator ?? UINotificationFeedbackGenerator()
        self.now = now
    }

    func prepareDayToggle() {
        impactGenerator.prepare()
        lastDayTogglePreparedAt = now()
    }

    func cancelDayTogglePreparation() {
        lastDayTogglePreparedAt = nil
    }

    func triggerDayToggle() {
        let currentTime = now()
        if !isPreparationFresh(lastDayTogglePreparedAt, at: currentTime) {
            impactGenerator.prepare()
        }
        impactGenerator.impactOccurred(intensity: Self.dayToggleIntensity)
        lastDayTogglePreparedAt = nil
    }

    func prepareSelection() {
        selectionGenerator.prepare()
        lastSelectionPreparedAt = now()
    }

    func triggerSelection() {
        let currentTime = now()
        if !isPreparationFresh(lastSelectionPreparedAt, at: currentTime) {
            selectionGenerator.prepare()
        }
        selectionGenerator.selectionChanged()
        lastSelectionPreparedAt = nil
    }

    func prepareNotification() {
        notificationGenerator.prepare()
        lastNotificationPreparedAt = now()
    }

    func cancelNotificationPreparation() {
        lastNotificationPreparedAt = nil
    }

    func triggerNotification(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        let currentTime = now()
        if !isPreparationFresh(lastNotificationPreparedAt, at: currentTime) {
            notificationGenerator.prepare()
        }
        notificationGenerator.notificationOccurred(type)
        lastNotificationPreparedAt = nil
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
    private let sleep: (Duration) async throws -> Void
    private var popToken: UInt64 = 0
    private var popResetTask: Task<Void, Never>?

    init(
        haptics: HapticFeedbackController? = nil,
        popDuration: Duration = .milliseconds(140),
        sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.haptics = haptics ?? .shared
        self.popDuration = popDuration
        self.sleep = sleep
    }

    func handlePressingChanged(_ pressing: Bool) {
        guard pressing != isPressing else { return }
        isPressing = pressing
        if pressing {
            haptics.prepareDayToggle()
        } else {
            haptics.cancelDayTogglePreparation()
        }
    }

    func completeHold(onToggle: () -> Void) {
        // Fire haptic before onToggle() so SwiftData/widget work cannot delay Taptic Engine dispatch.
        haptics.triggerDayToggle()
        onToggle()

        justPopped = true
        popToken &+= 1
        let activeToken = popToken
        popResetTask?.cancel()
        popResetTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.sleep(self.popDuration)
            } catch {
                return
            }
            guard !Task.isCancelled, self.popToken == activeToken else { return }
            self.justPopped = false
        }
    }

    func reset() {
        popResetTask?.cancel()
        popResetTask = nil
        popToken &+= 1
        isPressing = false
        justPopped = false
        haptics.cancelDayTogglePreparation()
    }
}
