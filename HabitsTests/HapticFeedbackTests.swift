import Foundation
import SwiftUI
import Testing
import UIKit

@testable import Habits

@MainActor
private final class MockImpactGenerator: NSObject, ImpactFeedbackGenerating, UIInteraction {
    weak var view: UIView?
    var events: [String] = []
    var prepareCount = 0
    var recordedIntensities: [CGFloat] = []

    func willMove(to view: UIView?) {}
    func didMove(to view: UIView?) { self.view = view }

    func prepare() {
        prepareCount += 1
        events.append("prepare")
    }

    func impactOccurred(intensity: CGFloat) {
        recordedIntensities.append(intensity)
        events.append("impact:\(intensity)")
    }
}

@Suite("Haptic Feedback & Hold Day Circle")
@MainActor
struct HapticFeedbackTests {

    @Test("Shared controller enforces rigid 1.0 constants")
    func sharedControllerConstants() {
        #expect(HapticFeedbackController.dayToggleStyle == .rigid)
        #expect(HapticFeedbackController.dayToggleIntensity == 1.0)
    }

    @Test("Real SwiftUI long-press order (true -> false -> completeHold) fires before toggle without redundant prepare")
    func realSwiftUILongPressOrderFiresWithoutRedundantPrepare() async {
        var currentTime = Date(timeIntervalSince1970: 1_000)
        let impact = MockImpactGenerator()
        let controller = HapticFeedbackController(impactGenerator: impact, now: { currentTime })
        let coordinator = HoldDayCircleCoordinator(haptics: controller, popDuration: .milliseconds(20))

        var toggledAfterImpact = false
        coordinator.handlePressingChanged(true)
        #expect(coordinator.isPressing == true)
        #expect(impact.prepareCount == 1)

        // SwiftUI fires onPressingChanged(false) immediately before perform (completeHold)
        currentTime = currentTime.addingTimeInterval(0.21)
        coordinator.handlePressingChanged(false)
        #expect(coordinator.isPressing == false)

        coordinator.completeHold {
            toggledAfterImpact = (impact.recordedIntensities == [1.0])
        }

        #expect(toggledAfterImpact == true)
        #expect(impact.events == ["prepare", "impact:1.0"])
        #expect(coordinator.justPopped == true)

        try? await Task.sleep(for: .milliseconds(50))
        #expect(coordinator.justPopped == false)
    }

    @Test("Sibling reset does not clobber another circle's active preparation")
    func siblingResetDoesNotClobberActivePreparation() {
        var currentTime = Date(timeIntervalSince1970: 1_500)
        let impact = MockImpactGenerator()
        let controller = HapticFeedbackController(impactGenerator: impact, now: { currentTime })

        let circleA = HoldDayCircleCoordinator(haptics: controller)
        let circleB = HoldDayCircleCoordinator(haptics: controller)

        circleA.handlePressingChanged(true)
        circleB.reset()

        currentTime = currentTime.addingTimeInterval(0.21)
        circleA.handlePressingChanged(false)
        circleA.completeHold {}

        #expect(impact.events == ["prepare", "impact:1.0"])
    }

    @Test("Cancelled hold, duplicate press events, cold trigger, stale prep, and backward clock behave safely")
    func holdEdgeCasesAndFreshness() {
        var currentTime = Date(timeIntervalSince1970: 2_000)
        let impact = MockImpactGenerator()
        let controller = HapticFeedbackController(impactGenerator: impact, now: { currentTime })
        let coordinator = HoldDayCircleCoordinator(haptics: controller)

        // Duplicate false/true events do not spam prepare
        coordinator.handlePressingChanged(false)
        coordinator.handlePressingChanged(true)
        coordinator.handlePressingChanged(true)
        #expect(impact.prepareCount == 1)

        // Early lift does not fire impact
        coordinator.handlePressingChanged(false)
        #expect(impact.recordedIntensities.isEmpty)

        // Stale after >1.5s -> auto re-prepares on trigger
        currentTime = currentTime.addingTimeInterval(2.0)
        coordinator.completeHold {}
        #expect(impact.events == ["prepare", "prepare", "impact:1.0"])

        // Cold trigger (e.g., VoiceOver accessibilityAction) -> auto-prepares
        impact.events.removeAll()
        coordinator.completeHold {}
        #expect(impact.events == ["prepare", "impact:1.0"])

        // Backward clock jump -> treated as stale -> auto re-prepares
        impact.events.removeAll()
        coordinator.handlePressingChanged(true)
        currentTime = currentTime.addingTimeInterval(-1.0)
        coordinator.completeHold {}
        #expect(impact.events == ["prepare", "prepare", "impact:1.0"])
    }

