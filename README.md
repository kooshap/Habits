# Habits

[![CI](https://github.com/kooshap/Habits/actions/workflows/ci.yml/badge.svg)](https://github.com/kooshap/Habits/actions/workflows/ci.yml)

A calm, distraction-free habit tracker for iPhone and Apple Watch—built to work **100% offline** with **no accounts**, **no internet access**, and **zero data collection**.

## Features

- **100% Offline & Private:** Zero analytics, trackers, ads, or cloud servers. Data stays strictly on your iPhone and paired Apple Watch.
- **Rolling 7-Day Home View:** Press and hold (`~0.2s`) any day circle to check off completions without accidental taps while scrolling.
- **Daily & Flexible Weekly Schedules:** Track daily habits or flexible `1×`–`6×` per week (Monday–Sunday) goals.
- **6-Month Calendar & Streaks:** Tap any habit to view chronological monthly completion grids and daily/weekly streaks.
- **Apple Watch Companion & Lock Screen Widget:** Check off habits from your wrist and glance at today's progress ring on your iPhone Lock Screen.
- **Plain JSON Backups:** Export and import human-readable `.json` backup files anytime via the iOS Files picker.

## Links

- [Overview](https://kooshap.github.io/Habits/)
- [Privacy Policy](https://kooshap.github.io/Habits/privacy.html)
- [Support & FAQ](https://kooshap.github.io/Habits/support.html)

## Requirements

- iOS 18.0+ / watchOS 11.0+
- Swift 6 · SwiftUI · SwiftData · WidgetKit · WatchConnectivity

## Development

Lint all Swift targets (uses `.swift-format`):

```bash
xcrun swift format lint --strict --recursive Habits Shared HabitsWidget HabitsWatch HabitsTests HabitsUITests
```

Auto-format all Swift targets:

```bash
xcrun swift format format --in-place --recursive Habits Shared HabitsWidget HabitsWatch HabitsTests HabitsUITests
```

Run unit tests with warnings treated as errors:

```bash
xcodebuild test \
  -project Habits.xcodeproj \
  -scheme Habits \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:HabitsTests \
  -parallel-testing-enabled NO \
  SWIFT_TREAT_WARNINGS_AS_ERRORS=YES
```

Verify the Release build across iOS, Widget, and Apple Watch targets:

```bash
xcodebuild build \
  -project Habits.xcodeproj \
  -scheme Habits \
  -configuration Release \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO \
  SWIFT_TREAT_WARNINGS_AS_ERRORS=YES
```

## License

Source code is published for transparency. All rights reserved.
