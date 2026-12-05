import Foundation
import OSLog
import SwiftUI

enum HabitsLog {
    private static let subsystem = "com.koosha.habits"

    static let persistence = Logger(subsystem: subsystem, category: "persistence")
    static let sync = Logger(subsystem: subsystem, category: "sync")
    static let widget = Logger(subsystem: subsystem, category: "widget")
    static let backup = Logger(subsystem: subsystem, category: "backup")
}

enum HabitRuntime {
    static var isRunningTests: Bool {
        ProcessInfo.processInfo.arguments.contains("-ui-testing")
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}

enum HabitSharedConstants {
    /// Intentional split-second press-and-hold duration shared across iOS and watchOS check circles.
    static let holdDuration: Double = 0.21
}

struct HabitWeeklyBadge: Equatable, Sendable {
    let text: String
    let isGoalMet: Bool

    static func make(done: Int, targetPerWeek: Int) -> HabitWeeklyBadge? {
        guard targetPerWeek < 7 else { return nil }
        let met = done >= targetPerWeek
        let label = met ? "\(done)/\(targetPerWeek) wk ✓" : "\(done)/\(targetPerWeek) wk"
        return HabitWeeklyBadge(text: label, isGoalMet: met)
    }
}

struct HabitRGBColor: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: 1.0)
    }
}

enum HabitSharedPalette {
    static let defaultHex = "#2563EB"
    static let slateHex = "#52525B"

    static let cobaltFallbackRGB = HabitRGBColor(red: 0.15, green: 0.39, blue: 0.92)
    static let slateDarkRGB = HabitRGBColor(red: 0.58, green: 0.64, blue: 0.72)
    static let slateLightRGB = HabitRGBColor(red: 0.32, green: 0.32, blue: 0.36)

    static let cobaltAccentColor: Color = cobaltFallbackRGB.color

    static func normalizedHex(_ hex: String) -> String {
        hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    static func parseHexRGB(_ hexString: String) -> HabitRGBColor {
        let cleaned = hexString.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        let scanner = Scanner(string: cleaned)
        if cleaned.count == 6, scanner.scanHexInt64(&value), scanner.isAtEnd {
            return HabitRGBColor(
                red: Double((value >> 16) & 0xFF) / 255.0,
                green: Double((value >> 8) & 0xFF) / 255.0,
                blue: Double(value & 0xFF) / 255.0
            )
        }
        return cobaltFallbackRGB
    }

    /// Pure-SwiftUI dark-mode color resolver shared by watchOS and non-UIKit targets.
    static func darkColor(for hex: String) -> Color {
        let normalized = normalizedHex(hex)
        if normalized == slateHex {
            return slateDarkRGB.color
        }
        return parseHexRGB(normalized).color
    }
}

enum HabitDateCalendar {
    static var monday: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = .autoupdatingCurrent
        cal.timeZone = .autoupdatingCurrent
        cal.firstWeekday = 2 // Monday
        cal.minimumDaysInFirstWeek = 4
        return cal
    }

    private static let validationCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return cal
    }()

    static func dateKey(for date: Date, calendar: Calendar = monday) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 2026
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    /// Validates that `key` is a strict Gregorian `"YYYY-MM-DD"` calendar date within `1900...2100`.
    static func isValidDateKey(_ key: String) -> Bool {
        let utf8 = Array(key.utf8)
        guard utf8.count == 10, utf8[4] == 45, utf8[7] == 45 else { return false } // '-'
        for index in [0, 1, 2, 3, 5, 6, 8, 9] {
            guard utf8[index] >= 48 && utf8[index] <= 57 else { return false } // '0'...'9'
        }
        guard let year = Int(key.prefix(4)),
            let month = Int(key.dropFirst(5).prefix(2)),
            let day = Int(key.dropFirst(8).prefix(2)),
            (1900...2100).contains(year),
            (1...12).contains(month),
            (1...31).contains(day)
        else {
            return false
        }
        var comps = DateComponents()
        comps.calendar = validationCalendar
        comps.timeZone = validationCalendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        return comps.isValidDate(in: validationCalendar)
    }

    static func startOfDay(_ date: Date, calendar: Calendar = monday) -> Date {
        calendar.startOfDay(for: date)
    }

    /// Start of the Monday–Sunday week containing `date`.
    static func startOfMondayWeek(for date: Date, calendar: Calendar = monday) -> Date {
        let dayStart = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: dayStart) // 1 = Sun, 2 = Mon ... 7 = Sat
        let daysFromMonday = (weekday + 5) % 7
        return calendar.date(byAdding: .day, value: -daysFromMonday, to: dayStart) ?? dayStart
    }

    static func nextMidnight(after date: Date, calendar: Calendar = monday) -> Date {
        let todayStart = calendar.startOfDay(for: date)
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: todayStart) {
            return tomorrow
        }
        return date.addingTimeInterval(86_400)
    }
}