    @Test("Local reset clears pressing and pop state immediately")
    func localResetClearsPressingAndPopState() {
        let controller = HapticFeedbackController(impactGenerator: MockImpactGenerator())
        let coordinator = HoldDayCircleCoordinator(haptics: controller, popDuration: .seconds(10))

        coordinator.handlePressingChanged(true)
        coordinator.completeHold {}
        #expect(coordinator.isPressing == true)
        #expect(coordinator.justPopped == true)

        coordinator.reset()
        #expect(coordinator.isPressing == false)
        #expect(coordinator.justPopped == false)
    }

    @Test("Host-view binding attaches UIInteraction, handles swaps and detach cleanly, and stays weak")
    func hostViewBindingSwapAndRealBridge() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let viewA = UIView(frame: window.bounds)
        let viewB = UIView(frame: window.bounds)
        let detached = UIView(frame: window.bounds)
        window.addSubview(viewA)
        window.addSubview(viewB)

        var createdMocks: [MockImpactGenerator] = []
        let controller = HapticFeedbackController(
            makeViewBoundGenerator: { view in
                let mock = MockImpactGenerator()
                view.addInteraction(mock)
                createdMocks.append(mock)
                return mock
            }
        )

        // Detached view ignored
        controller.bindHostView(detached)
        #expect(controller.boundHostView == nil)
        #expect(detached.interactions.isEmpty)

        // Bind viewA -> attaches 1 interaction + warms up; repeat or detached bind does not clobber
        controller.bindHostView(viewA)
        controller.bindHostView(viewA)
        controller.bindHostView(detached)
        #expect(controller.boundHostView === viewA)
        #expect(viewA.interactions.count == 1)
        #expect(createdMocks.count == 1)
        let firstMock = try #require(createdMocks.first)
        #expect(firstMock.prepareCount == 1)

        // Swap to viewB removes interaction from viewA; stale unbind(viewA) does not clobber viewB
        controller.bindHostView(viewB)
        controller.unbindHostView(viewA)
        #expect(controller.boundHostView === viewB)
        #expect(viewA.interactions.isEmpty)
        #expect(viewB.interactions.count == 1)

        // Unbind removes interaction even after view leaves window
        viewB.removeFromSuperview()
        controller.unbindHostView(viewB)
        #expect(controller.boundHostView == nil)
        #expect(viewB.interactions.isEmpty)

        // Weak host-view retention with real UIImpactFeedbackGenerator(style: .rigid, view:)
        weak var weakView: UIView?
        autoreleasepool {
            let ephemeral = UIView(frame: window.bounds)
            weakView = ephemeral
            window.addSubview(ephemeral)
            let tempController = HapticFeedbackController()
            tempController.bindHostView(ephemeral)
            #expect(ephemeral.interactions.contains { $0 is UIImpactFeedbackGenerator })
            tempController.unbindHostView(ephemeral)
            #expect(ephemeral.interactions.isEmpty)
            ephemeral.removeFromSuperview()
        }
        #expect(weakView == nil)

