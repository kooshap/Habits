import Foundation
import Testing
@testable import Habits

@Suite("Lock Screen Progress Ring Widget")
struct HabitWidgetTests {
    private let cal = TestCalendar.mondayUTC

    @Test("Empty state and summary clamping invariants")
    func emptyAndClampingInvariants() {
        let ref = TestCalendar.date(2026, 11, 22)
        let empty = HabitWidgetSummary.compute(from: [], referenceDate: ref, calendar: cal)

        #expect(empty == .empty)
        #expect(empty.completed == 0)
        #expect(empty.total == 0)
        #expect(!empty.hasHabits)
        #expect(!empty.isAllDone)
        #expect(empty.progress == 0)
        #expect(empty.accessibilityValueText == "No habits configured")

        let clampedOverflow = HabitWidgetSummary(completed: 12, total: 7)
        #expect(clampedOverflow.completed == 7)
        #expect(clampedOverflow.total == 7)
        #expect(clampedOverflow.isAllDone)
        #expect(clampedOverflow.progress == 1.0)

        let clampedNegative = HabitWidgetSummary(completed: -3, total: -5)
        #expect(clampedNegative == .empty)
        #expect(clampedNegative.progress == 0)
    }

    @Test("Daily habits progress transitions cleanly across 0/7, partial, and 7/7 complete")
    func dailyHabitsProgressCalculation() {
        let sunday = TestCalendar.date(2026, 11, 22)
        let allUnchecked = (0..<7).map { _ in
            WidgetHabitRecord(targetPerWeek: 7, completedDates: ["2026-11-21"]) // Yesterday only
        }

        let zeroSummary = HabitWidgetSummary.compute(from: allUnchecked, referenceDate: sunday, calendar: cal)
        #expect(zeroSummary == HabitWidgetSummary(completed: 0, total: 7))
        #expect(!zeroSummary.isAllDone)
        #expect(zeroSummary.progress == 0)
        #expect(zeroSummary.accessibilityValueText == "0 of 7 completed today")

        let fourChecked = (0..<7).map { idx in
            WidgetHabitRecord(
                targetPerWeek: 7,
                completedDates: idx < 4 ? ["2026-11-21", "2026-11-22"] : ["2026-11-21"]
            )
        }
        let partialSummary = HabitWidgetSummary.compute(from: fourChecked, referenceDate: sunday, calendar: cal)
        #expect(partialSummary == HabitWidgetSummary(completed: 4, total: 7))
        #expect(!partialSummary.isAllDone)
        #expect(abs(partialSummary.progress - (4.0 / 7.0)) < 0.0001)
        #expect(partialSummary.accessibilityValueText == "4 of 7 completed today")

        let allChecked = (0..<7).map { _ in
            WidgetHabitRecord(targetPerWeek: 7, completedDates: ["2026-11-22"])
        }
        let completeSummary = HabitWidgetSummary.compute(from: allChecked, referenceDate: sunday, calendar: cal)
        #expect(completeSummary == HabitWidgetSummary(completed: 7, total: 7))
        #expect(completeSummary.isAllDone)
        #expect(completeSummary.progress == 1.0)
        #expect(completeSummary.accessibilityValueText == "All 7 completed today")
    }

    @Test("Flexible weekly habits count while open this week, step aside once already banked, and include bonus reps")
    func weeklyFlexibleHabitsBehavior() {
        // Saturday 2026-11-21 (Mon–Sun week starts 2026-11-16)
        let saturday = TestCalendar.date(2026, 11, 21)
        let dailyDone = WidgetHabitRecord(targetPerWeek: 7, completedDates: ["2026-11-21"])

        // 1. Weekly 3× habit with only 2 prior reps this week -> still actionable on Saturday (1/2)
        let weeklyNeedsOneMore = WidgetHabitRecord(
            targetPerWeek: 3,
            completedDates: ["2026-11-16", "2026-11-18"]
        )
        let pendingSummary = HabitWidgetSummary.compute(
            from: [dailyDone, weeklyNeedsOneMore],
            referenceDate: saturday,
            calendar: cal
        )
        #expect(pendingSummary == HabitWidgetSummary(completed: 1, total: 2))
        #expect(!pendingSummary.isAllDone)

        // 2. Weekly 3× habit already hit 3/3 on Mon/Wed/Fri -> does not block closing Saturday's daily ring (1/1 ✓)
        let weeklyAlreadyBanked = WidgetHabitRecord(
            targetPerWeek: 3,
            completedDates: ["2026-11-16", "2026-11-18", "2026-11-20"]
        )
        let bankedSummary = HabitWidgetSummary.compute(
            from: [dailyDone, weeklyAlreadyBanked],
            referenceDate: saturday,
            calendar: cal
        )
        #expect(bankedSummary == HabitWidgetSummary(completed: 1, total: 1))
        #expect(bankedSummary.isAllDone)

        // 3. Logging a bonus 4th rep on Saturday includes it as completed (2/2 ✓)
        let weeklyBonusToday = WidgetHabitRecord(
            targetPerWeek: 3,
            completedDates: ["2026-11-16", "2026-11-18", "2026-11-20", "2026-11-21"]
        )
        let bonusSummary = HabitWidgetSummary.compute(
            from: [dailyDone, weeklyBonusToday],
            referenceDate: saturday,
            calendar: cal
        )
        #expect(bonusSummary == HabitWidgetSummary(completed: 2, total: 2))
        #expect(bonusSummary.isAllDone)

        // 4. Portfolio of ONLY weekly habits that are all already banked earlier this week -> reports satisfied (2/2 ✓)
        let secondBankedWeekly = WidgetHabitRecord(
            targetPerWeek: 2,
            completedDates: ["2026-11-17", "2026-11-19"]
        )
        let allWeeklyBanked = HabitWidgetSummary.compute(
            from: [weeklyAlreadyBanked, secondBankedWeekly],
            referenceDate: saturday,
            calendar: cal
        )
        #expect(allWeeklyBanked == HabitWidgetSummary(completed: 2, total: 2))
        #expect(allWeeklyBanked.isAllDone)
    }

