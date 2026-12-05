# AGENTS.md

Project guide and invariants for coding agents working in this repository.

## Project Overview

Habits is a 100% offline iOS + Apple Watch + Lock Screen Widget habit tracker built exclusively with Apple first-party frameworks (`SwiftUI`, `SwiftData`, `WidgetKit`, `WatchConnectivity`).

## Target Layout

All source groups use Xcode `PBXFileSystemSynchronizedRootGroup` folders—do not place unrelated dotfiles or scratch files inside these directories:

- `Habits/` — iOS app (`Habits` target)
- `Shared/` — Platform-agnostic shared models and engines compiled into `Habits`, `HabitsWidgetExtension`, and `HabitsWatchApp`
- `HabitsWidget/` — Lock Screen progress ring extension (`HabitsWidgetExtension` target)
- `HabitsWatch/` — watchOS companion app (`HabitsWatchApp` target)
- `HabitsTests/` — Swift Testing unit tests (`HabitsTests` target)
- `HabitsUITests/` — XCUITest smoke tests (`HabitsUITests` target)
- `Config/` — Entitlements and widget `Info.plist`

## Invariants

- **Zero third-party dependencies:** Do not add Swift packages, CocoaPods, or external lint/build tools.
- **100% offline & private:** No network requests, analytics, or telemetry. Keep `PrivacyInfo.xcprivacy` accurate if adding new required-reason APIs.
- **Monday–Sunday weeks:** All weekly calculations use Monday as the first weekday (`HabitCalendar.monday` / `HabitWidgetCalendar.monday`) and normalized `"YYYY-MM-DD"` local date keys.
- **Swift 6 strictness:** All targets compile with `SWIFT_VERSION = 6.0`, `SWIFT_STRICT_CONCURRENCY = complete`, and `SWIFT_UPCOMING_FEATURE_EXISTENTIAL_ANY = YES`. Fix concurrency issues properly without introducing unsafe workarounds (`@unchecked Sendable`, `nonisolated(unsafe)`, `@preconcurrency`). Never create closures inside `@MainActor`-isolated methods when passing them to unannotated Objective-C completion handlers that execute off the main thread (such as `WCSession.sendMessage(_:replyHandler:errorHandler:)`) — invoke those APIs from a `nonisolated` helper so Swift 6 does not inject `@MainActor` runtime executor traps.
- **Lint rules:** Follow [.swift-format](.swift-format) (4-space indentation, no force-unwraps, no force-`try`, no implicitly unwrapped optionals in production targets).
- **Versioning:** `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` are centralized in project-level `Debug` and `Release` settings in `Habits.xcodeproj/project.pbxproj` so all targets stay in sync.
- **Test isolation:** Never mutate real user data or App Group/WatchConnectivity state in unit or UI tests (`-ui-testing` and `XCTestConfigurationFilePath` switch to in-memory stores and disable live sync).

## Verification

Before finishing changes, run:

```bash
# 1. Strict swift-format lint across all Swift source folders
xcrun swift format lint --strict --recursive Habits Shared HabitsWidget HabitsWatch HabitsTests HabitsUITests

# 2. Unit tests with warnings treated as errors (replace destination with an available iPhone Simulator)
xcodebuild test \
  -project Habits.xcodeproj \
  -scheme Habits \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:HabitsTests \
  -parallel-testing-enabled NO \
  SWIFT_TREAT_WARNINGS_AS_ERRORS=YES

# 3. Release build check across iOS, Widget, and Watch targets
xcodebuild build \
  -project Habits.xcodeproj \
  -scheme Habits \
  -configuration Release \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO \
  SWIFT_TREAT_WARNINGS_AS_ERRORS=YES
```
