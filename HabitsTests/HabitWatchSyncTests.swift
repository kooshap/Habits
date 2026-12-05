import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
import WatchConnectivity
import os

@testable import Habits

@Suite("Apple Watch Sync & Shared Models")
struct HabitWatchSyncTests {
    private let cal = TestCalendar.mondayUTC

    @Test("makeWatchSnapshot preserves fixed sortOrder, prunes old dates, and matches widget summary")
    func makeWatchSnapshotPreservesOrderAndPrunes() throws {
        let now = TestCalendar.date(2026, 11, 22, hour: 10, minute: 0)

        let second = Habit(
            name: "Read",
            colorHex: "#D9822B",
            targetPerWeek: 7,
            sortOrder: 2,
            createdAt: Date(timeIntervalSince1970: 2_000),
            completedDates: [
                "2026-10-01", // Pruned (>14 days old)
                "2026-11-08", // Retained (14 days ago)
                "2026-11-22" // Today
            ]
        )
        let first = Habit(
            name: "Cold shower",
            colorHex: "#2563EB",
            targetPerWeek: 4,
            sortOrder: 0,
            createdAt: Date(timeIntervalSince1970: 1_000),
            completedDates: ["2026-11-18", "2026-11-20"]
        )

        let snapshot = PhoneWatchSyncController.makeWatchSnapshot(
            from: [second, first],
            now: now,
            calendar: cal
        )

        #expect(snapshot.habits.count == 2)
        #expect(snapshot.habits[0].id == first.id)
        #expect(snapshot.habits[0].name == "Cold shower")
        #expect(snapshot.habits[0].colorHex == "#2563EB")
        #expect(snapshot.habits[0].targetPerWeek == 4)
        #expect(snapshot.habits[0].completedDates == ["2026-11-18", "2026-11-20"])

        #expect(snapshot.habits[1].id == second.id)
        #expect(snapshot.habits[1].name == "Read")
        #expect(snapshot.habits[1].completedDates == ["2026-11-08", "2026-11-22"])

        // Summary matches 1/2 completed today (Read done today; Cold shower 2/4 wk still open)
        let summary = snapshot.summary(referenceDate: now, calendar: cal)
        #expect(summary == HabitWidgetSummary(completed: 1, total: 2))

        // Round-trip JSON encoding/decoding
        let encoded = try snapshot.encodedData()
        let decoded = HabitWatchSnapshot.decode(from: encoded)
        #expect(decoded == snapshot)
    }

    @Test("weeklyProgressBadge formats flexible weekly habits and returns nil for daily habits")
    func weeklyProgressBadgeFormatting() {
        let sunday = TestCalendar.date(2026, 11, 22) // Mon–Sun week starts 2026-11-16

        let daily = WatchHabitRecord(name: "Meditate", targetPerWeek: 7, completedDates: ["2026-11-22"])
        #expect(daily.weeklyProgressBadge(referenceDate: sunday, calendar: cal) == nil)

        let openWeekly = WatchHabitRecord(
            name: "Exercise",
            targetPerWeek: 4,
            completedDates: ["2026-11-16", "2026-11-19"]
        )
        let openBadge = openWeekly.weeklyProgressBadge(referenceDate: sunday, calendar: cal)
        #expect(openBadge?.text == "2/4 wk")
        #expect(openBadge?.isGoalMet == false)

        let metWeekly = WatchHabitRecord(
            name: "Exercise",
            targetPerWeek: 3,
            completedDates: ["2026-11-16", "2026-11-18", "2026-11-21"]
        )
        let metBadge = metWeekly.weeklyProgressBadge(referenceDate: sunday, calendar: cal)
        #expect(metBadge?.text == "3/3 wk ✓")
        #expect(metBadge?.isGoalMet == true)
    }

    @Test("HabitWatchMerger preserves unacknowledged offline Watch toggles and drops acknowledged ones")
    func offlineMutationMerging() {
        let habitA = UUID()
        let habitB = UUID()
        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)
        let t3 = Date(timeIntervalSince1970: 3_000)

