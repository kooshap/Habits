import Foundation
import SwiftData
import WatchConnectivity

final class PhoneWatchSyncController: NSObject, WCSessionDelegate {
    static let shared = PhoneWatchSyncController()

    private var modelContainer: ModelContainer?

    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.arguments.contains("-ui-testing")
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private override init() {
        super.init()
    }

    func configure(modelContainer: ModelContainer) {
        guard !Self.isRunningTests, WCSession.isSupported() else { return }
        self.modelContainer = modelContainer
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    // MARK: - Pure Snapshot & Mutation Logic

    static func makeWatchSnapshot(
        from habits: [Habit],
        now: Date = Date(),
        calendar: Calendar = HabitCalendar.monday
    ) -> HabitWatchSnapshot {
        let sorted = habits.sorted {
            if $0.sortOrder != $1.sortOrder {
                return $0.sortOrder < $1.sortOrder
            }
            return $0.createdAt < $1.createdAt
        }
        let records = sorted.map { habit in
            WatchHabitRecord(
                id: habit.id,
                name: habit.name,
                colorHex: habit.colorHex,
                targetPerWeek: habit.targetPerWeek,
                sortOrder: habit.sortOrder,
                completedDates: habit.completedDates
            )
            .pruned(keepingDaysBefore: now, calendar: calendar)
        }
        return HabitWatchSnapshot(updatedAt: now, habits: records)
    }

    @MainActor
    @discardableResult
    static func applyMutation(
        _ mutation: WatchHabitToggleMutation,
        in context: ModelContext
    ) -> Bool {
        guard HabitCalendar.isValidDateKey(mutation.dateKey) else {
            return false
        }
        let descriptor = FetchDescriptor<Habit>()
        guard let habits = try? context.fetch(descriptor),
              let target = habits.first(where: { $0.id == mutation.habitID }) else {
            return false
        }

        var dates = Set(target.completedDates)
        if mutation.isCompleted {
            dates.insert(mutation.dateKey)
        } else {
            dates.remove(mutation.dateKey)
        }
        target.completedDates = dates.sorted()
        try? context.save()
        return true
    }

    @MainActor
    static func currentSnapshotData(
        in context: ModelContext,
        now: Date = Date(),
        calendar: Calendar = HabitCalendar.monday
    ) -> Data? {
        let descriptor = FetchDescriptor<Habit>(sortBy: [SortDescriptor(\.sortOrder, order: .forward)])
        guard let habits = try? context.fetch(descriptor) else { return nil }
        let snapshot = makeWatchSnapshot(from: habits, now: now, calendar: calendar)
        return try? snapshot.encodedData()
    }

    @MainActor
    static func handleIncomingMutationData(
        _ data: Data,
        in context: ModelContext,
        now referenceNow: Date = Date(),
        calendar: Calendar = HabitCalendar.monday,
        onMutationApplied: ((ModelContext, Date) -> Void)? = nil
    ) -> Data? {
        guard let mutation = WatchHabitToggleMutation.decode(from: data) else {
            return currentSnapshotData(in: context, now: referenceNow, calendar: calendar)
        }

        // Guarantee reply timestamp is strictly newer than the mutation even after millisecond ISO-8601 rounding.
        let effectiveNow = max(referenceNow, mutation.timestamp.addingTimeInterval(0.01))
        if applyMutation(mutation, in: context) {
            onMutationApplied?(context, effectiveNow)
        }
        return currentSnapshotData(in: context, now: effectiveNow, calendar: calendar)
    }

    @MainActor
    static func handleIncomingMessage(
        _ message: [String: Any],
        in context: ModelContext?,
        now: Date = Date(),
        calendar: Calendar = HabitCalendar.monday,
        onMutationApplied: ((ModelContext, Date) -> Void)? = nil
    ) -> [String: Any] {
        guard let context else { return [:] }
        let type = message[HabitWatchConstants.messageTypeKey] as? String

        if type == HabitWatchConstants.messageMutation,
           let mutationData = message[HabitWatchConstants.messageMutationDataKey] as? Data {
            if let snapshotData = handleIncomingMutationData(
                mutationData,
                in: context,
                now: now,
                calendar: calendar,
                onMutationApplied: onMutationApplied
            ) {
                return [HabitWatchConstants.replySnapshotDataKey: snapshotData]
            }
            return [:]
        } else if type == HabitWatchConstants.messageRequestSnapshot {
            if let snapshotData = currentSnapshotData(in: context, now: now, calendar: calendar) {
                return [HabitWatchConstants.replySnapshotDataKey: snapshotData]
            }
            return [:]
        } else {
            return [:]
        }
    }

    // MARK: - Outbound Sync to Apple Watch

    @MainActor
    func pushSnapshot(habits: [Habit], now: Date = Date()) {
        guard !Self.isRunningTests, WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }

        let snapshot = Self.makeWatchSnapshot(from: habits, now: now)
        guard let data = try? snapshot.encodedData() else { return }

        try? session.updateApplicationContext([
            HabitWatchConstants.contextSnapshotKey: data
        ])

        if session.isReachable {
            session.sendMessage(
                [HabitWatchConstants.replySnapshotDataKey: data],
                replyHandler: nil,
                errorHandler: { _ in }
            )
        }
    }

    @MainActor
    private func handleIncomingMutationData(_ data: Data) -> Data? {
        guard let context = modelContainer?.mainContext else { return nil }
        return Self.handleIncomingMutationData(data, in: context) { ctx, now in
            HabitWidgetSync.sync(from: ctx, now: now)
        }
    }

    // MARK: - WCSessionDelegate

    func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?
    ) {
        guard activationState == .activated else { return }
        Task { @MainActor in
            guard let context = self.modelContainer?.mainContext else { return }
            let descriptor = FetchDescriptor<Habit>(sortBy: [SortDescriptor(\.sortOrder, order: .forward)])
            if let habits = try? context.fetch(descriptor) {
                self.pushSnapshot(habits: habits)
            }
        }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    func sessionWatchStateDidChange(_ session: WCSession) {
        guard session.activationState == .activated else { return }
        Task { @MainActor in
            guard let context = self.modelContainer?.mainContext else { return }
            let descriptor = FetchDescriptor<Habit>(sortBy: [SortDescriptor(\.sortOrder, order: .forward)])
            if let habits = try? context.fetch(descriptor) {
                self.pushSnapshot(habits: habits)
            }
        }
    }

    func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        Task { @MainActor in
            let reply = Self.handleIncomingMessage(
                message,
                in: self.modelContainer?.mainContext
            ) { ctx, now in
                HabitWidgetSync.sync(from: ctx, now: now)
            }
            replyHandler(reply)
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let type = message[HabitWatchConstants.messageTypeKey] as? String
        let mutationData = message[HabitWatchConstants.messageMutationDataKey] as? Data

        guard type == HabitWatchConstants.messageMutation, let mutationData else { return }
        Task { @MainActor in
            _ = self.handleIncomingMutationData(mutationData)
        }
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let type = userInfo[HabitWatchConstants.messageTypeKey] as? String
        let mutationData = userInfo[HabitWatchConstants.messageMutationDataKey] as? Data

        guard type == HabitWatchConstants.messageMutation, let mutationData else { return }
        Task { @MainActor in
            _ = self.handleIncomingMutationData(mutationData)
        }
    }
}
