import Foundation
import SwiftData
import WidgetKit

enum HabitWidgetSync {
    static func makeSnapshot(
        from habits: [Habit],
        now: Date = Date(),
        calendar: Calendar = HabitCalendar.monday
    ) -> HabitWidgetSnapshot {
        let records = habits.sortedCanonically().map { habit in
            WidgetHabitRecord(
                id: habit.id,
                targetPerWeek: habit.targetPerWeek,
                completedDates: habit.completedDates
            )
            .pruned(keepingDaysBefore: now, calendar: calendar)
        }
        return HabitWidgetSnapshot(updatedAt: now, habits: records)
    }

    static func syncWidget(snapshot: HabitWidgetSnapshot) {
        guard !HabitRuntime.isRunningTests else { return }
        do {
            if try HabitWidgetSnapshotStore.save(snapshot) {
                WidgetCenter.shared.reloadTimelines(ofKind: HabitWidgetConstants.widgetKind)
            }
        } catch {
            HabitsLog.widget.error("Failed to save widget snapshot: \(error.localizedDescription, privacy: .public)")
        }
    }

    @MainActor
    static func sync(habits: [Habit], now: Date = Date()) {
        guard !HabitRuntime.isRunningTests else { return }
        let snapshot = makeSnapshot(from: habits, now: now)
        syncWidget(snapshot: snapshot)
        PhoneWatchSyncController.shared.pushSnapshot(habits: habits, now: now)
    }

    @MainActor
    static func sync(from context: ModelContext, now: Date = Date()) {
        guard !HabitRuntime.isRunningTests else { return }
        let descriptor = FetchDescriptor<Habit>()
        do {
            let fetched = try context.fetch(descriptor)
            sync(habits: fetched, now: now)
        } catch {
            HabitsLog.persistence.error("Failed to fetch habits for widget/watch sync: \(error.localizedDescription, privacy: .public)")
        }
    }
}

extension ModelContext {
    @MainActor
    @discardableResult
    func saveAndSyncHabits(now: Date = Date()) -> Bool {
        do {
            try save()
        } catch {
            HabitsLog.persistence.error("Failed to save SwiftData context: \(error.localizedDescription, privacy: .public)")
            return false
        }
        HabitWidgetSync.sync(from: self, now: now)
        return true
    }
}
