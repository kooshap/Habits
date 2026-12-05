import XCTest

final class HabitsUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testCreateHabitHoldToCompleteAndOpenCalendar() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()

        // 1. Starts in empty state
        XCTAssertTrue(app.staticTexts["No habits yet"].waitForExistence(timeout: 5))

        // 2. Open New Habit sheet, configure a 3×/wk habit, and save
        app.buttons["New Habit"].tap()

        let nameField = app.textFields["e.g., Read 20 pages"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        nameField.tap()
        nameField.typeText("Read 20 pages")

        app.buttons["3×"].tap()
        app.buttons["Save"].tap()

        // 3. Habit row appears on Home screen with 0/3 weekly progress
        let progressZero = app.staticTexts["0/3 wk"]
        XCTAssertTrue(progressZero.waitForExistence(timeout: 3))

        // 4. Press-and-hold today's circle (>= 0.21s) to complete today
        let todayDay = Calendar.current.component(.day, from: Date())
        let todayCircle = app.buttons["Day \(todayDay)"]
        XCTAssertTrue(todayCircle.exists)
        XCTAssertEqual(todayCircle.value as? String, "Not completed")

        todayCircle.press(forDuration: 0.45)

        let progressOne = app.staticTexts["1/3 wk"]
        XCTAssertTrue(progressOne.waitForExistence(timeout: 3))
        XCTAssertEqual(todayCircle.value as? String, "Completed")

        // 5. Tap habit title to push read-only Calendar screen and verify summary metrics
        app.staticTexts["Read 20 pages"].tap()

        XCTAssertTrue(app.navigationBars["Read 20 pages"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["3×/wk"].exists)
        XCTAssertTrue(app.staticTexts["Streak"].exists)
    }

    @MainActor
    func testShortTapDoesNotToggleWhileHoldTogglesRepeatedly() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()

        XCTAssertTrue(app.staticTexts["No habits yet"].waitForExistence(timeout: 5))

        app.buttons["New Habit"].tap()
        let nameField = app.textFields["e.g., Read 20 pages"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        nameField.tap()
        nameField.typeText("Hydrate")
        app.buttons["3×"].tap()
        app.buttons["Save"].tap()

        XCTAssertTrue(app.staticTexts["0/3 wk"].waitForExistence(timeout: 3))

        let todayDay = Calendar.current.component(.day, from: Date())
        let todayCircle = app.buttons["Day \(todayDay)"]
        XCTAssertTrue(todayCircle.exists)

        // Short tap (< 0.21s) must NOT toggle completion
        todayCircle.tap()
        XCTAssertEqual(todayCircle.value as? String, "Not completed")
        XCTAssertTrue(app.staticTexts["0/3 wk"].exists)

        // First hold toggles ON
        todayCircle.press(forDuration: 0.45)
        XCTAssertTrue(app.staticTexts["1/3 wk"].waitForExistence(timeout: 3))
        XCTAssertEqual(todayCircle.value as? String, "Completed")

        // Second hold toggles OFF
        todayCircle.press(forDuration: 0.45)
        XCTAssertTrue(app.staticTexts["0/3 wk"].waitForExistence(timeout: 3))
        XCTAssertEqual(todayCircle.value as? String, "Not completed")
    }

    @MainActor
    func testBackgroundForegroundImmediateHoldTogglesHabit() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()

        XCTAssertTrue(app.staticTexts["No habits yet"].waitForExistence(timeout: 5))

        app.buttons["New Habit"].tap()
        let nameField = app.textFields["e.g., Read 20 pages"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        nameField.tap()
        nameField.typeText("Stretch")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Save"].waitForNonExistence(timeout: 3))

        let todayDay = Calendar.current.component(.day, from: Date())
        let todayCircle = app.buttons["Day \(todayDay)"]
        XCTAssertTrue(todayCircle.waitForExistence(timeout: 3))

        // Background and wait deterministically for background/suspended state
        XCUIDevice.shared.press(.home)
        let bgExpectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                app.state == .runningBackground || app.state == .runningBackgroundSuspended
            },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [bgExpectation], timeout: 10), .completed)

        // Return to foreground and immediately hold today's circle
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(todayCircle.waitForExistence(timeout: 5))

        todayCircle.press(forDuration: 0.45)
        let completedPredicate = NSPredicate(format: "value == %@", "Completed")
        expectation(for: completedPredicate, evaluatedWith: todayCircle, handler: nil)
        waitForExpectations(timeout: 3)
    }

    @MainActor
    func testValidationEditAndDeleteHabitLifecycle() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()

        XCTAssertTrue(app.staticTexts["No habits yet"].waitForExistence(timeout: 5))

        // 1. Bad weather: Export Backup is disabled when empty; Reorder Habits is hidden
        app.buttons["More options"].tap()
        let exportButton = app.buttons["Export Backup…"]
        XCTAssertTrue(exportButton.waitForExistence(timeout: 3))
        XCTAssertFalse(exportButton.isEnabled)
        XCTAssertFalse(app.buttons["Reorder Habits"].exists)
        // Dismiss menu by tapping the screen background/header
        app.staticTexts["Habits"].tap()

        // 2. Bad weather: Save is disabled for empty and whitespace-only names; Cancel discards
        app.buttons["New Habit"].tap()
        let nameField = app.textFields["e.g., Read 20 pages"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))

        let saveButton = app.buttons["Save"]
        XCTAssertFalse(saveButton.isEnabled)

        nameField.tap()
        nameField.typeText("   ")
        XCTAssertFalse(saveButton.isEnabled)

        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["No habits yet"].waitForExistence(timeout: 3))

        // 3. Create a Daily habit, then Edit via context menu (rename + change swatch + switch to 4×/wk)
        app.buttons["New Habit"].tap()
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        nameField.tap()
        nameField.typeText("Walk")
        XCTAssertTrue(saveButton.isEnabled)
        saveButton.tap()

        let walkRow = app.buttons["Walk"]
        XCTAssertTrue(walkRow.waitForExistence(timeout: 3))
        // Daily habit shows no weekly progress badge
        XCTAssertFalse(app.staticTexts["0/7 wk"].exists)

        walkRow.press(forDuration: 1.0)
        let editButton = app.buttons["Edit Habit"]
        XCTAssertTrue(editButton.waitForExistence(timeout: 3))
        editButton.tap()

        XCTAssertTrue(app.navigationBars["Edit Habit"].waitForExistence(timeout: 3))
        let editField = app.textFields.firstMatch
        XCTAssertTrue(editField.waitForExistence(timeout: 3))
        editField.tap()
        editField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6))
        editField.typeText("Morning Run")
        app.buttons["Rose"].tap()
        app.buttons["4×"].tap()
        app.buttons["Save"].tap()

        let renamedTitle = app.staticTexts["Morning Run"]
        XCTAssertTrue(renamedTitle.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["0/4 wk"].waitForExistence(timeout: 3))

        // 4. Delete confirmation: Cancel preserves the habit, Confirm deletes back to empty state
        renamedTitle.press(forDuration: 1.0)
        let deleteMenuButton = app.buttons["Delete"]
        XCTAssertTrue(deleteMenuButton.waitForExistence(timeout: 3))
        deleteMenuButton.tap()

        let deleteAlert = app.alerts["Delete Habit?"]
        XCTAssertTrue(deleteAlert.waitForExistence(timeout: 3))
        deleteAlert.buttons["Cancel"].tap()
        XCTAssertTrue(renamedTitle.exists)

        renamedTitle.press(forDuration: 1.0)
        XCTAssertTrue(deleteMenuButton.waitForExistence(timeout: 3))
        deleteMenuButton.tap()

        XCTAssertTrue(deleteAlert.waitForExistence(timeout: 3))
        deleteAlert.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["No habits yet"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testWeeklyGoalMetBadgeAndReorderSheetAvailability() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()

        XCTAssertTrue(app.staticTexts["No habits yet"].waitForExistence(timeout: 5))

        // 1. Create a 1×/wk habit (works identically on any day of the week, including Monday)
        app.buttons["New Habit"].tap()
        let nameField = app.textFields["e.g., Read 20 pages"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        nameField.tap()
        nameField.typeText("Long Run")
        app.buttons["1×"].tap()
        app.buttons["Save"].tap()

        XCTAssertTrue(app.staticTexts["0/1 wk"].waitForExistence(timeout: 3))

        // Hold today's circle to meet weekly target and show checkmark badge
        let todayDay = Calendar.current.component(.day, from: Date())
        let todayCircle = app.buttons["Day \(todayDay)"]
        XCTAssertTrue(todayCircle.waitForExistence(timeout: 3))
        todayCircle.press(forDuration: 0.45)

        XCTAssertTrue(app.staticTexts["1/1 wk ✓"].waitForExistence(timeout: 3))

        // With 1 habit: Export Backup is enabled, Reorder Habits is still hidden
        app.buttons["More options"].tap()
        let exportButton = app.buttons["Export Backup…"]
        XCTAssertTrue(exportButton.waitForExistence(timeout: 3))
        XCTAssertTrue(exportButton.isEnabled)
        XCTAssertFalse(app.buttons["Reorder Habits"].exists)
        app.staticTexts["Habits"].tap()

        // 2. Add a second (Daily) habit -> Reorder Habits appears and opens/dismisses cleanly
        app.buttons["New Habit"].tap()
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        nameField.tap()
        nameField.typeText("Meditate")
        app.buttons["Save"].tap()

        let meditateRow = app.buttons["Meditate"]
        XCTAssertTrue(meditateRow.waitForExistence(timeout: 3))

        app.buttons["More options"].tap()
        let reorderButton = app.buttons["Reorder Habits"]
        XCTAssertTrue(reorderButton.waitForExistence(timeout: 3))
        reorderButton.tap()

        XCTAssertTrue(app.navigationBars["Reorder Habits"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["1×/wk"].exists)
        XCTAssertTrue(app.staticTexts["Daily"].exists)

        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Reorder Habits"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Long Run"].exists)
        XCTAssertTrue(meditateRow.exists)
    }
}
