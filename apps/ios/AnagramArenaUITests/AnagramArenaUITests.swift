//
//  AnagramArenaUITests.swift
//  AnagramArenaUITests
//
//  Created by Chris Voon on 12/17/26.
//

import Foundation
import XCTest

@MainActor
final class AnagramArenaUITests: XCTestCase {
    private lazy var app = XCUIApplication()

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launch(_ arguments: [String]) {
        app.launchArguments = ["-onboardingComplete", "YES"] + arguments
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        if app.buttons["home"].exists { app.buttons["home"].tap() }
        XCTAssertTrue(app.buttons["solo"].waitForExistence(timeout: 10))
        app.buttons["solo"].tap()
        XCTAssertTrue(app.buttons["start"].wait(for: \.isEnabled, toEqual: true, timeout: 10))
    }

    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot(), quality: .original)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func bank(_ column: Int) -> XCUIElement {
        app.buttons["bank.\(column)"]
    }

    func testSkipAndReplayTutorialFromSettings() {
        app.launchArguments = ["-onboardingComplete", "NO"]
        app.launch()
        let buttons = app.buttons
        XCTAssertTrue(buttons["skipTutorial"].waitForExistence(timeout: 8))
        buttons["skipTutorial"].tap()
        XCTAssertTrue(buttons["solo"].waitForExistence(timeout: 4))
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(buttons["Settings"].waitForExistence(timeout: 8))
        XCTAssertFalse(buttons["How to play"].exists)
        snapshot("Home after skip")
        buttons["Settings"].tap()
        buttons["howToPlay"].tap()
        XCTAssertTrue(bank(1).waitForExistence(timeout: 4))
        XCTAssertFalse(buttons["learnToPlay"].exists)
        bank(1).tap()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 4))
        app.activate()
        XCTAssertTrue(buttons["word.0"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["finalScore"].exists)
        snapshot("How to play")
        buttons["skipTutorial"].tap()
        XCTAssertTrue(buttons["solo"].waitForExistence(timeout: 4))
        buttons["Settings"].tap()
        buttons["howToPlay"].tap()
        XCTAssertTrue(bank(1).waitForExistence(timeout: 4))
        XCTAssertFalse(buttons["word.0"].exists)
        buttons["skipTutorial"].tap()
        XCTAssertTrue(buttons["solo"].waitForExistence(timeout: 4))
    }

    func testTutorialToStandardSolo() {
        app.launchArguments = ["-onboardingComplete", "NO", "-letters", "6", "-seconds", "0", "-pool", "250"]
        app.launch()
        let buttons = app.buttons
        XCTAssertTrue(buttons["learnToPlay"].waitForExistence(timeout: 8))
        snapshot("Welcome")
        buttons["learnToPlay"].tap()
        XCTAssertTrue(bank(6).waitForExistence(timeout: 4))
        XCTAssertFalse(bank(7).exists || app.staticTexts["timer"].exists || buttons["Forfeit"].exists)
        snapshot("Tutorial start")
        for letter in [1, 3, 5] { bank(letter).tap() }
        snapshot("Tutorial submit")
        buttons["submit"].tap()
        XCTAssertEqual(app.staticTexts["score"].value as? String, "100")
        snapshot("Tutorial longer word")
        for letter in [1, 3, 5, 0] { bank(letter).tap() }
        buttons["submit"].tap()
        XCTAssertEqual(app.staticTexts["score"].value as? String, "500")
        for letter in [0, 1, 2] { bank(letter).tap() }
        snapshot("Tutorial return")
        buttons["word.1"].tap()
        XCTAssertTrue(bank(1).exists && buttons["word.1"].label.hasPrefix("O"))
        snapshot("Tutorial shuffle")
        buttons["shuffle"].tap()
        XCTAssertFalse(buttons["word.0"].exists)
        XCTAssertTrue(buttons["finishTutorial"].waitForExistence(timeout: 3))
        snapshot("Tutorial ready")
        buttons["finishTutorial"].tap()
        XCTAssertTrue(buttons["startSolo"].waitForExistence(timeout: 5))
        XCTAssertTrue(buttons["tutorialHome"].isHittable)
        snapshot("Tutorial complete")
        buttons["startSolo"].tap()
        XCTAssertTrue(app.staticTexts["timer"].waitForExistence(timeout: 4))
        XCTAssertTrue(bank(6).exists && !bank(7).exists)
        XCTAssertEqual(app.staticTexts["wordCount"].label, "0 words found")
        XCTAssertFalse(buttons["skipTutorial"].exists)
        snapshot("Tutorial solo")
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 4))
        app.activate()
        XCTAssertTrue(app.staticTexts["timer"].waitForExistence(timeout: 4))
        endTimedRound()
        XCTAssertTrue(app.staticTexts["finalScore"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["7 letters \u{00b7} 60s \u{00b7} Top 1,000"].exists)
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(buttons["solo"].waitForExistence(timeout: 8))
    }

    func testTutorialHomeLeavesRecentGamesAlone() {
        launch(["-letters", "8", "-seconds", "0", "-pool", "250"])
        let buttons = app.buttons
        XCTAssertTrue(buttons["size.7"].isSelected && buttons["time.practice"].isSelected)
        XCTAssertEqual(app.staticTexts["threshold"].label, "Top 250")
        buttons["start"].tap()
        buttons["finish"].tap()
        XCTAssertTrue(buttons["home"].waitForExistence(timeout: 4))
        buttons["home"].tap()
        let rows = buttons.matching(identifier: "matchRow")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 4))
        let previous = rows.allElementsBoundByIndex.map(\.label)

        buttons["Settings"].tap()
        buttons["howToPlay"].tap()
        XCTAssertTrue(bank(4).waitForExistence(timeout: 4))
        // Edit early, then find the longer word first.
        bank(4).tap()
        buttons["word.0"].tap()
        for word in [[1, 3, 5, 0], [1, 3, 5]] {
            for column in word { bank(column).tap() }
            buttons["submit"].tap()
        }
        buttons["shuffle"].tap()
        buttons["finishTutorial"].tap()
        XCTAssertTrue(buttons["tutorialHome"].waitForExistence(timeout: 4))
        buttons["tutorialHome"].tap()
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 4))
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.label), previous)
    }

    func testPracticeAnswersAndReplay() {
        launch(["-letters", "6", "-seconds", "0", "-pool", "50"])
        let buttons = app.buttons
        snapshot("Six-letter setup")
        buttons["start"].tap()
        XCTAssertTrue(bank(5).waitForExistence(timeout: 3))
        XCTAssertFalse(bank(6).exists)
        let original = (0..<6).map { bank($0).label.prefix(1) }.sorted()
        for index in 0..<6 {
            XCTAssertTrue(bank(index).isHittable)
        }
        XCTAssertFalse(buttons["submit"].isEnabled)
        snapshot("Practice")
        for index in [0, 5, 3] { bank(index).tap() }
        XCTAssertTrue(buttons["word.2"].exists)
        XCTAssertFalse(buttons["clear"].exists)
        XCTAssertTrue(buttons["submit"].isEnabled)
        snapshot("Selected")
        buttons["word.1"].tap()
        XCTAssertFalse(buttons["submit"].isEnabled)
        XCTAssertTrue(bank(5).exists)
        buttons["shuffle"].tap()
        XCTAssertFalse(buttons["word.0"].exists)
        buttons["finish"].tap()
        XCTAssertTrue(buttons["answers"].waitForExistence(timeout: 3))
        buttons["answers"].tap()
        XCTAssertTrue(buttons["filter.Missed"].waitForExistence(timeout: 5))
        buttons["filter.Missed"].tap()
        let first = app.descendants(matching: .any).matching(identifier: "answerWord").firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 3))
        let word = first.label
        XCTAssertEqual(word.count, 6)
        XCTAssertFalse(word.contains("*"))
        snapshot("Missed words")
        app.scrollViews["solutions"].swipeUp()
        XCTAssertTrue(!first.isHittable || first.label != word)
        buttons["closeAnswers"].tap()
        XCTAssertTrue(buttons["closeAnswers"].waitForNonExistence(timeout: 4))
        buttons["replay"].tap()
        XCTAssertTrue(bank(5).waitForExistence(timeout: 3))
        let replay = (0..<6).map { bank($0).label.prefix(1) }.sorted()
        XCTAssertEqual(replay, original)

        // Play a word taken from the actual Answers sheet, not a seeded fixture.
        for letter in word {
            let tile = buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bank.' AND label BEGINSWITH %@",
                                                    String(letter))).firstMatch
            XCTAssertTrue(tile.exists)
            tile.tap()
        }
        buttons["submit"].tap()
        snapshot("Submission")
        XCTAssertEqual(app.staticTexts["wordCount"].label, "1 word found")
        XCTAssertFalse(buttons["submit"].isEnabled)
        buttons["finish"].tap()
        XCTAssertTrue(app.staticTexts["finalScore"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["finalScore"].label, 2_000.formatted())
        snapshot("Scored results")
        buttons["answers"].tap()
        buttons["filter.Found"].tap()
        XCTAssertEqual(first.label, word)
        buttons["closeAnswers"].tap()
        buttons["newBoard"].tap()
        XCTAssertTrue(bank(5).waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["wordCount"].label, "0 words found")
        buttons["finish"].tap()
        buttons["home"].tap()
        XCTAssertTrue(buttons["solo"].waitForExistence(timeout: 3))
    }

    func testCustomTimedRound() {
        launch(["-letters", "7", "-pool", "1000", "-seconds", "60", "-sound", "YES"])
        let buttons = app.buttons
        let poolLabel = app.staticTexts["threshold"].label
        buttons["time.60"].tap()
        buttons["time.custom"].tap()
        let field = app.textFields["secondsInput"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertFalse(buttons["setTime"].isEnabled)
        field.tap()
        field.typeText("5")
        snapshot("Custom time")
        buttons["setTime"].tap()
        XCTAssertEqual(app.staticTexts["threshold"].label, poolLabel)
        snapshot("Seven-letter setup")
        buttons["start"].tap()
        XCTAssertTrue(bank(6).waitForExistence(timeout: 2))
        XCTAssertFalse(bank(7).exists)
        XCTAssertTrue(app.staticTexts["timer"].exists)
        snapshot("Timed play")
        bank(0).tap()
        bank(1).tap()
        XCTAssertFalse(buttons["submit"].isEnabled)
        XCTAssertTrue(app.staticTexts["timer"].wait(for: \.label, toEqual: "00:00", timeout: 6))
        snapshot("Time up")
        XCTAssertTrue(buttons["answers"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["timer"].waitForNonExistence(timeout: 2))
        XCTAssertEqual(app.staticTexts["finalScore"].label, "0")
        snapshot("Timed results")
        buttons["answers"].tap()
        XCTAssertTrue(buttons["filter.Missed"].waitForExistence(timeout: 5))
        buttons["closeAnswers"].tap()
        XCTAssertTrue(buttons["closeAnswers"].waitForNonExistence(timeout: 4))
        buttons["watchReplay"].tap()
        XCTAssertTrue(buttons["playPause"].waitForExistence(timeout: 4))
        XCTAssertEqual(buttons["playPause"].label, "Pause")
        XCTAssertTrue(buttons["Mute replay"].exists)
        buttons["Forward five seconds"].tap()
        XCTAssertEqual(app.sliders["Playback position"].normalizedSliderPosition, 1)
        XCTAssertTrue(app.staticTexts["Finished"].exists)
        snapshot("Timed replay")
        buttons["closeReplay"].tap()
        XCTAssertTrue(buttons["replay"].waitForExistence(timeout: 4))
        buttons["replay"].tap()
        XCTAssertTrue(app.staticTexts["timer"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["wordCount"].label, "0 words found")
        XCTAssertFalse(buttons["submit"].isEnabled)
        XCTAssertNotEqual(app.staticTexts["timer"].label, "00:00")
        endTimedRound()
        XCTAssertTrue(buttons["answers"].waitForExistence(timeout: 4))
    }

    func testPreferencesAndBoardConstraints() throws {
        launch([])
        let buttons = app.buttons
        let sound = buttons["sound"]
        let haptics = buttons["haptics"]
        let originalSound = try XCTUnwrap(sound.value as? String)
        let originalHaptics = try XCTUnwrap(haptics.value as? String)
        let poolLabel = app.staticTexts["threshold"]
        let initial = poolLabel.label
        sound.tap()
        XCTAssertNotEqual(sound.value as? String, originalSound)
        XCTAssertEqual(haptics.value as? String, originalHaptics)
        haptics.tap()
        XCTAssertNotEqual(haptics.value as? String, originalHaptics)
        buttons["time.90"].tap()
        XCTAssertEqual(poolLabel.label, initial)

        let slider = app.descendants(matching: .any)["poolSlider"]
        func point(_ fraction: CGFloat) -> XCUICoordinate {
            slider.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5))
        }
        for (position, value) in [(0.03, "All boards"), (0.25, "Top 5,000"),
                                  (0.5, "Top 1,000"), (0.75, "Top 250")] {
            point(position).tap()
            XCTAssertEqual(slider.value as? String, value)
            XCTAssertTrue(buttons["start"].wait(for: \.isEnabled, toEqual: true, timeout: 5))
        }
        let sameStop = poolLabel.label
        point(0.71).tap()
        XCTAssertEqual(poolLabel.label, sameStop)
        point(0.73).press(forDuration: 0.1, thenDragTo: point(0.04))
        XCTAssertEqual(slider.value as? String, "All boards")
        point(0.04).press(forDuration: 0.1, thenDragTo: point(0.96))
        XCTAssertEqual(slider.value as? String, "Top 50")
        XCTAssertFalse(buttons["size.8"].exists)
        for size in [7, 6] {
            buttons["size.\(size)"].tap()
            XCTAssertTrue(buttons["start"].wait(for: \.isEnabled, toEqual: true, timeout: 5))
            XCTAssertEqual(app.staticTexts["threshold"].label, "Top 50")
        }
        snapshot("Top 50 setup")
        app.terminate()
        launch([])
        XCTAssertTrue(buttons["size.6"].isSelected && buttons["time.90"].isSelected)
        XCTAssertEqual(app.staticTexts["threshold"].label, "Top 50")
        XCTAssertNotEqual(sound.value as? String, originalSound)
        XCTAssertNotEqual(haptics.value as? String, originalHaptics)
        sound.tap()
        haptics.tap()
        point(0.04).tap()
        buttons["size.7"].tap()
        buttons["time.60"].tap()
        XCTAssertEqual(app.staticTexts["threshold"].label, "All boards")
        point(0.5).tap()
        XCTAssertEqual(slider.value as? String, "Top 1,000")
        XCTAssertTrue(buttons["start"].wait(for: \.isEnabled, toEqual: true, timeout: 4))
        snapshot("Default setup")
        XCTAssertFalse(buttons["How to play"].exists)
    }

    private func endTimedRound() {
        app.buttons["finish"].tap()
        let end = app.alerts.buttons["End Round"]
        XCTAssertTrue(end.waitForExistence(timeout: 3))
        end.tap()
    }

    func testBackgroundResumesPractice() { resumeRound(seconds: 0) }
    func testBackgroundResumesTimedRound() { resumeRound(seconds: 60) }

    private func resumeRound(seconds: Int) {
        launch(["-seconds", String(seconds), "-letters", "6", "-pool", "0"])
        app.buttons["start"].tap()
        XCTAssertTrue(bank(5).waitForExistence(timeout: 3))
        bank(0).tap()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.buttons["word.0"].waitForExistence(timeout: 4))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["word.0"].waitForExistence(timeout: 5))
        if seconds > 0 {
            app.buttons["finish"].tap()
            app.alerts.buttons["Keep Playing"].tap()
            endTimedRound()
        } else {
            app.buttons["finish"].tap()
        }
        XCTAssertTrue(app.staticTexts["finalScore"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["finalScore"].label, "0")
        XCTAssertTrue(app.buttons["replay"].exists)
        XCTAssertFalse(app.buttons["finish"].exists)
        XCTAssertFalse(app.staticTexts["timer"].exists)
        if seconds > 0 {
            app.buttons["watchReplay"].tap()
            let timeline = app.sliders["Playback position"]
            XCTAssertTrue(timeline.waitForExistence(timeout: 4))
            timeline.adjust(toNormalizedSliderPosition: 1)
            XCTAssertTrue(app.staticTexts["-00:00"].waitForExistence(timeout: 2))
            snapshot("Early finish replay end")
        }
    }

    func testInteractiveReplay() {
        launch(["-letters", "7", "-seconds", "0", "-pool", "1000", "-sound", "NO"])
        let buttons = app.buttons
        buttons["start"].tap()
        XCTAssertTrue(bank(0).waitForExistence(timeout: 4))
        bank(0).tap()
        bank(1).tap()
        buttons["shuffle"].tap()
        buttons["finish"].tap()
        XCTAssertTrue(buttons["watchReplay"].waitForExistence(timeout: 4))
        buttons["watchReplay"].tap()
        XCTAssertTrue(buttons["playPause"].waitForExistence(timeout: 4))
        buttons["playPause"].tap()
        XCTAssertEqual(buttons["playPause"].label, "Play")
        snapshot("Solo replay")
        XCTAssertFalse(buttons["Unmute replay"].isEnabled)
        let timeline = app.sliders["Playback position"]
        XCTAssertTrue(timeline.waitForExistence(timeout: 3))
        XCTAssertGreaterThan(timeline.normalizedSliderPosition, 0)
        timeline.adjust(toNormalizedSliderPosition: 0.5)
        snapshot("Scrubbed replay")
        XCTAssertEqual(timeline.normalizedSliderPosition, 0.5, accuracy: 0.1)
        let chart = app.descendants(matching: .any)["replayChart"]
        let middle = chart.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5))
        let later = chart.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        middle.press(forDuration: 0.1, thenDragTo: later)
        XCTAssertEqual(timeline.normalizedSliderPosition, 0.83, accuracy: 0.08)
        XCTAssertEqual(buttons["playPause"].label, "Play")
        snapshot("Chart scrub")
        buttons["Back five seconds"].tap()
        XCTAssertLessThan(timeline.normalizedSliderPosition, 0.5)
        buttons["playPause"].tap()
        buttons["closeReplay"].tap()
        XCTAssertTrue(buttons["home"].waitForExistence(timeout: 4))
    }

    func testBookmarkFromFilteredHistory() {
        launch(["-letters", "7", "-seconds", "0", "-pool", "1000"])
        let buttons = app.buttons
        buttons["start"].tap()
        XCTAssertTrue(buttons["finish"].waitForExistence(timeout: 4))
        buttons["finish"].tap()
        XCTAssertTrue(buttons["bookmark"].waitForExistence(timeout: 4))
        buttons["bookmark"].tap()
        XCTAssertTrue(buttons["bookmark"].isSelected)
        buttons["home"].tap()
        XCTAssertTrue(buttons["matchRow"].firstMatch.waitForExistence(timeout: 5))
        buttons["See all"].tap()
        XCTAssertTrue(buttons["Bookmarked games"].waitForExistence(timeout: 4))
        buttons["Bookmarked games"].tap()
        XCTAssertTrue(buttons["matchRow"].firstMatch.waitForExistence(timeout: 4))
        snapshot("Bookmarked history")
        buttons["matchRow"].firstMatch.tap()
        XCTAssertTrue(buttons["bookmark"].waitForExistence(timeout: 4))
        XCTAssertTrue(buttons["bookmark"].isSelected)
        buttons["home"].tap()
        XCTAssertTrue(buttons["Bookmarked games"].waitForExistence(timeout: 4))
        XCTAssertTrue(buttons["Bookmarked games"].isSelected)
        let bookmark = buttons["bookmark"].firstMatch
        XCTAssertTrue(bookmark.waitForExistence(timeout: 4))
        XCTAssertTrue(bookmark.isSelected)
        bookmark.tap()
        buttons["Bookmarked games"].tap()
        XCTAssertTrue(buttons["matchRow"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertFalse(buttons["Bookmarked games"].isSelected)
        XCTAssertFalse(buttons["bookmark"].firstMatch.isSelected)
    }

    func testCareerNavigation() {
        launch(["-letters", "7", "-seconds", "0", "-pool", "1000"])
        let buttons = app.buttons
        buttons["start"].tap()
        XCTAssertTrue(buttons["finish"].waitForExistence(timeout: 4))
        buttons["finish"].tap()
        XCTAssertTrue(buttons["home"].waitForExistence(timeout: 4))
        buttons["home"].tap()
        XCTAssertTrue(buttons["See all"].waitForExistence(timeout: 5))
        snapshot("Home")
        buttons["See all"].tap()
        XCTAssertTrue(buttons["History filters"].waitForExistence(timeout: 4))
        snapshot("Game history")
        buttons["History filters"].tap()
        XCTAssertTrue(buttons["Done"].waitForExistence(timeout: 3))
        snapshot("History filters")
        let bookmarks = app.switches["Bookmarks only"]
        bookmarks.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        expectSwitch(bookmarks, on: true)
        snapshot("Bookmarked filters")
        buttons["resetFilters"].tap()
        expectSwitch(bookmarks, on: false)
        buttons["Done"].tap()
        buttons["Overview"].tap()
        XCTAssertTrue(app.staticTexts["Unique words"].waitForExistence(timeout: 4))
        snapshot("Career overview")
        buttons["Performance"].tap()
        XCTAssertTrue(app.staticTexts["Average score"].waitForExistence(timeout: 5))
        snapshot("Career performance")
        buttons["Filters"].tap()
        let dates = app.switches["Date range"]
        XCTAssertTrue(dates.waitForExistence(timeout: 3))
        dates.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        expectSwitch(dates, on: true)
        snapshot("Performance filters")
        buttons["resetFilters"].tap()
        expectSwitch(dates, on: false)
        buttons["Done"].tap()
        app.swipeUp()
        snapshot("Speed and accuracy")
        app.swipeUp()
        snapshot("Distribution")
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["Average round"].isHittable)
        snapshot("Round progression")
        buttons["Overview"].tap()
        XCTAssertTrue(app.staticTexts["Unique words"].isHittable)
        buttons["Performance"].tap()
        XCTAssertTrue(buttons["Default setup"].isHittable)
        XCTAssertTrue(app.staticTexts["Average score"].exists)

        let tabs = app.tabBars.buttons
        tabs["Home"].tap()
        XCTAssertTrue(buttons["See all"].exists)
        tabs["Friends"].tap()
        tabs["Career"].tap()
        XCTAssertTrue(app.staticTexts["Average score"].exists)
        buttons["History"].tap()
        XCTAssertTrue(buttons["matchRow"].firstMatch.exists)
        tabs["Friends"].tap()
        tabs["Career"].tap()
        XCTAssertTrue(buttons["matchRow"].firstMatch.exists)
    }

    private func expectSwitch(_ control: XCUIElement, on: Bool) {
        let state = NSPredicate(format: "value == %@", on ? "1" : "0")
        wait(for: [expectation(for: state, evaluatedWith: control)], timeout: 3)
    }

    func testSettingsAndOfflineAccess() {
        app.launchArguments = ["-onboardingComplete", "YES"]
        app.launch()
        let buttons = app.buttons
        XCTAssertTrue(buttons["Settings"].waitForExistence(timeout: 10))
        buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["History sync"].waitForExistence(timeout: 3))
        snapshot("Settings")
        buttons["Done"].tap()
        XCTAssertTrue(buttons["solo"].waitForExistence(timeout: 4))
        buttons["Play Online"].tap()
        XCTAssertTrue(buttons["Back"].waitForExistence(timeout: 4))
        snapshot("Online access")
        buttons["Back"].tap()
        buttons["solo"].tap()
        XCTAssertTrue(buttons["start"].waitForExistence(timeout: 6))
    }
}
