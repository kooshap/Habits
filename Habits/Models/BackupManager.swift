import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct HabitBackupEntry: Codable, Sendable {
    var id: UUID
    var name: String
    var colorHex: String
    var targetPerWeek: Int
    var sortOrder: Int
    var createdAt: Date
    var completedDates: [String]
}

struct HabitsBackupPayload: Codable, Sendable {
    var version: Int = 1
    var exportedAt: Date
    var habits: [HabitBackupEntry]
}

struct HabitsBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(payload: HabitsBackupPayload) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.data = try encoder.encode(payload)
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

enum BackupImportMode {
    case merge
    case replaceAll
}

enum BackupManager {
    static func defaultFilename(for date: Date = Date()) -> String {
        "habits-backup-\(HabitCalendar.dateKey(for: date))"
    }

    static func makeDocument(from habits: [Habit]) throws -> HabitsBackupDocument {
        let entries = habits.sortedCanonically().enumerated().map { index, h in
            HabitBackupEntry(
                id: h.id,
                name: h.name,
                colorHex: h.colorHex,
                targetPerWeek: h.targetPerWeek,
                sortOrder: index,
                createdAt: h.createdAt,
                completedDates: Array(Set(h.completedDates)).sorted()
            )
        }
        let payload = HabitsBackupPayload(exportedAt: Date(), habits: entries)
        return try HabitsBackupDocument(payload: payload)
    }

    static func decodePayload(from url: URL) throws -> HabitsBackupPayload {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(HabitsBackupPayload.self, from: data)
    }

    @MainActor
    static func apply(
        payload: HabitsBackupPayload,
        mode: BackupImportMode,
        existingHabits: [Habit],
        in context: ModelContext
    ) throws {
        func sanitizeDates(_ raw: [String]) -> [String] {
            Array(Set(raw.filter { HabitCalendar.isValidDateKey($0) })).sorted()
        }

        switch mode {
        case .replaceAll:
            for old in existingHabits {
                context.delete(old)
            }
            let sortedIncoming = payload.habits.sorted { $0.sortOrder < $1.sortOrder }
            var insertedByID: [UUID: Habit] = [:]
            var nextOrder = 0
            for item in sortedIncoming {
                let trimmedName = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedName.isEmpty else { continue }
                let cleanDates = sanitizeDates(item.completedDates)

                if let existing = insertedByID[item.id] {
                    existing.completedDates = Set(existing.completedDates).union(cleanDates).sorted()
                } else {
                    let habit = Habit(
                        id: item.id,
                        name: trimmedName,
                        colorHex: item.colorHex,
                        targetPerWeek: item.targetPerWeek,
                        sortOrder: nextOrder,
                        createdAt: item.createdAt,
                        completedDates: cleanDates
                    )
                    context.insert(habit)
                    insertedByID[habit.id] = habit
                    nextOrder += 1
                }
            }

        case .merge:
            var byID = Dictionary(existingHabits.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var knownHabits = existingHabits
            var nextOrder = (existingHabits.map(\.sortOrder).max() ?? -1) + 1
            let sortedIncoming = payload.habits.sorted { $0.sortOrder < $1.sortOrder }

            for item in sortedIncoming {
                let trimmedName = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedName.isEmpty else { continue }
                let cleanDates = sanitizeDates(item.completedDates)

                if let match = byID[item.id]
                    ?? knownHabits.first(where: {
                        $0.name.compare(trimmedName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                    })
                {
                    let merged = Set(match.completedDates).union(cleanDates).sorted()
                    match.completedDates = merged
                } else {
                    let habit = Habit(
                        id: item.id,
                        name: trimmedName,
                        colorHex: item.colorHex,
                        targetPerWeek: item.targetPerWeek,
                        sortOrder: nextOrder,
                        createdAt: item.createdAt,
                        completedDates: cleanDates
                    )
                    context.insert(habit)
                    byID[habit.id] = habit
                    knownHabits.append(habit)
                    nextOrder += 1
                }
            }
        }

        try context.save()
    }
}