    @Test("timelineSchedule precomputes exact midnight rollover and resets weekly targets on Monday")
    func midnightRolloverAndNewWeekReset() {
        // Sunday 2026-11-22 at 23:45 UTC -> midnight rolls into Monday 2026-11-23 00:00 UTC (new Mon–Sun week)
        let sundayNight = TestCalendar.date(2026, 11, 22, hour: 23, minute: 45)
        let expectedMondayMidnight = TestCalendar.date(2026, 11, 23, hour: 0, minute: 0)

        let dailyDoneSunday = WidgetHabitRecord(targetPerWeek: 7, completedDates: ["2026-11-22"])
        let weeklyBankedLastWeek = WidgetHabitRecord(
            targetPerWeek: 3,
            completedDates: ["2026-11-16", "2026-11-18", "2026-11-20"]
        )
        let snapshot = HabitWidgetSnapshot(
            updatedAt: sundayNight,
            habits: [dailyDoneSunday, weeklyBankedLastWeek]
        )

        let schedule = HabitWidgetSummary.timelineSchedule(
            from: snapshot,
            now: sundayNight,
            calendar: cal
        )

        #expect(schedule.entries.count == 2)
        #expect(schedule.reloadAfter == expectedMondayMidnight)

        // Entry 0 (Sunday 23:45): daily is done and weekly was banked earlier in week -> 1/1 complete
        #expect(schedule.entries[0].date == sundayNight)
        #expect(schedule.entries[0].summary == HabitWidgetSummary(completed: 1, total: 1))
        #expect(schedule.entries[0].summary.isAllDone)

        // Entry 1 (Monday 00:00): new day AND new Monday–Sunday week -> resets to 0/2 automatically
        #expect(schedule.entries[1].date == expectedMondayMidnight)
        #expect(schedule.entries[1].summary == HabitWidgetSummary(completed: 0, total: 2))
        #expect(!schedule.entries[1].summary.isAllDone)
    }

    @Test("HabitWidgetSync prunes old dates while preserving sortOrder, and SnapshotStore round-trips atomically")
    func snapshotPruningAndPersistenceRoundTrip() throws {
        let now = TestCalendar.date(2026, 11, 22, hour: 9, minute: 30)

        let secondHabit = Habit(
            name: "Read",
            targetPerWeek: 7,
            sortOrder: 5,
            createdAt: Date(timeIntervalSince1970: 2_000),
            completedDates: [
                "2025-07-08", // Older than 14-day retention window -> pruned
                "2026-11-07", // 15 days ago -> pruned
                "2026-11-08", // 14 days ago -> retained
                "2026-11-22"  // Today -> retained
            ]
        )
        let firstHabit = Habit(
            name: "Cold shower",
            targetPerWeek: 4,
            sortOrder: 1,
            createdAt: Date(timeIntervalSince1970: 1_000),
            completedDates: ["2026-11-20"]
        )

        let snapshot = HabitWidgetSync.makeSnapshot(
            from: [secondHabit, firstHabit],
            now: now,
            calendar: cal
        )

        #expect(snapshot.version == 1)
        #expect(snapshot.habits.count == 2)
        #expect(snapshot.habits[0].id == firstHabit.id)
        #expect(snapshot.habits[0].targetPerWeek == 4)
        #expect(snapshot.habits[0].completedDates == ["2026-11-20"])

        #expect(snapshot.habits[1].id == secondHabit.id)
        #expect(snapshot.habits[1].completedDates == ["2026-11-08", "2026-11-22"])

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("widget-store-\(UUID().uuidString)", isDirectory: true)
        let fileURL = tempDir.appendingPathComponent(HabitWidgetConstants.snapshotFilename)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        #expect(try HabitWidgetSnapshotStore.save(snapshot, to: nil) == false)
        #expect(HabitWidgetSnapshotStore.load(from: nil) == nil)
        #expect(HabitWidgetSnapshotStore.load(from: fileURL) == nil)

        let saved = try HabitWidgetSnapshotStore.save(snapshot, to: fileURL)
        #expect(saved == true)

        let loaded = HabitWidgetSnapshotStore.load(from: fileURL)
        #expect(loaded?.version == 1)
        #expect(loaded?.habits == snapshot.habits)

        // Corrupt payload returns nil safely instead of throwing into WidgetKit timeline provider
        try Data("corrupt-json".utf8).write(to: fileURL, options: .atomic)
        #expect(HabitWidgetSnapshotStore.load(from: fileURL) == nil)
    }

