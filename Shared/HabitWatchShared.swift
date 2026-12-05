import Foundation
import SwiftUI

enum HabitWatchConstants {
    static let snapshotFilename = "watch-habits-snapshot.json"
    static let pendingMutationsFilename = "watch-pending-mutations.json"

    // WatchConnectivity dictionary keys
    static let contextSnapshotKey = "watchSnapshotData"
    static let messageTypeKey = "type"
    static let messageRequestSnapshot = "requestSnapshot"
    static let messageMutation = "toggleMutation"
    static let messageMutationDataKey = "mutationData"
    static let replySnapshotDataKey = "snapshotData"
}

struct WatchHabitRecord: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var colorHex: String
    var targetPerWeek: Int
    var sortOrder: Int
    var completedDates: [String]

    init(
        id: UUID = UUID(),
        name: String,
        colorHex: String = HabitSharedPalette.defaultHex,
        targetPerWeek: Int = 7,
        sortOrder: Int = 0,
        completedDates: [String] = []
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.targetPerWeek = min(max(targetPerWeek, 1), 7)
        self.sortOrder = sortOrder
        self.completedDates = Array(Set(completedDates)).sorted()
    }

    var isDaily: Bool {
        targetPerWeek >= 7
    }

    var accentColor: Color {
        WatchHabitPalette.color(for: colorHex)
    }

    func isCompleted(on dateKey: String) -> Bool {
        completedDates.contains(dateKey)
    }

    mutating func setCompleted(_ isCompleted: Bool, on dateKey: String) {
        var set = Set(completedDates)
        if isCompleted {
            set.insert(dateKey)
        } else {
            set.remove(dateKey)
        }
        completedDates = set.sorted()
    }

    func pruned(
        keepingDaysBefore referenceDate: Date,
        days: Int = HabitWidgetConstants.retentionDaysBeforeToday,
        calendar: Calendar = HabitWidgetCalendar.monday
    ) -> WatchHabitRecord {
        let todayStart = calendar.startOfDay(for: referenceDate)
        guard let cutoffDate = calendar.date(byAdding: .day, value: -max(days, 7), to: todayStart) else {
            return self
        }
        let cutoffKey = HabitWidgetCalendar.dateKey(for: cutoffDate, calendar: calendar)
        let recent = completedDates.filter { $0 >= cutoffKey }
        return WatchHabitRecord(
            id: id,
            name: name,
            colorHex: colorHex,
            targetPerWeek: targetPerWeek,
            sortOrder: sortOrder,
            completedDates: recent
        )
    }

    func currentWeekCount(
        referenceDate: Date = Date(),
        calendar: Calendar = HabitWidgetCalendar.monday
    ) -> Int {
        let weekStart = HabitWidgetCalendar.startOfMondayWeek(for: referenceDate, calendar: calendar)
        let completedSet = Set(completedDates)
        var count = 0
        for offset in 0..<7 {
            if let day = calendar.date(byAdding: .day, value: offset, to: weekStart),
                completedSet.contains(HabitWidgetCalendar.dateKey(for: day, calendar: calendar))
            {
                count += 1
            }
        }
        return count
    }

    func weeklyProgressBadge(
        referenceDate: Date = Date(),
        calendar: Calendar = HabitWidgetCalendar.monday
    ) -> HabitWeeklyBadge? {
        guard !isDaily else { return nil }
        let done = currentWeekCount(referenceDate: referenceDate, calendar: calendar)
        return HabitWeeklyBadge.make(done: done, targetPerWeek: targetPerWeek)
    }

    var asWidgetRecord: WidgetHabitRecord {
        WidgetHabitRecord(
            id: id,
            targetPerWeek: targetPerWeek,
            completedDates: completedDates
        )
    }
}

struct HabitWatchSnapshot: Codable, Equatable, Sendable {
    var version: Int
    var updatedAt: Date
    var habits: [WatchHabitRecord]

    init(version: Int = 1, updatedAt: Date = Date(), habits: [WatchHabitRecord]) {
        self.version = version
        self.updatedAt = updatedAt
        self.habits = habits
    }

