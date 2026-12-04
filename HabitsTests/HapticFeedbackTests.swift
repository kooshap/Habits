import Foundation
import Testing
import UIKit
@testable import Habits

@MainActor
private final class MockImpactGenerator: ImpactFeedbackGenerating {
    var events: [String] = []
    var prepareCount = 0
    var recordedIntensities: [CGFloat] = []

    func prepare() {
        prepareCount += 1
        events.append("prepare")
    }

    func impactOccurred(intensity: CGFloat) {
        recordedIntensities.append(intensity)
        events.append("impact:\(intensity)")
    }
}

@MainActor
private final class MockSelectionGenerator: SelectionFeedbackGenerating {
    var events: [String] = []
    var prepareCount = 0
    var selectionChangedCount = 0

    func prepare() {
        prepareCount += 1
        events.append("prepare")
    }

    func selectionChanged() {
        selectionChangedCount += 1
        events.append("selectionChanged")
    }
}

@MainActor
private final class MockNotificationGenerator: NotificationFeedbackGenerating {
    var events: [String] = []
    var prepareCount = 0
    var recordedTypes: [UINotificationFeedbackGenerator.FeedbackType] = []

    func prepare() {
        prepareCount += 1
        events.append("prepare")
    }

    func notificationOccurred(_ notificationType: UINotificationFeedbackGenerator.FeedbackType) {
        recordedTypes.append(notificationType)
        events.append("notification:\(notificationType.rawValue)")
    }
}

@Suite("Haptic Feedback & Hold Day Circle")
@MainActor
struct HapticFeedbackTests {

    @Test("Shared controller retains UIKit generators and enforces rigid 1.0 intensity")
    func sharedControllerRetainsGeneratorsAndUsesRigidFullIntensity() {
        #expect(HapticFeedbackController.dayToggleStyle == .rigid)
        #expect(HapticFeedbackController.dayToggleIntensity == 1.0)

        let controller = HapticFeedbackController.shared
        let initialImpact = controller.impactGenerator
        let initialSelection = controller.selectionGenerator
        let initialNotification = controller.notificationGenerator

        #expect(initialImpact is UIImpactFeedbackGenerator)
        #expect(initialSelection is UISelectionFeedbackGenerator)
        #expect(initialNotification is UINotificationFeedbackGenerator)

        controller.prepareDayToggle()
        controller.cancelDayTogglePreparation()
        controller.prepareDayToggle()
        controller.triggerDayToggle()
        controller.prepareSelection()
        controller.triggerSelection()
        controller.prepareNotification()
        controller.triggerNotification(.success)

        #expect(controller.impactGenerator === initialImpact)
        #expect(controller.selectionGenerator === initialSelection)
        #expect(controller.notificationGenerator === initialNotification)
    }

    @Test("Prepared press-and-hold fires rigid 1.0 haptic before toggle without redundant prepare")
    func preparedHoldFiresBeforeToggleAndClearsPop() async {
        var currentTime = Date(timeIntervalSince1970: 1_000)
        let impact = MockImpactGenerator()
        let controller = HapticFeedbackController(
            impactGenerator: impact,
            selectionGenerator: MockSelectionGenerator(),
            notificationGenerator: MockNotificationGenerator(),
            now: { currentTime }
        )

        var resumePopSleep: CheckedContinuation<Void, Error>?
        let coordinator = HoldDayCircleCoordinator(
            haptics: controller,
            popDuration: .milliseconds(140),
            sleep: { _ in
                try await withCheckedThrowingContinuation { continuation in
                    resumePopSleep = continuation
                }
            }
        )

        var events: [String] = []
        coordinator.handlePressingChanged(true)
        #expect(coordinator.isPressing == true)
        #expect(impact.prepareCount == 1)

        // Advance by hold duration (0.21s), well within freshness window
        currentTime = currentTime.addingTimeInterval(0.21)
        coordinator.completeHold {
            events.append("toggle")
            #expect(impact.recordedIntensities == [1.0])
        }

        #expect(events == ["toggle"])
        #expect(impact.events == ["prepare", "impact:1.0"])
        #expect(coordinator.justPopped == true)

        // Finger lifts after hold completes
        coordinator.handlePressingChanged(false)
        #expect(coordinator.isPressing == false)
        #expect(impact.recordedIntensities == [1.0])

        // Let pop-reset Task reach the sleep suspension, then resume it
        await Task.yield()
        #expect(resumePopSleep != nil)
        resumePopSleep?.resume()
        await Task.yield()
        #expect(coordinator.justPopped == false)
        #expect(controller.impactGenerator === impact)
    }

    @Test("Cancelled hold clears preparation and retry re-prepares on same retained generator")
    func cancelledHoldDoesNotTriggerAndRetryRePrepares() {
        let impact = MockImpactGenerator()
        let controller = HapticFeedbackController(
            impactGenerator: impact,
            selectionGenerator: MockSelectionGenerator(),
            notificationGenerator: MockNotificationGenerator()
        )
        let coordinator = HoldDayCircleCoordinator(haptics: controller)

        var toggleCount = 0

        // Press and lift early / scroll away
        coordinator.handlePressingChanged(true)
        #expect(coordinator.isPressing == true)
        #expect(impact.prepareCount == 1)

        coordinator.handlePressingChanged(false)
        #expect(coordinator.isPressing == false)
        #expect(impact.recordedIntensities.isEmpty)
        #expect(toggleCount == 0)

        // Retry hold: must re-prepare and trigger on the same generator
        coordinator.handlePressingChanged(true)
        #expect(impact.prepareCount == 2)
        coordinator.completeHold {
            toggleCount += 1
        }

        #expect(toggleCount == 1)
        #expect(impact.recordedIntensities == [1.0])
        #expect(controller.impactGenerator === impact)
    }