    @Test("Weekly habits on Monday exclude previous Sunday, handle over-target earlier reps, and count first rep today")
    func weeklyMondayBoundaryAndOverTarget() {
        // Monday 2026-11-16 (priorWeekKeys is empty; Sunday 2026-11-15 belongs to previous week)
        let monday = TestCalendar.date(2026, 11, 16)
        let prevWeekFull = WidgetHabitRecord(
            targetPerWeek: 2,
            completedDates: ["2026-11-14", "2026-11-15"]
        )
        let mondaySummary = HabitWidgetSummary.compute(from: [prevWeekFull], referenceDate: monday, calendar: cal)
        #expect(mondaySummary == HabitWidgetSummary(completed: 0, total: 1))

        // First rep logged today on a 3x/wk habit counts as 1/1 done today
        let firstRepToday = WidgetHabitRecord(targetPerWeek: 3, completedDates: ["2026-11-16"])
        let firstRepSummary = HabitWidgetSummary.compute(from: [firstRepToday], referenceDate: monday, calendar: cal)
        #expect(firstRepSummary == HabitWidgetSummary(completed: 1, total: 1))
        #expect(firstRepSummary.isAllDone)

        // Friday 2026-11-20: weekly 2x habit exceeded target (4 reps Mon–Thu) steps aside when unchecked today;
        // unchecked daily habit + open weekly habit remain active -> 0/2
        let friday = TestCalendar.date(2026, 11, 20)
        let overTargetBanked = WidgetHabitRecord(
            targetPerWeek: 2,
            completedDates: ["2026-11-16", "2026-11-17", "2026-11-18", "2026-11-19"]
        )
        let dailyOpen = WidgetHabitRecord(targetPerWeek: 7, completedDates: [])
        let weeklyOpen = WidgetHabitRecord(targetPerWeek: 4, completedDates: ["2026-11-16"])
        let mixed = HabitWidgetSummary.compute(
            from: [dailyOpen, overTargetBanked, weeklyOpen],
            referenceDate: friday,
            calendar: cal
        )
        #expect(mixed == HabitWidgetSummary(completed: 0, total: 2))
    }