        // Real HapticHostBridge binds UIImpactFeedbackGenerator in a live UIWindow and cleans up on detach
        let realController = HapticFeedbackController()
        let bridgeWindow: UIWindow = {
            if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                let w = UIWindow(windowScene: scene)
                w.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
                return w
            }
            return UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        }()
        bridgeWindow.isHidden = false
        defer {
            bridgeWindow.rootViewController = nil
            bridgeWindow.isHidden = true
            bridgeWindow.windowScene = nil
        }

        let hosting = UIHostingController(rootView: HapticHostBridge(controller: realController))
        bridgeWindow.rootViewController = hosting
        hosting.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let hostView = realController.boundHostView
        #expect(hostView?.window === bridgeWindow)
        #expect(realController.impactGenerator is UIImpactFeedbackGenerator)
        #expect(hostView?.interactions.contains { ($0 as AnyObject) === realController.impactGenerator } == true)

        bridgeWindow.rootViewController = nil
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        #expect(realController.boundHostView == nil)
        #expect(hostView?.interactions.isEmpty ?? true)
    }

    @Test("Foreground activation warms up, resign invalidates freshness, and deinit unregisters observers")
    func lifecycleWarmUpInvalidationAndDeinit() {
        let center = NotificationCenter()
        let impact = MockImpactGenerator()
        var controller: HapticFeedbackController? = HapticFeedbackController(
            impactGenerator: impact,
            notificationCenter: center
        )

        // didBecomeActive warms up without mutating lastDayTogglePreparedAt
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        #expect(impact.prepareCount == 1)

        controller?.triggerDayToggle()
        #expect(impact.events == ["prepare", "prepare", "impact:1.0"])

        // willResignActive invalidates prior prepareDayToggle freshness
        impact.events.removeAll()
        controller?.prepareDayToggle()
        center.post(name: UIApplication.willResignActiveNotification, object: nil)
        controller?.triggerDayToggle()
        #expect(impact.events == ["prepare", "prepare", "impact:1.0"])

        // deinit releases controller and unregisters observers
        impact.prepareCount = 0
        weak let weakController = controller
        controller = nil
        #expect(weakController == nil)

        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        #expect(impact.prepareCount == 0)
    }

    @Test("Unbound controller no-ops safely and exact 1.5s freshness boundary behaves inclusively")
    func unboundNoOpsAndExactFreshnessBoundary() {
        let unbound = HapticFeedbackController()
        unbound.prepareDayToggle()
        unbound.triggerDayToggle()
        unbound.unbindHostView(UIView())
        #expect(unbound.impactGenerator == nil)
        #expect(unbound.boundHostView == nil)

        var currentTime = Date(timeIntervalSince1970: 5_000)
        let impact = MockImpactGenerator()
        let controller = HapticFeedbackController(impactGenerator: impact, now: { currentTime })

        // Exactly 1.5s elapsed -> still fresh (no redundant prepare)
        controller.prepareDayToggle()
        currentTime = currentTime.addingTimeInterval(HapticFeedbackController.preparationFreshnessInterval)
        controller.triggerDayToggle()
        #expect(impact.events == ["prepare", "impact:1.0"])

        // 1.501s elapsed -> stale (re-prepares before impact)
        impact.events.removeAll()
        controller.prepareDayToggle()
        currentTime = currentTime.addingTimeInterval(HapticFeedbackController.preparationFreshnessInterval + 0.001)
        controller.triggerDayToggle()
        #expect(impact.events == ["prepare", "prepare", "impact:1.0"])
    }

    @Test("Rapid double completeHold and reset cancel prior pop timers cleanly")
    func popResetTaskCancellation() async {
        let impact = MockImpactGenerator()
        let controller = HapticFeedbackController(impactGenerator: impact)
        let coordinator = HoldDayCircleCoordinator(haptics: controller, popDuration: .milliseconds(80))

        coordinator.completeHold {}
        #expect(coordinator.justPopped == true)

        // Halfway through first pop, fire a second hold -> cancels first 80ms timer
        try? await Task.sleep(for: .milliseconds(45))
        coordinator.completeHold {}

        // 50ms later (95ms after first hold, only 50ms after second) -> must still be popped!
        try? await Task.sleep(for: .milliseconds(50))
        #expect(coordinator.justPopped == true)

        // After second timer elapses -> resets cleanly
        try? await Task.sleep(for: .milliseconds(60))
        #expect(coordinator.justPopped == false)

        // Reset mid-pop cancels timer and stays false
        coordinator.completeHold {}
        #expect(coordinator.justPopped == true)
        coordinator.reset()
        #expect(coordinator.justPopped == false)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(coordinator.justPopped == false)
    }

    @Test("Lifecycle notifications posted off the main thread still warm up on MainActor")
    func backgroundThreadNotificationDelivery() async {
        let center = NotificationCenter()
        let impact = MockImpactGenerator()
        let controller = HapticFeedbackController(impactGenerator: impact, notificationCenter: center)
        _ = controller

        await Task.detached {
            center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        }.value

        // Allow hop to MainActor
        for _ in 0..<20 where impact.prepareCount == 0 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(impact.prepareCount == 1)
    }
}
