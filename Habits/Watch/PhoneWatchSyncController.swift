import Foundation
import SwiftData
import WatchConnectivity

@MainActor
final class PhoneWatchSyncController: NSObject, WCSessionDelegate {
    static let shared = PhoneWatchSyncController()

    private var modelContainer: ModelContainer?

    private nonisolated static var isRunningTests: Bool {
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

    nonisolated static func makeWatchSnapshot(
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
            let target = habits.first(where: { $0.id == mutation.habitID })
        else {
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

    static func currentSnapshotData(
        in context: ModelContext,
        now: Date = Date(),
        calendar: Calendar = HabitCalendar.monday
    ) -> Data? {
        let descriptor = FetchDescriptor<Habit>()
        guard let habits = try? context.fetch(descriptor) else { return nil }
        let snapshot = makeWatchSnapshot(from: habits, now: now, calendar: calendar)
        return try? snapshot.encodedData()
    }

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

    static func handleIncomingMessage(
        _ message: [String: Any],
        in context: ModelContext?,
        now: Date = Date(),
        calendar: Calendar = HabitCalendar.monday,
        onMutationApplied: ((ModelContext, Date) -> Void)? = nil
    ) -> [String: Any] {
        let type = message[HabitWatchConstants.messageTypeKey] as? String
        let mutationData = message[HabitWatchConstants.messageMutationDataKey] as? Data
        guard
            let snapshotData = handleParsedIncomingMessage(
                type: type,
                mutationData: mutationData,
                in: context,
                now: now,
                calendar: calendar,
                onMutationApplied: onMutationApplied
            )
        else {
            return [:]
        }
        return [HabitWatchConstants.replySnapshotDataKey: snapshotData]
    }

    private static func handleParsedIncomingMessage(
        type: String?,
        mutationData: Data?,
        in context: ModelContext?,
        now: Date = Date(),
        calendar: Calendar = HabitCalendar.monday,
        onMutationApplied: ((ModelContext, Date) -> Void)? = nil
    ) -> Data? {
        guard let context else { return nil }

        if type == HabitWatchConstants.messageMutation, let mutationData {
            return handleIncomingMutationData(
                mutationData,
                in: context,
                now: now,
                calendar: calendar,
                onMutationApplied: onMutationApplied
            )
        } else if type == HabitWatchConstants.messageRequestSnapshot {
            return currentSnapshotData(in: context, now: now, calendar: calendar)
        } else {
            return nil
        }
    }

    // MARK: - Outbound Sync to Apple Watch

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

    private func handleIncomingMutationData(_ data: Data) -> Data? {
        guard let context = modelContainer?.mainContext else { return nil }
        return Self.handleIncomingMutationData(data, in: context) { ctx, now in
            HabitWidgetSync.sync(from: ctx, now: now)
        }
    }

    private func handleParsedIncomingMessage(type: String?, mutationData: Data?) -> Data? {
        Self.handleParsedIncomingMessage(
            type: type,
            mutationData: mutationData,
            in: modelContainer?.mainContext
        ) { ctx, now in
            HabitWidgetSync.sync(from: ctx, now: now)
        }
    }

    private func pushCurrentSnapshot() {
        guard let context = modelContainer?.mainContext else { return }
        let descriptor = FetchDescriptor<Habit>()
        if let habits = try? context.fetch(descriptor) {
            pushSnapshot(habits: habits)
        }
    }

    // MARK: - WCSessionDelegate

    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?
    ) {
        guard activationState == .activated else { return }
        Task { @MainActor in
            self.pushCurrentSnapshot()
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        guard session.activationState == .activated else { return }
        Task { @MainActor in
            self.pushCurrentSnapshot()
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        let type = message[HabitWatchConstants.messageTypeKey] as? String
        let mutationData = message[HabitWatchConstants.messageMutationDataKey] as? Data

        let snapshotData: Data?
        if Thread.isMainThread {
            snapshotData = MainActor.assumeIsolated {
                self.handleParsedIncomingMessage(type: type, mutationData: mutationData)
            }
        } else {
            snapshotData = DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    self.handleParsedIncomingMessage(type: type, mutationData: mutationData)
                }
            }
        }

        if let snapshotData {
            replyHandler([HabitWatchConstants.replySnapshotDataKey: snapshotData])
        } else {
            replyHandler([:])
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let type = message[HabitWatchConstants.messageTypeKey] as? String
        let mutationData = message[HabitWatchConstants.messageMutationDataKey] as? Data

        guard type == HabitWatchConstants.messageMutation, let mutationData else { return }
        Task { @MainActor in
            _ = self.handleIncomingMutationData(mutationData)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let type = userInfo[HabitWatchConstants.messageTypeKey] as? String
        let mutationData = userInfo[HabitWatchConstants.messageMutationDataKey] as? Data

        guard type == HabitWatchConstants.messageMutation, let mutationData else { return }
        Task { @MainActor in
            _ = self.handleIncomingMutationData(mutationData)
        }
    }
}
