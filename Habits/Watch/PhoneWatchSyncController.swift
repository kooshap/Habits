import Foundation
import SwiftData
import WatchConnectivity
import os

/// Minimal transport seam over `WCSession` mirroring its unannotated Objective-C callback signatures
/// so outbound Watch sync and off-main-thread callback safety can be unit-tested without live WatchConnectivity.
protocol WatchSessionMessaging: AnyObject {
    var activationState: WCSessionActivationState { get }
    var isReachable: Bool { get }
    func updateApplicationContext(_ applicationContext: [String: Any]) throws
    func sendMessage(
        _ message: [String: Any],
        replyHandler: (([String: Any]) -> Void)?,
        errorHandler: ((any Error) -> Void)?
    )
}

extension WCSession: WatchSessionMessaging {}

@MainActor
final class PhoneWatchSyncController: NSObject, WCSessionDelegate {
    static let shared = PhoneWatchSyncController()

    private nonisolated let modelContainerLock = OSAllocatedUnfairLock<ModelContainer?>(initialState: nil)

    private override init() {
        super.init()
    }

    func configure(modelContainer: ModelContainer) {
        guard !HabitRuntime.isRunningTests, WCSession.isSupported() else { return }
        modelContainerLock.withLock { $0 = modelContainer }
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
        let records = habits.sortedCanonically().map { habit in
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
    nonisolated static func applyMutation(
        _ mutation: WatchHabitToggleMutation,
        in context: ModelContext
    ) -> Bool {
        guard HabitCalendar.isValidDateKey(mutation.dateKey) else {
            return false
        }
        let targetID = mutation.habitID
        var descriptor = FetchDescriptor<Habit>(
            predicate: #Predicate<Habit> { $0.id == targetID }
        )
        descriptor.fetchLimit = 1

        let target: Habit
        do {
            guard let found = try context.fetch(descriptor).first else {
                return false
            }
            target = found
        } catch {
            HabitsLog.sync.error(
                "Failed to fetch habit \(targetID.uuidString, privacy: .public) for Watch mutation: \(error.localizedDescription, privacy: .public)"
            )
            return false
        }

        var dates = Set(target.completedDates)
        if mutation.isCompleted {
            dates.insert(mutation.dateKey)
        } else {
            dates.remove(mutation.dateKey)
        }
        target.completedDates = dates.sorted()
        do {
            try context.save()
        } catch {
            HabitsLog.sync.error(
                "Failed to save Watch mutation for habit \(targetID.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            return false
        }
        return true
    }

    nonisolated static func currentSnapshotData(
        in context: ModelContext,
        now: Date = Date(),
        calendar: Calendar = HabitCalendar.monday
    ) -> Data? {
        let descriptor = FetchDescriptor<Habit>()
        do {
            let habits = try context.fetch(descriptor)
            let snapshot = makeWatchSnapshot(from: habits, now: now, calendar: calendar)
            return try snapshot.encodedData()
        } catch {
            HabitsLog.sync.error("Failed to build Watch snapshot: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    nonisolated static func handleIncomingMutationData(
        _ data: Data,
        in context: ModelContext,
        now referenceNow: Date = Date(),
        calendar: Calendar = HabitCalendar.monday,
        onMutationApplied: ((ModelContext, Date) -> Void)? = nil
    ) -> Data? {
        guard let mutation = WatchHabitToggleMutation.decode(from: data) else {
            HabitsLog.sync.error("Received undecodable Watch mutation payload (\(data.count) bytes)")
            return currentSnapshotData(in: context, now: referenceNow, calendar: calendar)
        }

        // Guarantee reply timestamp is strictly newer than the mutation even after millisecond ISO-8601 rounding.
        let effectiveNow = max(referenceNow, mutation.timestamp.addingTimeInterval(0.01))
        if applyMutation(mutation, in: context) {
            onMutationApplied?(context, effectiveNow)
        }
        return currentSnapshotData(in: context, now: effectiveNow, calendar: calendar)
    }

    nonisolated static func handleIncomingMessage(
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

    private nonisolated static func handleParsedIncomingMessage(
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
        guard !HabitRuntime.isRunningTests, WCSession.isSupported() else { return }
        let snapshot = Self.makeWatchSnapshot(from: habits, now: now)
        do {
            let data = try snapshot.encodedData()
            pushEncodedSnapshotData(data)
        } catch {
            HabitsLog.sync.error("Failed to encode Watch snapshot: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Invokes `sendMessage` from a `nonisolated` context so Swift 6 does not infer
    /// `@MainActor` isolation on WatchConnectivity's unannotated Objective-C `errorHandler` block,
    /// which executes on a background delegate queue.
    nonisolated static func pushEncodedSnapshotData(
        _ data: Data,
        using session: any WatchSessionMessaging
    ) {
        guard session.activationState == .activated else { return }

        do {
            try session.updateApplicationContext([
                HabitWatchConstants.contextSnapshotKey: data
            ])
        } catch {
            HabitsLog.sync.error("Failed to update Watch application context: \(error.localizedDescription, privacy: .public)")
        }

        if session.isReachable {
            session.sendMessage(
                [HabitWatchConstants.replySnapshotDataKey: data],
                replyHandler: nil,
                errorHandler: { error in
                    HabitsLog.sync.debug("Reachable Watch snapshot sendMessage failed: \(error.localizedDescription, privacy: .public)")
                }
            )
        }
    }

    private nonisolated func pushEncodedSnapshotData(_ data: Data) {
        guard !HabitRuntime.isRunningTests, WCSession.isSupported() else { return }
        Self.pushEncodedSnapshotData(data, using: WCSession.default)
    }

    private nonisolated func syncWidget(from context: ModelContext, now: Date) {
        let descriptor = FetchDescriptor<Habit>()
        do {
            let habits = try context.fetch(descriptor)
            let snapshot = HabitWidgetSync.makeSnapshot(from: habits, now: now)
            HabitWidgetSync.syncWidget(snapshot: snapshot)
        } catch {
            HabitsLog.widget.error("Failed to refresh widget after Watch mutation: \(error.localizedDescription, privacy: .public)")
        }
    }

    private nonisolated func handleBackgroundMessage(type: String?, mutationData: Data?) -> Data? {
        guard let container = modelContainerLock.withLock({ $0 }) else { return nil }
        let backgroundContext = ModelContext(container)
        return Self.handleParsedIncomingMessage(
            type: type,
            mutationData: mutationData,
            in: backgroundContext
        ) { ctx, effectiveNow in
            self.syncWidget(from: ctx, now: effectiveNow)
        }
    }

    private func pushCurrentSnapshot() {
        guard let container = modelContainerLock.withLock({ $0 }) else { return }
        let descriptor = FetchDescriptor<Habit>()
        do {
            let habits = try container.mainContext.fetch(descriptor)
            pushSnapshot(habits: habits)
        } catch {
            HabitsLog.sync.error("Failed to fetch habits for initial Watch push: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - WCSessionDelegate

    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?
    ) {
        if let error {
            HabitsLog.sync.error("iPhone WCSession activation error: \(error.localizedDescription, privacy: .public)")
        }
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

        if let snapshotData = handleBackgroundMessage(type: type, mutationData: mutationData) {
            replyHandler([HabitWatchConstants.replySnapshotDataKey: snapshotData])
        } else {
            replyHandler([:])
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let type = message[HabitWatchConstants.messageTypeKey] as? String
        let mutationData = message[HabitWatchConstants.messageMutationDataKey] as? Data

        guard type == HabitWatchConstants.messageMutation, let mutationData else { return }
        if let snapshotData = handleBackgroundMessage(type: type, mutationData: mutationData) {
            pushEncodedSnapshotData(snapshotData)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let type = userInfo[HabitWatchConstants.messageTypeKey] as? String
        let mutationData = userInfo[HabitWatchConstants.messageMutationDataKey] as? Data

        guard type == HabitWatchConstants.messageMutation, let mutationData else { return }
        if let snapshotData = handleBackgroundMessage(type: type, mutationData: mutationData) {
            pushEncodedSnapshotData(snapshotData)
        }
    }
}