    @Test("timelineSchedule handles mid-week weekly-goal banking, nil/empty snapshots, and DST midnight rollover")
    func timelineScheduleMidWeekNilAndDST() {
        // Mid-week rollover: Wed 2026-11-18 23:50 -> Thu 2026-11-19 00:00
        // Weekly 2x habit hits its 2nd rep ON Wednesday -> Wed is 2/2, Thu drops it so only daily remains (0/1)
        let wedNight = TestCalendar.date(2026, 11, 18, hour: 23, minute: 50)
        let thuMidnight = TestCalendar.date(2026, 11, 19, hour: 0, minute: 0)
        let daily = WidgetHabitRecord(targetPerWeek: 7, completedDates: ["2026-11-18"])
        let weeklyCompletedWed = WidgetHabitRecord(targetPerWeek: 2, completedDates: ["2026-11-16", "2026-11-18"])
        let midWeekSchedule = HabitWidgetSummary.timelineSchedule(
            from: HabitWidgetSnapshot(updatedAt: wedNight, habits: [daily, weeklyCompletedWed]),
            now: wedNight,
            calendar: cal
        )
        #expect(midWeekSchedule.entries[0].summary == HabitWidgetSummary(completed: 2, total: 2))
        #expect(midWeekSchedule.entries[1].date == thuMidnight)
        #expect(midWeekSchedule.entries[1].summary == HabitWidgetSummary(completed: 0, total: 1))

        // Nil snapshot and empty snapshot both emit 2 empty entries with reloadAfter == nextMidnight
        let nilSchedule = HabitWidgetSummary.timelineSchedule(from: nil, now: wedNight, calendar: cal)
        #expect(nilSchedule.entries.count == 2)
        #expect(nilSchedule.entries.allSatisfy { $0.summary == .empty })
        #expect(nilSchedule.reloadAfter == thuMidnight)

        let emptySchedule = HabitWidgetSummary.timelineSchedule(
            from: HabitWidgetSnapshot(updatedAt: wedNight, habits: []),
            now: wedNight,
            calendar: cal
        )
        #expect(emptySchedule.entries.allSatisfy { $0.summary == .empty })

        // DST transitions in America/New_York: nextMidnight lands on exact 00:00 local (23h spring, 25h fall)
        let nyCal = TestCalendar.calendar(timeZoneIdentifier: "America/New_York")
        let springDay = TestCalendar.date(2026, 3, 8, hour: 0, minute: 0, in: nyCal)
        let nextAfterSpring = HabitWidgetCalendar.nextMidnight(after: springDay, calendar: nyCal)
        #expect(HabitWidgetCalendar.dateKey(for: nextAfterSpring, calendar: nyCal) == "2026-03-09")
        #expect(nyCal.component(.hour, from: nextAfterSpring) == 0)
        #expect(nextAfterSpring.timeIntervalSince(springDay) == 23 * 3600)

        let fallDay = TestCalendar.date(2026, 11, 1, hour: 0, minute: 0, in: nyCal)
        let nextAfterFall = HabitWidgetCalendar.nextMidnight(after: fallDay, calendar: nyCal)
        #expect(HabitWidgetCalendar.dateKey(for: nextAfterFall, calendar: nyCal) == "2026-11-02")
        #expect(nyCal.component(.hour, from: nextAfterFall) == 0)
        #expect(nextAfterFall.timeIntervalSince(fallDay) == 25 * 3600)
    }

    @Test("WidgetHabitRecord clamps/prunes with 7-day floor, makeSnapshot tie-breaks, and SnapshotStore handles bad files")
    func recordInvariantsStoreOverwriteAndErrors() throws {
        let raw = WidgetHabitRecord(
            targetPerWeek: 99,
            completedDates: ["2026-11-22", "2026-11-10", "2026-11-15", "2026-11-22"]
        )
        #expect(raw.targetPerWeek == 7)
        #expect(raw.completedDates == ["2026-11-10", "2026-11-15", "2026-11-22"])
        #expect(WidgetHabitRecord(targetPerWeek: -4).targetPerWeek == 1)

        // Pruning with days < 7 enforces minimum 7-day retention floor
        let ref = TestCalendar.date(2026, 11, 22)
        let pruned = raw.pruned(keepingDaysBefore: ref, days: 2, calendar: cal)
        #expect(pruned.completedDates == ["2026-11-15", "2026-11-22"])

        // HabitWidgetSync.makeSnapshot empty list & equal sortOrder tie-break by createdAt
        #expect(HabitWidgetSync.makeSnapshot(from: [], now: ref, calendar: cal).habits.isEmpty)
        let older = Habit(name: "A", sortOrder: 0, createdAt: Date(timeIntervalSince1970: 100))
        let newer = Habit(name: "B", sortOrder: 0, createdAt: Date(timeIntervalSince1970: 200))
        let tied = HabitWidgetSync.makeSnapshot(from: [newer, older], now: ref, calendar: cal)
        #expect(tied.habits.map(\.id) == [older.id, newer.id])

        // SnapshotStore atomic overwrite, 0-byte file, wrong schema, and unwritable path error
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("widget-edge-\(UUID().uuidString)", isDirectory: true)
        let fileURL = tempDir.appendingPathComponent(HabitWidgetConstants.snapshotFilename)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let v1 = HabitWidgetSnapshot(updatedAt: ref, habits: [WidgetHabitRecord(targetPerWeek: 7)])
        let v2 = HabitWidgetSnapshot(updatedAt: ref.addingTimeInterval(60), habits: [])
        #expect(try HabitWidgetSnapshotStore.save(v1, to: fileURL) == true)
        #expect(try HabitWidgetSnapshotStore.save(v2, to: fileURL) == true)
        #expect(HabitWidgetSnapshotStore.load(from: fileURL)?.habits.isEmpty == true)

        try Data().write(to: fileURL, options: .atomic)
        #expect(HabitWidgetSnapshotStore.load(from: fileURL) == nil)

        try Data(#"{"unexpected":true}"#.utf8).write(to: fileURL, options: .atomic)
        #expect(HabitWidgetSnapshotStore.load(from: fileURL) == nil)

        // Saving inside a path whose parent is a regular file throws
        let impossibleChild = fileURL.appendingPathComponent("nested.json")
        #expect(throws: (any Error).self) {
            _ = try HabitWidgetSnapshotStore.save(v1, to: impossibleChild)
        }
    }
}