    var orderedHabits: [WatchHabitRecord] {
        habits.sorted {
            if $0.sortOrder != $1.sortOrder {
                return $0.sortOrder < $1.sortOrder
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    func summary(
        referenceDate: Date = Date(),
        calendar: Calendar = HabitWidgetCalendar.monday
    ) -> HabitWidgetSummary {
        HabitWidgetSummary.compute(
            from: habits.map(\.asWidgetRecord),
            referenceDate: referenceDate,
            calendar: calendar
        )
    }

    func encodedData() throws -> Data {
        try HabitWatchDateCoding.makeEncoder().encode(self)
    }

    static func decode(from data: Data) -> HabitWatchSnapshot? {
        try? HabitWatchDateCoding.makeDecoder().decode(HabitWatchSnapshot.self, from: data)
    }
}

/// Idempotent habit completion mutation sent from Apple Watch to iPhone.
struct WatchHabitToggleMutation: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var habitID: UUID
    var dateKey: String
    var isCompleted: Bool
    var timestamp: Date

    init(
        id: UUID = UUID(),
        habitID: UUID,
        dateKey: String,
        isCompleted: Bool,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.habitID = habitID
        self.dateKey = dateKey
        self.isCompleted = isCompleted
        self.timestamp = timestamp
    }

    func encodedData() throws -> Data {
        try HabitWatchDateCoding.makeEncoder().encode(self)
    }

    static func decode(from data: Data) -> WatchHabitToggleMutation? {
        try? HabitWatchDateCoding.makeDecoder().decode(WatchHabitToggleMutation.self, from: data)
    }
}

/// ISO-8601 JSON coding preserving millisecond precision while remaining backwards-compatible with whole-second strings.
enum HabitWatchDateCoding {
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let formatted = date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            try container.encode(formatted)
        }
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let fractional = try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
                return fractional
            }
            if let whole = try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: false)) {
                return whole
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO-8601 date string: \(string)"
            )
        }
        return decoder
    }
}

/// Pure-SwiftUI dark-OLED color resolver for watchOS (delegates to `HabitSharedPalette` without UIKit).
enum WatchHabitPalette {
    static func color(for hex: String) -> Color {
        HabitSharedPalette.darkColor(for: hex)
    }
}

enum HabitWatchMerger {
    /// Applies any pending Watch mutations that occurred after `snapshot.updatedAt` so offline or in-flight
    /// wrist check-offs never flicker when an older snapshot arrives.
    static func merge(
        snapshot: HabitWatchSnapshot,
        pendingMutations: [WatchHabitToggleMutation]
    ) -> (mergedSnapshot: HabitWatchSnapshot, remainingPending: [WatchHabitToggleMutation]) {
        let sortedMutations = pendingMutations.sorted { $0.timestamp < $1.timestamp }
        // Keep only mutations newer than the incoming snapshot timestamp
        let unacknowledged = sortedMutations.filter { $0.timestamp > snapshot.updatedAt }

        var habitsByID: [UUID: WatchHabitRecord] = [:]
        var orderedIDs: [UUID] = []
        habitsByID.reserveCapacity(snapshot.habits.count)
        orderedIDs.reserveCapacity(snapshot.habits.count)
        for habit in snapshot.habits {
            if habitsByID[habit.id] == nil {
                orderedIDs.append(habit.id)
            }
            habitsByID[habit.id] = habit
        }

        let validPending = unacknowledged.filter { habitsByID[$0.habitID] != nil }
        guard !validPending.isEmpty else {
            let dedupedSnapshot = HabitWatchSnapshot(
                version: snapshot.version,
                updatedAt: snapshot.updatedAt,
                habits: orderedIDs.compactMap { habitsByID[$0] }
            )
            return (dedupedSnapshot, [])
        }

        for mutation in validPending {
            guard var record = habitsByID[mutation.habitID] else { continue }
            record.setCompleted(mutation.isCompleted, on: mutation.dateKey)
            habitsByID[mutation.habitID] = record
        }

        let mergedHabits = orderedIDs.compactMap { habitsByID[$0] }
        let latestTimestamp = validPending.map(\.timestamp).max() ?? snapshot.updatedAt
        let merged = HabitWatchSnapshot(
            version: snapshot.version,
            updatedAt: max(snapshot.updatedAt, latestTimestamp),
            habits: mergedHabits
        )
        return (merged, validPending)
    }
}

/// Platform-agnostic state & local persistence engine powering `WatchHabitStore` so offline queuing,
/// mutation coalescing, stale-snapshot filtering, and disk recovery are directly unit-testable.
struct WatchHabitStoreEngine: Sendable {
    private(set) var snapshot: HabitWatchSnapshot
    private(set) var pendingMutations: [WatchHabitToggleMutation]
    private(set) var lastSyncedSnapshotAt: Date

    let storageDirectoryURL: URL?

    init(storageDirectoryURL: URL?) {
        self.storageDirectoryURL = storageDirectoryURL

        let cachedSnapshot =
            Self.loadSnapshot(in: storageDirectoryURL)
            ?? HabitWatchSnapshot(updatedAt: .distantPast, habits: [])
        let cachedPending = Self.loadPendingMutations(in: storageDirectoryURL)
        let merged = HabitWatchMerger.merge(snapshot: cachedSnapshot, pendingMutations: cachedPending)

        self.snapshot = merged.mergedSnapshot
        self.pendingMutations = merged.remainingPending
        self.lastSyncedSnapshotAt = cachedSnapshot.updatedAt
    }

