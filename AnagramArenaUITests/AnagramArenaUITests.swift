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
        try launch(["-letters", "8", "-seconds", "0", "-percentile", "1"])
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
        buttons["filter.Missed"].tap()
        let first = app.descendants(matching: .any).matching(identifier: "answerWord").firstMatch
        try #require(first.waitForExistence(timeout: 3))
        let word = first.label
        try #require(word.count == 8 && !word.contains("*"))
        snapshot("Missed words")
        app.scrollViews["solutions"].swipeUp()
        #expect(!first.isHittable || first.label != word)
        buttons["closeAnswers"].tap()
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
        #expect(buttons["start"].waitForExistence(timeout: 3))
    }

    @Test func customTimedRound() throws {
        defer { app.terminate() }
        try launch(["-letters", "7", "-percentile", "0.5"])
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
        for i in 0..<3 { bank(i).tap() }
        buttons["submit"].tap()
        try #require(buttons["answers"].waitForExistence(timeout: 7))
        snapshot("Timed results")
        buttons["answers"].tap()
        #expect(buttons["filter.Missed"].exists)
        buttons["closeAnswers"].tap()
        buttons["replay"].tap()
        try #require(app.staticTexts["timer"].waitForExistence(timeout: 2))
        #expect(app.staticTexts["wordCount"].label == "0 words found")
        #expect(!buttons["submit"].isEnabled)
    }

    @Test func backgroundForfeitsPractice() throws {
        defer { app.terminate() }
        try launch(["-seconds", "0", "-letters", "6", "-percentile", "0"])
        app.buttons["start"].tap()
        try #require(bank(5).waitForExistence(timeout: 3))
        bank(0).tap()
        XCUIDevice.shared.press(.home)
        try #require(app.wait(for: .runningBackground, timeout: 3))
        app.activate()
        #expect(app.buttons["start"].waitForExistence(timeout: 5))
        #expect(!app.buttons["finish"].exists)
    }
}
