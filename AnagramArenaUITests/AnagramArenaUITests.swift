//
//  AnagramArenaUITests.swift
//  AnagramArenaUITests
//
//  Created by Chris Voon on 12/17/26.
//

import Foundation
import Testing
import XCUIAutomation

@Suite(.serialized)
@MainActor
struct AnagramArenaUITests {
    let app = XCUIApplication()

    private func launch(_ arguments: [String]) throws {
        app.launchArguments = arguments
        app.launch()
        try #require(app.wait(for: .runningForeground, timeout: 10))
        try #require(app.buttons["solo"].waitForExistence(timeout: 10))
        app.buttons["solo"].tap()
        try #require(app.staticTexts["boardPreview"].waitForExistence(timeout: 10))
    }

    private func snapshot(_ name: String) {
        Attachment.record(XCUIScreen.main.screenshot().pngRepresentation, named: "\(name).png")
    }

    private func bank(_ column: Int) -> XCUIElement {
        app.buttons["bank.\(column)"]
    }

    @Test func practiceAnswersAndReplay() throws {
        defer { app.terminate() }
        try launch(["-letters", "8", "-seconds", "0", "-minimum", "99"])
        let buttons = app.buttons
        snapshot("Eight-letter setup")
        buttons["start"].tap()
        try #require(bank(7).waitForExistence(timeout: 3))
        let original = (0..<8).map { bank($0).label.prefix(1) }.sorted()
        for index in 0..<8 {
            #expect(bank(index).isHittable)
        }
        #expect(!buttons["submit"].isEnabled)
        snapshot("Practice")
        for index in [0, 7, 3] { bank(index).tap() }
        try #require(buttons["word.2"].exists)
        #expect(buttons["submit"].isEnabled)
        snapshot("Selected")
        buttons["word.1"].tap()
        #expect(!buttons["submit"].isEnabled)
        #expect(bank(7).exists)
        buttons["shuffle"].tap()
        #expect(!buttons["word.0"].exists)
        buttons["finish"].tap()
        try #require(buttons["answers"].waitForExistence(timeout: 3))
        buttons["answers"].tap()
        try #require(buttons["filter.Missed"].waitForExistence(timeout: 5))
        buttons["filter.Missed"].tap()
        let first = app.descendants(matching: .any).matching(identifier: "answerWord").firstMatch
        try #require(first.waitForExistence(timeout: 3))
        let word = first.label
        try #require(word.count == 8 && !word.contains("*"))
        snapshot("Missed words")
        app.scrollViews["solutions"].swipeUp()
        #expect(!first.isHittable || first.label != word)
        buttons["closeAnswers"].tap()
        try #require(buttons["closeAnswers"].waitForNonExistence(timeout: 4))
        buttons["replay"].tap()
        try #require(bank(7).waitForExistence(timeout: 3))
        let replay = (0..<8).map { bank($0).label.prefix(1) }.sorted()
        #expect(replay == original)

        // Play a word taken from the actual Answers sheet, not a seeded fixture.
        for letter in word {
            let tile = buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bank.' AND label BEGINSWITH %@",
                                                    String(letter))).firstMatch
            try #require(tile.exists)
            tile.tap()
        }
        buttons["submit"].tap()
        snapshot("Submission")
        #expect(app.staticTexts["wordCount"].label == "1 word found")
        #expect(!buttons["submit"].isEnabled)
        buttons["finish"].tap()
        try #require(app.staticTexts["finalScore"].waitForExistence(timeout: 3))
        #expect(app.staticTexts["finalScore"].label == 4_200.formatted())
        snapshot("Scored results")
        buttons["answers"].tap()
        buttons["filter.Found"].tap()
        #expect(first.label == word)
        buttons["closeAnswers"].tap()
        buttons["newBoard"].tap()
        try #require(bank(7).waitForExistence(timeout: 3))
        #expect(app.staticTexts["wordCount"].label == "0 words found")
        buttons["finish"].tap()
        buttons["home"].tap()
        #expect(buttons["solo"].waitForExistence(timeout: 3))
    }

    @Test func customTimedRound() throws {
        defer { app.terminate() }
        try launch(["-letters", "7", "-minimum", "97", "-seconds", "60"])
        let buttons = app.buttons
        let preview = app.staticTexts["boardPreview"].label
        buttons["time.60"].tap()
        buttons["time.custom"].tap()
        let field = app.textFields["secondsInput"]
        try #require(field.waitForExistence(timeout: 3))
        #expect(!buttons["setTime"].isEnabled)
        field.tap()
        field.typeText("5")
        snapshot("Custom time")
        buttons["setTime"].tap()
        #expect(app.staticTexts["boardPreview"].label == preview)
        snapshot("Seven-letter setup")
        buttons["start"].tap()
        try #require(bank(6).waitForExistence(timeout: 2))
        #expect(!bank(7).exists)
        #expect(app.staticTexts["timer"].exists)
        snapshot("Timed play")
        bank(0).tap()
        bank(1).tap()
        #expect(!buttons["submit"].isEnabled)
        try #require(app.staticTexts["timer"].wait(for: \.label, toEqual: "00:00", timeout: 6))
        snapshot("Time up")
        try #require(buttons["answers"].waitForExistence(timeout: 4))
        try #require(app.staticTexts["timer"].waitForNonExistence(timeout: 2))
        #expect(app.staticTexts["finalScore"].label == "0")
        snapshot("Timed results")
        buttons["answers"].tap()
        try #require(buttons["filter.Missed"].waitForExistence(timeout: 5))
        buttons["closeAnswers"].tap()
        try #require(buttons["closeAnswers"].waitForNonExistence(timeout: 4))
        buttons["replay"].tap()
        try #require(app.staticTexts["timer"].waitForExistence(timeout: 4))
        #expect(app.staticTexts["wordCount"].label == "0 words found")
        #expect(!buttons["submit"].isEnabled)
        #expect(app.staticTexts["timer"].label != "00:00")
    }

    @Test func preferencesAndBoardConstraints() throws {
        defer { app.terminate() }
        try launch([])
        let buttons = app.buttons
        let sound = buttons["sound"]
        let haptics = buttons["haptics"]
        let originalSound = try #require(sound.value as? String)
        let originalHaptics = try #require(haptics.value as? String)
        let preview = app.staticTexts["boardPreview"]
        let initial = preview.label
        sound.tap()
        #expect(sound.value as? String != originalSound)
        #expect(haptics.value as? String == originalHaptics)
        haptics.tap()
        #expect(haptics.value as? String != originalHaptics)
        buttons["time.90"].tap()
        #expect(preview.label == initial)

        buttons["quality.99"].tap()
        for size in 6...8 {
            buttons["size.\(size)"].tap()
            try #require(preview.waitForExistence(timeout: 5))
            #expect(app.staticTexts["threshold"].label == "Elite")
        }
        snapshot("Elite setup")
        app.terminate()
        try launch([])
        #expect(buttons["size.8"].isSelected && buttons["time.90"].isSelected)
        #expect(app.staticTexts["threshold"].label == "Elite")
        #expect(sound.value as? String != originalSound)
        #expect(haptics.value as? String != originalHaptics)
        sound.tap()
        haptics.tap()
        buttons["quality.0"].tap()
        buttons["size.7"].tap()
        buttons["time.60"].tap()
        #expect(app.staticTexts["threshold"].label == "Any")
        buttons["quality.97"].tap()
        try #require(preview.waitForExistence(timeout: 4))
        snapshot("Default setup")
        buttons["How to play"].tap()
        try #require(buttons["Done"].waitForExistence(timeout: 3))
        snapshot("How to play")
        buttons["Done"].tap()
    }

    @Test(arguments: [0, 60])
    func backgroundEndsRoundOnReturn(seconds: Int) throws {
        defer { app.terminate() }
        try launch(["-seconds", String(seconds), "-letters", "6", "-minimum", "0"])
        app.buttons["start"].tap()
        try #require(bank(5).waitForExistence(timeout: 3))
        bank(0).tap()
        XCUIDevice.shared.press(.home)
        try #require(app.wait(for: .runningBackground, timeout: 3))
        app.activate()
        try #require(app.staticTexts["finalScore"].waitForExistence(timeout: 3))
        #expect(app.staticTexts["finalScore"].label == "0")
        #expect(app.buttons["replay"].exists)
        #expect(!app.buttons["finish"].exists)
        #expect(!app.staticTexts["timer"].exists)
    }

    @Test func interactiveReplayAndBookmark() throws {
        defer { app.terminate() }
        try launch(["-letters", "7", "-seconds", "0", "-minimum", "97"])
        let buttons = app.buttons
        buttons["start"].tap()
        try #require(bank(0).waitForExistence(timeout: 4))
        bank(0).tap()
        bank(1).tap()
        buttons["shuffle"].tap()
        buttons["finish"].tap()
        try #require(buttons["watchReplay"].waitForExistence(timeout: 4))
        buttons["bookmark"].tap()
        #expect(buttons["bookmark"].isSelected)
        buttons["watchReplay"].tap()
        try #require(buttons["playPause"].waitForExistence(timeout: 4))
        snapshot("Solo replay")
        buttons["playPause"].tap()
        buttons["closeReplay"].tap()
        try #require(buttons["home"].waitForExistence(timeout: 4))
        buttons["home"].tap()
        try #require(buttons["matchRow"].firstMatch.waitForExistence(timeout: 5))
        buttons["matchRow"].firstMatch.tap()
        try #require(buttons["bookmark"].waitForExistence(timeout: 4))
        #expect(buttons["bookmark"].isSelected)
        buttons["bookmark"].tap()
        #expect(!buttons["bookmark"].isSelected)
    }

    @Test func careerNavigation() throws {
        defer { app.terminate() }
        try launch(["-letters", "7", "-seconds", "0", "-minimum", "97"])
        let buttons = app.buttons
        buttons["start"].tap()
        try #require(buttons["finish"].waitForExistence(timeout: 4))
        buttons["finish"].tap()
        try #require(buttons["home"].waitForExistence(timeout: 4))
        buttons["home"].tap()
        try #require(buttons["See all"].waitForExistence(timeout: 5))
        snapshot("Home")
        buttons["See all"].tap()
        try #require(buttons["History filters"].waitForExistence(timeout: 4))
        snapshot("Game history")
        buttons["History filters"].tap()
        try #require(buttons["Done"].waitForExistence(timeout: 3))
        snapshot("History filters")
        buttons["Done"].tap()
        buttons["Overview"].tap()
        try #require(app.staticTexts["Unique words"].waitForExistence(timeout: 4))
        snapshot("Career overview")
        buttons["Performance"].tap()
        try #require(app.staticTexts["Average score"].waitForExistence(timeout: 5))
        snapshot("Career performance")
        app.swipeUp()
        snapshot("Speed and accuracy")
        app.swipeUp()
        snapshot("Distribution")
    }

    @Test func settingsAndOfflineAccess() throws {
        defer { app.terminate() }
        app.launch()
        let buttons = app.buttons
        try #require(buttons["Settings"].waitForExistence(timeout: 10))
        buttons["Settings"].tap()
        try #require(app.staticTexts["iCloud"].waitForExistence(timeout: 3))
        snapshot("Settings")
        buttons["Done"].tap()
        try #require(buttons["solo"].waitForExistence(timeout: 4))
        buttons["Play Online"].tap()
        try #require(buttons["Back"].waitForExistence(timeout: 4))
        snapshot("Online access")
        buttons["Back"].tap()
        buttons["solo"].tap()
        try #require(buttons["start"].waitForExistence(timeout: 6))
    }
}