    init(previewHabits: [WatchHabitRecord], referenceDate: Date = Date()) {
        self.storageDirectoryURL = nil
        self.snapshot = HabitWatchSnapshot(updatedAt: referenceDate, habits: previewHabits)
        self.pendingMutations = []
        self.lastSyncedSnapshotAt = referenceDate
    }

    var orderedHabits: [WatchHabitRecord] {
        snapshot.orderedHabits
    }

    func summary(
        for date: Date,
        calendar: Calendar = HabitWidgetCalendar.monday
    ) -> HabitWidgetSummary {
        snapshot.summary(referenceDate: date, calendar: calendar)
    }

    mutating func toggleToday(
        habitID: UUID,
        now: Date = Date(),
        calendar: Calendar = HabitWidgetCalendar.monday
    ) -> (newState: Bool, mutation: WatchHabitToggleMutation)? {
        let todayKey = HabitWidgetCalendar.dateKey(for: now, calendar: calendar)
        guard let index = snapshot.habits.firstIndex(where: { $0.id == habitID }) else {
            return nil
        }

        let newState = !snapshot.habits[index].isCompleted(on: todayKey)
        snapshot.habits[index].setCompleted(newState, on: todayKey)
        snapshot.updatedAt = max(snapshot.updatedAt, now)

        let mutation = WatchHabitToggleMutation(
            habitID: habitID,
            dateKey: todayKey,
            isCompleted: newState,
            timestamp: now
        )

        // Replace any older pending mutation for the same habit + day
        pendingMutations.removeAll { $0.habitID == habitID && $0.dateKey == todayKey }
        pendingMutations.append(mutation)

        persistState()
        return (newState, mutation)
    }

    @discardableResult
    mutating func ingestIncomingSnapshotData(_ data: Data) -> Bool {
        guard let incoming = HabitWatchSnapshot.decode(from: data) else { return false }
        // Ignore stale snapshots older than the last authoritative snapshot we already accepted
        if incoming.updatedAt < lastSyncedSnapshotAt {
            return false
        }

        lastSyncedSnapshotAt = incoming.updatedAt
        let merged = HabitWatchMerger.merge(snapshot: incoming, pendingMutations: pendingMutations)
        snapshot = merged.mergedSnapshot
        pendingMutations = merged.remainingPending
        persistState()
        return true
    }

    // MARK: - Local Persistence

    func persistState() {
        guard let dir = storageDirectoryURL else { return }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            HabitsLog.sync.error("Failed to create Watch store directory: \(error.localizedDescription, privacy: .public)")
            return
        }

        var snapshotToSave = snapshot
        snapshotToSave.updatedAt = lastSyncedSnapshotAt
        do {
            let snapshotData = try snapshotToSave.encodedData()
            let fileURL = dir.appendingPathComponent(HabitWatchConstants.snapshotFilename)
            try snapshotData.write(to: fileURL, options: .atomic)
        } catch {
            HabitsLog.sync.error("Failed to persist Watch snapshot: \(error.localizedDescription, privacy: .public)")
        }

        do {
            let pendingData = try HabitWatchDateCoding.makeEncoder().encode(pendingMutations)
            let pendingURL = dir.appendingPathComponent(HabitWatchConstants.pendingMutationsFilename)
            try pendingData.write(to: pendingURL, options: .atomic)
        } catch {
            HabitsLog.sync.error("Failed to persist Watch pending mutations: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func loadSnapshot(in dir: URL?) -> HabitWatchSnapshot? {
        guard let fileURL = dir?.appendingPathComponent(HabitWatchConstants.snapshotFilename),
            FileManager.default.fileExists(atPath: fileURL.path)
        else {
            return nil
        }
        do {
            let data = try Data(contentsOf: fileURL)
            return try HabitWatchDateCoding.makeDecoder().decode(HabitWatchSnapshot.self, from: data)
        } catch {
            HabitsLog.sync.error("Failed to load Watch snapshot: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func loadPendingMutations(in dir: URL?) -> [WatchHabitToggleMutation] {
        guard let fileURL = dir?.appendingPathComponent(HabitWatchConstants.pendingMutationsFilename),
            FileManager.default.fileExists(atPath: fileURL.path)
        else {
            return []
        }
        do {
            let data = try Data(contentsOf: fileURL)
            return try HabitWatchDateCoding.makeDecoder().decode([WatchHabitToggleMutation].self, from: data)
        } catch {
            HabitsLog.sync.error("Failed to load Watch pending mutations: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }
}