    @Test("Duplicate pressing state changes do not spam prepare calls")
    func duplicatePressingEventsAreIgnored() {
        let impact = MockImpactGenerator()
        let controller = HapticFeedbackController(
            impactGenerator: impact,
            selectionGenerator: MockSelectionGenerator(),
            notificationGenerator: MockNotificationGenerator()
        )
        let coordinator = HoldDayCircleCoordinator(haptics: controller)

        coordinator.handlePressingChanged(false)
        #expect(impact.prepareCount == 0)

        coordinator.handlePressingChanged(true)
        coordinator.handlePressingChanged(true)
        #expect(impact.prepareCount == 1)

        coordinator.handlePressingChanged(false)
        coordinator.handlePressingChanged(false)
        #expect(impact.prepareCount == 1)
    }

    @Test("Stale preparation and cold accessibility triggers re-prepare before firing impact")
    func staleAndColdTriggersAutoPrepare() {
        var currentTime = Date(timeIntervalSince1970: 2_000)
        let impact = MockImpactGenerator()
        let controller = HapticFeedbackController(
            impactGenerator: impact,
            selectionGenerator: MockSelectionGenerator(),
            notificationGenerator: MockNotificationGenerator(),
            now: { currentTime }
        )
        let coordinator = HoldDayCircleCoordinator(haptics: controller)

        // 1. Cold trigger without prior handlePressingChanged(true) (e.g. VoiceOver accessibilityAction)
        var toggleCount = 0
        coordinator.completeHold { toggleCount += 1 }
        #expect(toggleCount == 1)
        #expect(impact.events == ["prepare", "impact:1.0"])

        // 2. Stale preparation (> 1.5s elapsed) triggers automatic re-prepare before firing
        coordinator.handlePressingChanged(true)
        #expect(impact.prepareCount == 2)
        currentTime = currentTime.addingTimeInterval(2.0)
        coordinator.completeHold { toggleCount += 1 }

        #expect(toggleCount == 2)
        #expect(impact.events == ["prepare", "impact:1.0", "prepare", "prepare", "impact:1.0"])
    }

    @Test("Rapid double toggle cancels previous pop reset so second pop is not cut short")
    func rapidDoubleToggleCancelsPriorPopReset() async {
        let impact = MockImpactGenerator()
        let controller = HapticFeedbackController(
            impactGenerator: impact,
            selectionGenerator: MockSelectionGenerator(),
            notificationGenerator: MockNotificationGenerator()
        )

        var continuations: [CheckedContinuation<Void, Error>] = []
        let coordinator = HoldDayCircleCoordinator(
            haptics: controller,
            popDuration: .milliseconds(140),
            sleep: { _ in
                try await withCheckedThrowingContinuation { continuation in
                    continuations.append(continuation)
                }
            }
        )

        coordinator.completeHold {}
        await Task.yield()
        #expect(coordinator.justPopped == true)
        #expect(continuations.count == 1)

        // Second toggle arrives before first pop reset finishes
        coordinator.completeHold {}
        await Task.yield()
        #expect(coordinator.justPopped == true)
        #expect(continuations.count == 2)

        // Even if the first continuation resumes normally, stale token must NOT clear justPopped
        continuations[0].resume()
        await Task.yield()
        #expect(coordinator.justPopped == true)

        // Only the active second reset clears justPopped
        continuations[1].resume()
        await Task.yield()
        #expect(coordinator.justPopped == false)
    }

    @Test("Reset clears active press, pop state, and preparation when view disappears")
    func resetClearsActiveStateAndPreparation() async {
        let impact = MockImpactGenerator()
        let controller = HapticFeedbackController(
            impactGenerator: impact,
            selectionGenerator: MockSelectionGenerator(),
            notificationGenerator: MockNotificationGenerator()
        )
        let coordinator = HoldDayCircleCoordinator(
            haptics: controller,
            popDuration: .seconds(10)
        )

        coordinator.handlePressingChanged(true)
        coordinator.completeHold {}
        #expect(coordinator.isPressing == true)
        #expect(coordinator.justPopped == true)

        coordinator.reset()
        #expect(coordinator.isPressing == false)
        #expect(coordinator.justPopped == false)

        // Subsequent trigger must re-prepare because reset cleared preparation
        coordinator.completeHold {}
        #expect(impact.events == ["prepare", "impact:1.0", "prepare", "impact:1.0"])
    }

    @Test("Selection and notification generators obey freshness window and cancellation")
    func selectionAndNotificationFreshness() {
        var currentTime = Date(timeIntervalSince1970: 3_000)
        let selection = MockSelectionGenerator()
        let notification = MockNotificationGenerator()
        let controller = HapticFeedbackController(
            impactGenerator: MockImpactGenerator(),
            selectionGenerator: selection,
            notificationGenerator: notification,
            now: { currentTime }
        )

        // Prepared selection fires without redundant prepare
        controller.prepareSelection()
        currentTime = currentTime.addingTimeInterval(0.5)
        controller.triggerSelection()
        #expect(selection.events == ["prepare", "selectionChanged"])

        // Second tap without prepare (or stale) auto-prepares
        controller.triggerSelection()
        #expect(selection.events == ["prepare", "selectionChanged", "prepare", "selectionChanged"])

        // Prepared notification cancelled on error, then re-prepared on next trigger
        controller.prepareNotification()
        controller.cancelNotificationPreparation()
        controller.triggerNotification(.success)
        #expect(notification.events == ["prepare", "prepare", "notification:\(UINotificationFeedbackGenerator.FeedbackType.success.rawValue)"])
    }
}