        let stalePhoneSnapshot = HabitWatchSnapshot(
            updatedAt: t2,
            habits: [
                WatchHabitRecord(id: habitA, name: "Cold shower", sortOrder: 0, completedDates: ["2026-11-22"]),
                WatchHabitRecord(id: habitB, name: "Read", sortOrder: 1, completedDates: [])
            ]
        )

        // Mutation at t1 (older than snapshot t2) -> already reflected/superseded, should be dropped
        let olderMutation = WatchHabitToggleMutation(
            habitID: habitA,
            dateKey: "2026-11-22",
            isCompleted: false,
            timestamp: t1
        )
        // Mutation at t3 (newer than snapshot t2) -> offline check-off on Watch, must be preserved!
        let newerOfflineMutation = WatchHabitToggleMutation(
            habitID: habitB,
            dateKey: "2026-11-22",
            isCompleted: true,
            timestamp: t3
        )

        let result = HabitWatchMerger.merge(
            snapshot: stalePhoneSnapshot,
            pendingMutations: [olderMutation, newerOfflineMutation]
        )

        #expect(result.remainingPending == [newerOfflineMutation])
        #expect(result.mergedSnapshot.updatedAt == t3)
        #expect(result.mergedSnapshot.habits[0].isCompleted(on: "2026-11-22") == true)
        #expect(result.mergedSnapshot.habits[1].isCompleted(on: "2026-11-22") == true)
    }

    @Test("applyMutation updates SwiftData idempotently on iPhone")
    @MainActor
    func applyMutationIdempotentInSwiftData() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Habit.self, configurations: config)
        let context = container.mainContext

        let habit = Habit(name: "Cold shower", completedDates: ["2026-11-21"])
        context.insert(habit)
        try context.save()

        let checkToday = WatchHabitToggleMutation(
            habitID: habit.id,
            dateKey: "2026-11-22",
            isCompleted: true
        )

        // First delivery checks off 2026-11-22
        #expect(PhoneWatchSyncController.applyMutation(checkToday, in: context) == true)
        #expect(habit.completedDates == ["2026-11-21", "2026-11-22"])

        // Duplicate delivery is idempotent (does NOT uncheck)
        #expect(PhoneWatchSyncController.applyMutation(checkToday, in: context) == true)
        #expect(habit.completedDates == ["2026-11-21", "2026-11-22"])

        // Explicit uncheck removes 2026-11-22 cleanly
        let uncheckToday = WatchHabitToggleMutation(
            habitID: habit.id,
            dateKey: "2026-11-22",
            isCompleted: false
        )
        #expect(PhoneWatchSyncController.applyMutation(uncheckToday, in: context) == true)
        #expect(habit.completedDates == ["2026-11-21"])

        // Unchecking a date not currently checked is an idempotent no-op
        #expect(PhoneWatchSyncController.applyMutation(uncheckToday, in: context) == true)
        #expect(habit.completedDates == ["2026-11-21"])

        // Unknown habitID returns false without modifying existing habits
        let unknownHabit = WatchHabitToggleMutation(
            habitID: UUID(),
            dateKey: "2026-11-22",
            isCompleted: true
        )
        #expect(PhoneWatchSyncController.applyMutation(unknownHabit, in: context) == false)
        #expect(habit.completedDates == ["2026-11-21"])

        // Malformed or calendar-invalid dateKey returns false without mutating completedDates
        for badKey in ["", "not-a-date", "2026-02-31", "0000-00-00"] {
            let badMutation = WatchHabitToggleMutation(habitID: habit.id, dateKey: badKey, isCompleted: true)
            #expect(PhoneWatchSyncController.applyMutation(badMutation, in: context) == false)
        }
        #expect(habit.completedDates == ["2026-11-21"])
    }

    @Test("WatchHabitRecord invariants, WatchHabitPalette hex parsing, and JSON codec handle edge and bad-weather inputs")
    func watchRecordPaletteAndCodecEdgeCases() throws {
        var record = WatchHabitRecord(
            name: "Swim",
            colorHex: "#0891B2",
            targetPerWeek: 99,
            sortOrder: 1,
            completedDates: ["2026-11-22", "2026-11-07", "2026-11-08", "2026-11-22"]
        )
        #expect(record.targetPerWeek == 7)
        #expect(record.isDaily)
        #expect(record.completedDates == ["2026-11-07", "2026-11-08", "2026-11-22"])
        #expect(WatchHabitRecord(name: "Low", targetPerWeek: 0).targetPerWeek == 1)

        // Exact 14-day boundary drops 15d ago ("2026-11-07") and keeps 14d ago ("2026-11-08")
        let ref = TestCalendar.date(2026, 11, 22)
        let pruned14 = record.pruned(keepingDaysBefore: ref, calendar: cal)
        #expect(pruned14.completedDates == ["2026-11-08", "2026-11-22"])
        // Minimum 7-day floor when days < 7
        let prunedFloor = WatchHabitRecord(
            name: "Floor",
            completedDates: ["2026-11-14", "2026-11-15", "2026-11-22"]
        ).pruned(keepingDaysBefore: ref, days: 2, calendar: cal)
        #expect(prunedFloor.completedDates == ["2026-11-15", "2026-11-22"])

        record.setCompleted(false, on: "2026-11-08")
        record.setCompleted(true, on: "2026-11-20")
        #expect(record.completedDates == ["2026-11-07", "2026-11-20", "2026-11-22"])
        #expect(record.asWidgetRecord.targetPerWeek == 7)
        #expect(record.asWidgetRecord.completedDates == record.completedDates)

        // WatchHabitPalette: dark Slate match, valid hex, and Cobalt fallback for invalid & 6-char non-hex
        func rgb(_ color: Color) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
            var r: CGFloat = 0
            var g: CGFloat = 0
            var b: CGFloat = 0
            var a: CGFloat = 0
            UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
            return (r, g, b)
        }
        let slate = rgb(WatchHabitPalette.color(for: "  #52525b "))
        #expect(abs(slate.r - 0.58) < 0.01 && abs(slate.g - 0.64) < 0.01 && abs(slate.b - 0.72) < 0.01)

        for invalid in ["", "#123", "#GGGGGG", "#12G456"] {
            let fallback = rgb(WatchHabitPalette.color(for: invalid))
            #expect(abs(fallback.r - 0.15) < 0.01 && abs(fallback.g - 0.39) < 0.01 && abs(fallback.b - 0.92) < 0.01)
        }

        // Millisecond round-trip on WatchHabitToggleMutation + legacy whole-second ISO-8601 backwards compatibility
        let fractionalDate = TestCalendar.date(2026, 11, 22, hour: 10, minute: 0).addingTimeInterval(0.850)
        let mutation = WatchHabitToggleMutation(
            habitID: record.id,
            dateKey: "2026-11-22",
            isCompleted: true,
            timestamp: fractionalDate
        )
        let encodedMutation = try mutation.encodedData()
        let encodedString = String(decoding: encodedMutation, as: UTF8.self)
        #expect(encodedString.contains("2026-11-22T10:00:00.850Z"))
        let decodedMutation = try #require(WatchHabitToggleMutation.decode(from: encodedMutation))
        #expect(decodedMutation.id == mutation.id)
        #expect(decodedMutation.habitID == mutation.habitID)
        #expect(decodedMutation.dateKey == mutation.dateKey)
        #expect(decodedMutation.isCompleted == mutation.isCompleted)
        #expect(abs(decodedMutation.timestamp.timeIntervalSince(mutation.timestamp)) < 0.000_001)

        let legacySnapshotJSON = Data(#"{"habits":[],"updatedAt":"2026-11-22T10:00:00Z","version":1}"#.utf8)
        let legacyDecoded = HabitWatchSnapshot.decode(from: legacySnapshotJSON)
        #expect(legacyDecoded != nil)
        #expect(legacyDecoded?.habits.isEmpty == true)

        // Corrupt/empty payloads return nil safely
        for corrupt in [Data(), Data("not-json".utf8), Data("{}".utf8)] {
            #expect(HabitWatchSnapshot.decode(from: corrupt) == nil)
            #expect(WatchHabitToggleMutation.decode(from: corrupt) == nil)
        }

        // makeWatchSnapshot empty list & equal sortOrder tie-break by createdAt
        #expect(PhoneWatchSyncController.makeWatchSnapshot(from: [], now: ref, calendar: cal).habits.isEmpty)
        let older = Habit(name: "Older", sortOrder: 0, createdAt: Date(timeIntervalSince1970: 100))
        let newer = Habit(name: "Newer", sortOrder: 0, createdAt: Date(timeIntervalSince1970: 200))
        let tied = PhoneWatchSyncController.makeWatchSnapshot(from: [newer, older], now: ref, calendar: cal)
        #expect(tied.habits.map(\.id) == [older.id, newer.id])
    }

    @Test("HabitWatchMerger handles out-of-order replay, timestamp equality, deleted habits, and duplicate snapshot IDs")
    func mergerEdgeAndBadWeatherCases() {
        let idA = UUID()
        let idB = UUID()
        let deletedID = UUID()
        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)
        let t3 = Date(timeIntervalSince1970: 3_000)

        let snapshot = HabitWatchSnapshot(
            updatedAt: t1,
            habits: [
                WatchHabitRecord(id: idA, name: "Read", sortOrder: 0, completedDates: []),
                // Duplicate ID in corrupted snapshot should not crash and latest record wins without duplicating
                WatchHabitRecord(id: idA, name: "Read", sortOrder: 0, completedDates: ["2026-11-21"]),
                WatchHabitRecord(id: idB, name: "Walk", sortOrder: 1, completedDates: [])
            ]
        )

        // Unsorted mutations: t3 (uncheck) passed BEFORE t2 (check) -> chronological replay leaves unchecked!
        let mLaterFalse = WatchHabitToggleMutation(habitID: idA, dateKey: "2026-11-22", isCompleted: false, timestamp: t3)
        let mEarlierTrue = WatchHabitToggleMutation(habitID: idA, dateKey: "2026-11-22", isCompleted: true, timestamp: t2)
        // Exact equality with snapshot.updatedAt -> considered acknowledged and dropped
        let mEqualBoundary = WatchHabitToggleMutation(habitID: idB, dateKey: "2026-11-22", isCompleted: true, timestamp: t1)
        // Orphan mutation for a habit deleted on iPhone -> dropped cleanly
        let mDeleted = WatchHabitToggleMutation(habitID: deletedID, dateKey: "2026-11-22", isCompleted: true, timestamp: t3)

        let result = HabitWatchMerger.merge(
            snapshot: snapshot,
            pendingMutations: [mLaterFalse, mEarlierTrue, mEqualBoundary, mDeleted]
        )

        #expect(result.mergedSnapshot.habits.count == 2)
        #expect(result.mergedSnapshot.habits.map(\.id) == [idA, idB])
        #expect(result.mergedSnapshot.habits[0].completedDates == ["2026-11-21"])
        #expect(result.mergedSnapshot.habits[1].completedDates.isEmpty)
        #expect(result.remainingPending == [mEarlierTrue, mLaterFalse])

        // Empty snapshot (all habits deleted on iPhone) drops all pending mutations cleanly
        let cleared = HabitWatchMerger.merge(
            snapshot: HabitWatchSnapshot(updatedAt: t2, habits: []),
            pendingMutations: [mLaterFalse]
        )
        #expect(cleared.mergedSnapshot.habits.isEmpty)
        #expect(cleared.remainingPending.isEmpty)
    }

    // MARK: - Phase 2: WatchHabitStoreEngine & PhoneWatchSyncController Message Routing

    @Test("WatchHabitStoreEngine coalesces offline toggles, survives relaunch on disk, and recovers from corrupt files")
    func watchStoreEngineOfflinePersistenceAndRecovery() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-engine-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let idA = UUID()
        let idB = UUID()
        let baseTime = TestCalendar.date(2026, 11, 22, hour: 9, minute: 0)
        let initialSnapshot = HabitWatchSnapshot(
            updatedAt: baseTime,
            habits: [
                WatchHabitRecord(id: idB, name: "zeta", sortOrder: 0, completedDates: []),
                WatchHabitRecord(id: idA, name: "Alpha", sortOrder: 0, completedDates: [])
            ]
        )

        var engine = WatchHabitStoreEngine(storageDirectoryURL: tempDir)
        #expect(engine.ingestIncomingSnapshotData(try initialSnapshot.encodedData()) == true)
        // Equal sortOrder tie-breaks case-insensitively by name on Watch
        #expect(engine.orderedHabits.map(\.id) == [idA, idB])

        // Unknown habitID returns nil without queuing mutations
        #expect(engine.toggleToday(habitID: UUID(), now: baseTime.addingTimeInterval(10), calendar: cal) == nil)
        #expect(engine.pendingMutations.isEmpty)

        // Rapid offline toggle ON -> OFF -> ON coalesces into a single pending mutation for (idA, today)
        let tToggle1 = baseTime.addingTimeInterval(60)
        let tToggle2 = baseTime.addingTimeInterval(65)
        let tToggle3 = baseTime.addingTimeInterval(70)
        #expect(engine.toggleToday(habitID: idA, now: tToggle1, calendar: cal)?.newState == true)
        #expect(engine.toggleToday(habitID: idA, now: tToggle2, calendar: cal)?.newState == false)
        #expect(engine.toggleToday(habitID: idA, now: tToggle3, calendar: cal)?.newState == true)
        #expect(engine.pendingMutations.count == 1)
        #expect(engine.pendingMutations[0].isCompleted == true)
        #expect(engine.pendingMutations[0].timestamp == tToggle3)

        // Simulate Watch app termination & relaunch while still offline: pending mutation MUST survive!
        let relaunched = WatchHabitStoreEngine(storageDirectoryURL: tempDir)
        #expect(relaunched.pendingMutations.count == 1)
        #expect(relaunched.pendingMutations[0].habitID == idA)
        #expect(relaunched.pendingMutations[0].isCompleted == true)
        #expect(relaunched.snapshot.habits.first { $0.id == idA }?.isCompleted(on: "2026-11-22") == true)
        #expect(relaunched.lastSyncedSnapshotAt == baseTime)

        // Corrupt files on disk recover gracefully to empty store without crashing
        let corruptDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-corrupt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: corruptDir) }
        try FileManager.default.createDirectory(at: corruptDir, withIntermediateDirectories: true)
        try Data("corrupt-snapshot".utf8).write(to: corruptDir.appendingPathComponent(HabitWatchConstants.snapshotFilename))
        try Data("corrupt-pending".utf8).write(to: corruptDir.appendingPathComponent(HabitWatchConstants.pendingMutationsFilename))

        let recovered = WatchHabitStoreEngine(storageDirectoryURL: corruptDir)
        #expect(recovered.snapshot.habits.isEmpty)
        #expect(recovered.pendingMutations.isEmpty)
    }

    @Test("WatchHabitStoreEngine rejects stale snapshots even with pending mutations and accepts full deletion from iPhone")
    func watchStoreEngineStaleRejectionAndEmptySync() throws {
        let idA = UUID()
        let idB = UUID()
        let tBase = TestCalendar.date(2026, 11, 22, hour: 10, minute: 0)
        let t100 = tBase.addingTimeInterval(100)
        let t200 = tBase.addingTimeInterval(200)
        let t250 = tBase.addingTimeInterval(250)
        let t300 = tBase.addingTimeInterval(300)

        var engine = WatchHabitStoreEngine(storageDirectoryURL: nil)

        // Accept authoritative snapshot at t200 (Habit A already completed on iPhone)
        let snapshot200 = HabitWatchSnapshot(
            updatedAt: t200,
            habits: [
                WatchHabitRecord(id: idA, name: "Read", sortOrder: 0, completedDates: ["2026-11-22"]),
                WatchHabitRecord(id: idB, name: "Walk", sortOrder: 1, completedDates: [])
            ]
        )
        #expect(engine.ingestIncomingSnapshotData(try snapshot200.encodedData()) == true)

        // Watch toggles Habit B offline at t250
        _ = engine.toggleToday(habitID: idB, now: t250, calendar: cal)
        #expect(engine.pendingMutations.count == 1)

        // Out-of-order stale snapshot from t100 (where Habit A was NOT completed) arrives while pendingMutations is non-empty -> MUST BE IGNORED
        let stale100 = HabitWatchSnapshot(
            updatedAt: t100,
            habits: [
                WatchHabitRecord(id: idA, name: "Read", sortOrder: 0, completedDates: []),
                WatchHabitRecord(id: idB, name: "Walk", sortOrder: 1, completedDates: [])
            ]
        )
        #expect(engine.ingestIncomingSnapshotData(try stale100.encodedData()) == false)
        #expect(engine.snapshot.habits.first { $0.id == idA }?.isCompleted(on: "2026-11-22") == true)
        #expect(engine.snapshot.habits.first { $0.id == idB }?.isCompleted(on: "2026-11-22") == true)

        // Corrupt incoming data is ignored safely
        #expect(engine.ingestIncomingSnapshotData(Data("bad".utf8)) == false)

        // Newer snapshot from iPhone at t300 with all habits deleted clears Watch store & pending queue
        let deletedAll = HabitWatchSnapshot(updatedAt: t300, habits: [])
        #expect(engine.ingestIncomingSnapshotData(try deletedAll.encodedData()) == true)
        #expect(engine.snapshot.habits.isEmpty)
        #expect(engine.pendingMutations.isEmpty)
    }

    @Test("PhoneWatchSyncController message routing and sub-second Watch->iPhone->Watch round-trip acknowledge mutations cleanly")
    @MainActor
    func phoneMessageRoutingAndSubSecondRoundTrip() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext

        let habit = Habit(name: "Cold shower", sortOrder: 0, completedDates: [])
        context.insert(habit)
        try context.save()

        // 1. Nil context or unknown message type returns empty reply safely
        #expect(PhoneWatchSyncController.handleIncomingMessage([:], in: nil).isEmpty)
        #expect(
            PhoneWatchSyncController.handleIncomingMessage(
                [HabitWatchConstants.messageTypeKey: "unknownType"],
                in: context
            ).isEmpty
        )

        // 2. requestSnapshot returns current SwiftData state
        let tBase = TestCalendar.date(2026, 11, 22, hour: 10, minute: 0)
        let initialReply = PhoneWatchSyncController.handleIncomingMessage(
            [HabitWatchConstants.messageTypeKey: HabitWatchConstants.messageRequestSnapshot],
            in: context,
            now: tBase,
            calendar: cal
        )
        let initialData = try #require(initialReply[HabitWatchConstants.replySnapshotDataKey] as? Data)

        var watchEngine = WatchHabitStoreEngine(storageDirectoryURL: nil)
        #expect(watchEngine.ingestIncomingSnapshotData(initialData) == true)
        #expect(watchEngine.snapshot.habits.count == 1)

        // 3. Watch toggles with a realistic sub-second timestamp (.850) and sends to iPhone within the same second (.900)
        let watchTapTime = tBase.addingTimeInterval(5.850)
        let phoneReceiveTime = tBase.addingTimeInterval(5.900)
        let rawToggleResult = watchEngine.toggleToday(habitID: habit.id, now: watchTapTime, calendar: cal)
        let toggleResult = try #require(rawToggleResult)
        #expect(watchEngine.pendingMutations.count == 1)

        var widgetSyncCount = 0
        let mutationReply = PhoneWatchSyncController.handleIncomingMessage(
            [
                HabitWatchConstants.messageTypeKey: HabitWatchConstants.messageMutation,
                HabitWatchConstants.messageMutationDataKey: try toggleResult.mutation.encodedData()
            ],
            in: context,
            now: phoneReceiveTime,
            calendar: cal,
            onMutationApplied: { _, _ in widgetSyncCount += 1 }
        )

        #expect(widgetSyncCount == 1)
        #expect(habit.completedDates == ["2026-11-22"])
        let replyData = try #require(mutationReply[HabitWatchConstants.replySnapshotDataKey] as? Data)

        // Watch ingests iPhone's reply -> millisecond precision ensures mutation is acknowledged and cleared!
        #expect(watchEngine.ingestIncomingSnapshotData(replyData) == true)
        #expect(watchEngine.pendingMutations.isEmpty)
        #expect(watchEngine.snapshot.habits[0].isCompleted(on: "2026-11-22") == true)

        // 4. Corrupt mutationData does not mutate SwiftData and falls back to returning current snapshot
        widgetSyncCount = 0
        let corruptReply = PhoneWatchSyncController.handleIncomingMessage(
            [
                HabitWatchConstants.messageTypeKey: HabitWatchConstants.messageMutation,
                HabitWatchConstants.messageMutationDataKey: Data("corrupt".utf8)
            ],
            in: context,
            now: phoneReceiveTime.addingTimeInterval(10),
            calendar: cal,
            onMutationApplied: { _, _ in widgetSyncCount += 1 }
        )
        #expect(widgetSyncCount == 0)
        let fallbackData = try #require(corruptReply[HabitWatchConstants.replySnapshotDataKey] as? Data)
        #expect(HabitWatchSnapshot.decode(from: fallbackData)?.habits[0].completedDates == ["2026-11-22"])
    }

    @Test("PhoneWatchSyncController processes incoming mutations on a background ModelContext without touching MainActor")
    func backgroundModelContextMutationRouting() async throws {
        let container = try await makeInMemoryContainer()
        let habitID = UUID()
        try await MainActor.run {
            let habit = Habit(id: habitID, name: "Meditate", sortOrder: 0, completedDates: [])
            container.mainContext.insert(habit)
            try container.mainContext.save()
        }

        let now = TestCalendar.date(2026, 11, 22, hour: 11, minute: 0)
        let mutation = WatchHabitToggleMutation(
            habitID: habitID,
            dateKey: "2026-11-22",
            isCompleted: true,
            timestamp: now
        )
        let mutationData = try mutation.encodedData()
        let testCal = cal

        let replyData: Data? = await Task.detached {
            let backgroundContext = ModelContext(container)
            let reply = PhoneWatchSyncController.handleIncomingMessage(
                [
                    HabitWatchConstants.messageTypeKey: HabitWatchConstants.messageMutation,
                    HabitWatchConstants.messageMutationDataKey: mutationData
                ],
                in: backgroundContext,
                now: now,
                calendar: testCal
            )
            return reply[HabitWatchConstants.replySnapshotDataKey] as? Data
        }.value

        let data = try #require(replyData)
        let snapshot = try #require(HabitWatchSnapshot.decode(from: data))
        #expect(snapshot.habits.count == 1)
        #expect(snapshot.habits[0].id == habitID)
        #expect(snapshot.habits[0].completedDates == ["2026-11-22"])

        let persistedDates: [String] = try await MainActor.run {
            let freshContext = ModelContext(container)
            let fetched = try freshContext.fetch(FetchDescriptor<Habit>())
            return fetched.first { $0.id == habitID }?.completedDates ?? []
        }
        #expect(persistedDates == ["2026-11-22"])
    }

    @Test("HabitWatchSnapshot.orderedHabits sorts by sortOrder and tie-breaks case-insensitively by name")
    func snapshotOrderedHabitsMatchesEngine() {
        let h1 = WatchHabitRecord(name: "zeta", sortOrder: 1)
        let h2 = WatchHabitRecord(name: "Alpha", sortOrder: 1)
        let h3 = WatchHabitRecord(name: "First", sortOrder: 0)
        let snapshot = HabitWatchSnapshot(updatedAt: TestCalendar.date(2026, 11, 22), habits: [h1, h2, h3])

        #expect(snapshot.orderedHabits.map(\.id) == [h3.id, h2.id, h1.id])

        let engine = WatchHabitStoreEngine(previewHabits: [h1, h2, h3], referenceDate: snapshot.updatedAt)
        #expect(engine.orderedHabits == snapshot.orderedHabits)
    }

    @Test("pushEncodedSnapshotData invokes sendMessage errorHandler safely on a background queue under Swift 6")
    @MainActor
    func pushEncodedSnapshotDataBackgroundCallbackSafety() async throws {
        let payloadData = try HabitWatchSnapshot(
            updatedAt: TestCalendar.date(2026, 11, 22),
            habits: [WatchHabitRecord(name: "Read", sortOrder: 0)]
        ).encodedData()

        // 1. Inactive session is a safe no-op
        let inactiveSession = MockWatchSession(activationState: .notActivated, isReachable: true)
        PhoneWatchSyncController.pushEncodedSnapshotData(payloadData, using: inactiveSession)
        #expect(inactiveSession.updatedContextData == nil)
        #expect(inactiveSession.sentMessageData == nil)

        // 2. Active but unreachable session updates applicationContext only
        let unreachableSession = MockWatchSession(activationState: .activated, isReachable: false)
        PhoneWatchSyncController.pushEncodedSnapshotData(payloadData, using: unreachableSession)
        #expect(unreachableSession.updatedContextData == payloadData)
        #expect(unreachableSession.sentMessageData == nil)

        // 3. Active and reachable session delivers context + sendMessage and tolerates background errorHandler execution
        let reachableSession = MockWatchSession(activationState: .activated, isReachable: true)
        let ranOffMainThread: Bool = await withCheckedContinuation { continuation in
            reachableSession.onSendMessage = { errorHandler in
                DispatchQueue.global(qos: .userInitiated).async {
                    let isBackground = !Thread.isMainThread
                    errorHandler?(NSError(domain: WCErrorDomain, code: WCError.Code.notReachable.rawValue))
                    continuation.resume(returning: isBackground)
                }
            }
            PhoneWatchSyncController.pushEncodedSnapshotData(payloadData, using: reachableSession)
        }

        #expect(ranOffMainThread == true)
        #expect(reachableSession.updatedContextData == payloadData)
        #expect(reachableSession.sentMessageData == payloadData)
    }
}

private final class MockWatchSession: WatchSessionMessaging {
    let activationState: WCSessionActivationState
    let isReachable: Bool
    private let stateLock = OSAllocatedUnfairLock<(contextData: Data?, messageData: Data?)>(
        initialState: (nil, nil)
    )
    var onSendMessage: ((((any Error) -> Void)?) -> Void)?

    init(activationState: WCSessionActivationState, isReachable: Bool) {
        self.activationState = activationState
        self.isReachable = isReachable
    }

    var updatedContextData: Data? {
        stateLock.withLock { $0.contextData }
    }

    var sentMessageData: Data? {
        stateLock.withLock { $0.messageData }
    }

    func updateApplicationContext(_ applicationContext: [String: Any]) throws {
        let data = applicationContext[HabitWatchConstants.contextSnapshotKey] as? Data
        stateLock.withLock { $0.contextData = data }
    }

    func sendMessage(
        _ message: [String: Any],
        replyHandler: (([String: Any]) -> Void)?,
        errorHandler: ((any Error) -> Void)?
    ) {
        let data = message[HabitWatchConstants.replySnapshotDataKey] as? Data
        stateLock.withLock { $0.messageData = data }
        onSendMessage?(errorHandler)
    }
}
