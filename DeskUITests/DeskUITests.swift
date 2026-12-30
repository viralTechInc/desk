import XCTest

/// Interaction smoke tests driven through real system events. Each test gets its own
/// scratch store so the planner's real data is never touched.
final class DeskUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        // A throwaway store inside the app's sandbox container, unique per test.
        app.launchEnvironment["DESK_SCRATCH_STORE"] = "uitest-\(UUID().uuidString)"
        app.launchEnvironment["DESK_WINDOW_SIZE"] = "1440x900"
        app.launchEnvironment["DESK_NO_KEYCHAIN"] = "1"
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
    }

    override func tearDownWithError() throws {
        app.terminate()
    }

    // MARK: Helpers

    /// Screen point in the first day column at a given hour (06:00–22:00 rendered range).
    private func point(hour: Double, in column: XCUIElement, xFraction: CGFloat = 0.5) -> XCUICoordinate {
        let f = column.frame
        let y = f.minY + CGFloat((hour - 6) / 16) * f.height
        return screenPoint(CGPoint(x: f.minX + f.width * xFraction, y: y))
    }

    /// The application element has no frame on macOS, so coordinates are anchored to the window.
    private func screenPoint(_ p: CGPoint) -> XCUICoordinate {
        let window = app.windows.firstMatch
        let wf = window.frame
        return window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x - wf.minX, dy: p.y - wf.minY))
    }

    private var column: XCUIElement {
        let c = app.otherElements["timeline.column.0"].firstMatch
        XCTAssertTrue(c.waitForExistence(timeout: 5), "day column should exist")
        return c
    }

    private func block(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "block.\(title)").firstMatch
    }

    /// Clicks empty grid space (ends any text editing) after waiting for popovers and sheets
    /// to finish dismissing, so the next keystroke reaches the planner, not a closing overlay.
    private func clickEmptyGrid() {
        _ = waitUntil(timeout: 5) { !self.app.sheets.firstMatch.exists && !self.app.popovers.firstMatch.exists }
        point(hour: 21.5, in: column).click()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    }

    // MARK: Tests

    func testDragCreateThenMoveThenResize() throws {
        // Work on tomorrow so today's current-time line never interferes.
        app.typeKey("t", modifierFlags: [.command, .shift])
        let col = column

        // Drag 10:00 → 11:30 creates a block and opens its editor.
        point(hour: 10, in: col).click(forDuration: 0.1, thenDragTo: point(hour: 11.5, in: col))
        let title = app.textFields["blockEditor.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), "editor should open after drag-create")
        title.typeText("Deep work\r")

        let created = block("Deep work")
        XCTAssertTrue(created.waitForExistence(timeout: 5))
        XCTAssertTrue(created.label.contains("10:00"), created.label)
        XCTAssertTrue(created.label.contains("11:30"), created.label)

        // Move it two hours later.
        created.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            .click(forDuration: 0.2, thenDragTo: point(hour: 12.6, in: col))
        let moved = block("Deep work")
        XCTAssertTrue(moved.waitForExistence(timeout: 5))
        let movedLabel = waitForLabel(moved, containing: "12:00")
        XCTAssertTrue(movedLabel.contains("1:30"), movedLabel)

        // Resize the bottom edge to 14:00.
        let bottom = moved.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
        bottom.click(forDuration: 0.2, thenDragTo: point(hour: 14, in: col))
        let resizedLabel = waitForLabel(block("Deep work"), containing: " 2:")   // ends around 14:00 (±15 min snap)
        XCTAssertTrue(resizedLabel.contains("12:00"), resizedLabel)

        // Undo twice (focus is on the grid, so ⌘Z is block history, not text).
        clickEmptyGrid()
        app.typeKey("z", modifierFlags: .command)
        _ = waitForLabel(block("Deep work"), containing: "1:30")
        app.typeKey("z", modifierFlags: .command)
        let undone = waitForLabel(block("Deep work"), containing: "10:00")
        XCTAssertTrue(undone.contains("11:30"), undone)
    }

    func testLetterShortcutsNeverTypeIntoNotes() throws {
        clickEmptyGrid()
        app.typeKey("w", modifierFlags: [])
        XCTAssertTrue(app.staticTexts["weekHeading"].waitForExistence(timeout: 3), "W should switch to Week")
        app.typeKey("m", modifierFlags: [])
        XCTAssertTrue(app.staticTexts["monthHeading"].waitForExistence(timeout: 3), "M should switch to Month")
        app.typeKey("d", modifierFlags: [])
        XCTAssertTrue(app.staticTexts["dateHeading"].waitForExistence(timeout: 3), "D should switch to Day")
        let heading = app.staticTexts["dateHeading"].label
        app.typeKey("k", modifierFlags: [])
        XCTAssertTrue(waitUntil { self.app.staticTexts["dateHeading"].label != heading }, "K should go to the next day")
        app.typeKey("t", modifierFlags: [])
        XCTAssertTrue(waitUntil { self.app.staticTexts["dateHeading"].label == heading }, "T should return to today")

        // B focuses the brain dump; letters are then plain characters.
        app.typeKey("b", modifierFlags: [])
        let notes = app.textViews["brainDump"].firstMatch
        XCTAssertTrue(notes.waitForExistence(timeout: 3))
        app.typeText("tn jk wd\n\tindented line")
        XCTAssertTrue(waitUntil { (notes.value as? String)?.contains("tn jk wd") == true })
        XCTAssertEqual(app.staticTexts["dateHeading"].label, heading, "typing letters must not navigate")
        XCTAssertTrue((notes.value as? String)?.contains("\tindented") == true)
    }

    func testBoardAddsStartsAndDragsCards() throws {
        app.typeKey("7", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["boardHeading"].waitForExistence(timeout: 5), "⌘7 should open To-dos")

        app.buttons["board.todo.new"].firstMatch.click()
        let add = app.textFields["board.todo.add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 3))
        app.typeText("Drag me\r")
        let card = app.descendants(matching: .any).matching(identifier: "board.card.Drag me").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 3))
        app.buttons["board.todo.new"].firstMatch.click()   // stop adding

        let heading = app.staticTexts["boardHeading"].frame
        let doing = app.buttons["board.doing.new"].firstMatch.frame
        let done = app.staticTexts["board.done.count"].firstMatch.frame
        card.click(forDuration: 0.4, thenDragTo: app.staticTexts["board.doing.count"].firstMatch)
        XCTAssertTrue(waitUntil(timeout: 5) { card.frame.minX > doing.maxX - 200 && card.frame.minX < doing.maxX },
                      "the card should land in Doing")

        // A click opens it; its words and notes can be edited there.
        card.click()
        let title = app.descendants(matching: .any).matching(identifier: "task.title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5), "clicking a card should open its details")
        title.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("Drag me twice")
        let renamed = app.descendants(matching: .any).matching(identifier: "board.card.Drag me twice").firstMatch
        XCTAssertTrue(renamed.waitForExistence(timeout: 3), "the card should follow the title")
        let notes = app.sheets.textViews.firstMatch
        XCTAssertTrue(notes.waitForExistence(timeout: 3))
        notes.click()
        app.typeText("td first line")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil(timeout: 5) { !title.exists }, "Esc should close the pop-up")
        XCTAssertTrue(app.staticTexts["boardHeading"].exists, "typing in the pop-up must not switch pages")

        // Reopened, the notes are there and the keyboard is in them. Esc closes an open picker
        // first; a click outside closes the pop-up.
        renamed.click()
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertTrue((notes.value as? String)?.contains("td first line") == true, "notes typed right before closing are kept")
        app.buttons["task.due"].firstMatch.click()
        let picker = app.popovers.firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil(timeout: 3) { !picker.exists })
        XCTAssertTrue(title.exists, "Esc in the date picker closes only the picker")
        // The page behind a sheet is hidden from the test, so click where its heading was.
        title.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: heading.midX - title.frame.minX, dy: heading.midY - title.frame.minY)).click()
        XCTAssertTrue(waitUntil(timeout: 5) { !title.exists }, "a click outside should close the pop-up")

        app.buttons["board.check.Drag me twice"].firstMatch.click()
        XCTAssertTrue(waitUntil(timeout: 5) { renamed.frame.minX >= done.minX - 60 }, "ticking a card should move it to Done")

        // The same task is on the Day page.
        app.typeKey("1", modifierFlags: .command)
        let task = app.textFields["task.1"].firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 5))
        XCTAssertEqual(task.value as? String, "Drag me twice")
    }

    func testNotesAndPrioritiesSurviveNavigationAndRelaunch() throws {
        let p1 = app.textFields["priority.1"].firstMatch
        XCTAssertTrue(p1.waitForExistence(timeout: 5))
        p1.click()
        app.typeText("Ship it\r")            // Return moves to priority 2
        app.typeText("Call mom\r")
        app.typeText("Walk\r")               // Return on the last row adds a 4th
        app.typeText("Read")
        XCTAssertTrue(app.textFields["priority.4"].waitForExistence(timeout: 3))

        let notes = app.textViews["brainDump"].firstMatch
        notes.click()
        app.typeText("First thought\n\n\tNested idea\n    four spaces")

        // Navigate away and back quickly; nothing may be lost.
        clickEmptyGrid()
        app.typeKey("k", modifierFlags: [])
        app.typeKey("k", modifierFlags: [])
        app.typeKey("j", modifierFlags: [])
        app.typeKey("j", modifierFlags: [])
        XCTAssertTrue(waitUntil { (self.app.textFields["priority.1"].firstMatch.value as? String) == "Ship it" })
        XCTAssertEqual(app.textFields["priority.4"].firstMatch.value as? String, "Read")
        XCTAssertTrue((app.textViews["brainDump"].firstMatch.value as? String)?.contains("\tNested idea\n    four spaces") == true)

        // Relaunch with the same store.
        app.terminate()
        app.launch()
        XCTAssertTrue(app.textFields["priority.1"].waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil { (self.app.textFields["priority.1"].firstMatch.value as? String) == "Ship it" })
        XCTAssertEqual(app.textFields["priority.3"].firstMatch.value as? String, "Walk")
        XCTAssertEqual(app.textFields["priority.4"].firstMatch.value as? String, "Read")
        XCTAssertTrue((app.textViews["brainDump"].firstMatch.value as? String)?.contains("First thought\n\n\tNested idea") == true)
    }

    func testTaskListKeyboardFlow() throws {
        let add = app.textFields["task.add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.click()
        app.typeText("Buy milk\r")
        let first = app.textFields["task.1"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 3))
        XCTAssertEqual(first.value as? String, "Buy milk")
        // Return keeps the cursor on the add line, so a second task follows straight away.
        app.typeText("Water plants\r")
        XCTAssertTrue(waitUntil { (self.app.textFields["task.2"].firstMatch.value as? String) == "Water plants" })

        // Return on an existing task opens a blank line under it; Backspace on it removes it again.
        first.click()
        app.typeText("\r")
        XCTAssertTrue(waitUntil { self.app.textFields["task.3"].exists })
        XCTAssertEqual(app.textFields["task.2"].firstMatch.value as? String, "")
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(waitUntil { !self.app.textFields["task.3"].exists })
        XCTAssertEqual(app.textFields["task.2"].firstMatch.value as? String, "Water plants")

        // The check circle marks a task done and the count follows.
        app.buttons["task.1.check"].firstMatch.click()
        XCTAssertTrue(app.staticTexts["1 of 2 tasks done"].waitForExistence(timeout: 3))

        // Everything survives a relaunch on the same store.
        app.terminate()
        app.launch()
        XCTAssertTrue(waitUntil(timeout: 10) { (self.app.textFields["task.1"].firstMatch.value as? String) == "Buy milk" })
        XCTAssertTrue(app.staticTexts["1 of 2 tasks done"].waitForExistence(timeout: 3))
    }

    func testBlockCreatedInWeekAppearsInDay() throws {
        // On tomorrow the new block lands at 09:00; on today it would land at "now + 30 min",
        // which in the evening is exactly where `clickEmptyGrid` clicks.
        app.typeKey("t", modifierFlags: [.command, .shift])
        clickEmptyGrid()
        app.typeKey("a", modifierFlags: [])   // Add block on the selected day
        let title = app.textFields["blockEditor.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.typeText("Shared block\r")
        XCTAssertTrue(block("Shared block").waitForExistence(timeout: 5))
        clickEmptyGrid()
        app.typeKey("w", modifierFlags: [])
        XCTAssertTrue(block("Shared block").waitForExistence(timeout: 5), "block should be visible in Week")
        app.typeKey("d", modifierFlags: [])
        XCTAssertTrue(block("Shared block").waitForExistence(timeout: 5), "block should be visible in Day")
    }

    func testRecurringRoutineAndScopePrompt() throws {
        app.typeKey("t", modifierFlags: [.command, .shift])
        let col = column
        point(hour: 7, in: col).click(forDuration: 0.1, thenDragTo: point(hour: 8, in: col))
        let title = app.textFields["blockEditor.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.typeText("Gym")
        // Repeat on every day of the week via the weekday toggles.
        for day in ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"] {
            app.buttons[day].firstMatch.click()
        }
        app.buttons["Done"].firstMatch.click()
        let gym = block("Gym")
        XCTAssertTrue(gym.waitForExistence(timeout: 5))
        XCTAssertTrue(gym.label.contains("repeats weekly"), gym.label)

        // Next week has it too.
        clickEmptyGrid()
        app.typeKey("k", modifierFlags: [])
        for _ in 0..<6 { app.typeKey("k", modifierFlags: []) }
        XCTAssertTrue(block("Gym").waitForExistence(timeout: 5), "routine should appear a week later")

        // Dragging a recurring block asks for a scope; choosing This Occurrence leaves the series alone.
        block("Gym").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            .click(forDuration: 0.2, thenDragTo: point(hour: 9.6, in: col))
        let thisOccurrence = app.sheets.firstMatch.buttons["This Occurrence"].firstMatch
        XCTAssertTrue(thisOccurrence.waitForExistence(timeout: 5), "scope prompt should appear")
        thisOccurrence.click()
        _ = waitForLabel(block("Gym"), containing: "9:")   // moved later and snapped to 15 minutes
        clickEmptyGrid()
        app.typeKey("j", modifierFlags: [])
        let previousDay = waitForLabel(block("Gym"), containing: "7:00")
        XCTAssertTrue(previousDay.contains("8:00"), previousDay)
    }

    // MARK: Waiting

    @discardableResult
    private func waitForLabel(_ element: XCUIElement, containing text: String, timeout: TimeInterval = 5) -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var label = ""
        while Date() < deadline {
            if element.exists { label = element.label; if label.contains(text) { return label } }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTFail("expected label containing \(text), got \(label)")
        return label
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return condition()
    }
}
