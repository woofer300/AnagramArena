//
//  AnagramArenaTests.swift
//  AnagramArenaTests
//
//  Created by Chris Voon on 12/17/26.
//

import Foundation
import Testing
@testable import AnagramArena

private func bundledBoard(_ word: String) async throws -> Board {
    let index = try await BoardLibrary.shared.index(for: word.count)
    let key = String(word.sorted())
    let entry = try #require(index.entries.first { $0.key == key })
    return try await BoardLibrary.shared.board(for: entry)
}

struct BoardTests {
    @Test func scoring() {
        #expect((2...9).map(Scoring.points) == [0, 100, 400, 1_200, 2_000, 3_000, 4_200, 0])
    }

    @Test(arguments: [6, 7])
    func offlineIndex(size: Int) async throws {
        let index = try await BoardLibrary.shared.index(for: size)
        let entries = index.entries
        let count = [17_058, 27_555][size - 6]
        let maximum = [112_800, 290_700][size - 6]
        try #require(entries.count == count)
        #expect(entries.last?.score == maximum)
        let uniqueKeys = Set(entries.map(\.key))
        #expect(uniqueKeys.count == count)
        let canonical = uniqueKeys.allSatisfy { $0.count == size && $0 == String($0.sorted()) }
        #expect(canonical)
        let inOrder = zip(entries, entries.dropFirst()).allSatisfy { a, b in
            a.score < b.score || (a.score == b.score && a.key < b.key)
        }
        #expect(inOrder)

        #expect(index.eligible(.sparse) == 0..<count)
        #expect(index.percentile(of: maximum) == 1)
        #expect(index.eligibleRange(minimum: 0) == 0..<count)
        #expect(index.eligibleRange(minimum: maximum + 1).isEmpty)

        for fraction in 0...20 {
            let position = Double(fraction) / 20
            let entry = entries[Int((position * Double(count - 1)).rounded())]
            let threshold = entry.score
            let first = index.eligibleRange(minimum: threshold).lowerBound
            #expect(entries[first].score >= threshold)
            #expect(first == 0 || entries[first - 1].score < threshold)
            let board = try await BoardLibrary.shared.board(for: entry)
            #expect(board.maximum == entry.score)
            let hasFullWord = board.solutions.contains { $0.count == size }
            #expect(hasFullWord)
        }
        let expectedCounts = size == 6 ? [17_058, 1_711, 516, 173, 18] : [27_555, 2_757, 827, 277, 28]
        #expect(Quality.presets.map { index.eligible($0).count } == expectedCounts)
        #expect(index.eligible(.rich) == index.eligible(.oldExceptional))
        for preset in Quality.presets + Quality.legacy {
            let range = index.eligible(preset)
            let first = entries[range.lowerBound]
            #expect(index.percentile(of: first.score) >= preset.threshold)
            if range.lowerBound > 0 {
                #expect(index.percentile(of: entries[range.lowerBound - 1].score) < preset.threshold)
            }
            #expect(index.pick(preset).score >= first.score)
        }
    }

    @Test func lowerBoundKeepsAllTiesIncludingMaximum() {
        let index = BoardIndex(entries: [1, 2, 2, 2, 5, 5].enumerated().map {
            BoardIndex.Entry(score: $0.element, key: String($0.offset))
        })
        #expect(index.eligibleRange(minimum: 2) == 1..<6)
        #expect(index.eligibleRange(minimum: 3) == 4..<6)
        #expect(index.eligible(.elite) == 4..<6)
    }

    @Test(arguments: ["anagram_arena_words", "slurs"])
    func bundledWordLengths(_ name: String) throws {
        let url = try #require(Bundle.main.url(forResource: name, withExtension: "txt"))
        let words = try Data(contentsOf: url).split(separator: 10)
        let valid = words.allSatisfy { (3...7).contains($0.count) }
        #expect(valid)
    }

    @Test func eightLetterBoardsAreRetired() async throws {
        let config = GameConfig(size: 8)
        #expect(!GameMode.allCases.contains(where: config.valid))
        await #expect(throws: MatchError.incompatible) { try await BoardLibrary.shared.prepare(config) }
        let board = Board(key: "AEGILNRT", solutions: ["TRIANGLE"], mask: WordMask([]))
        let plan = MatchPlan(mode: .solo, config: config, board: board, percentile: 1)
        var record = MatchRecord(plan: plan, me: .guest)
        #expect(throws: MatchError.incompatible) { try record.begin() }
        let saved = SavedMatch(record: record, detail: MatchDetail(solutions: board.solutions))
        let archived = try await BoardLibrary.shared.historicalBoard(saved)
        #expect(archived.maximum == 4_200)
    }

    @Test func pollensAndRapidResubmission() async throws {
        let board = try await bundledBoard("POLLENS")
        #expect(board.solutions.count == 93)
        #expect(board.maximum == 55_700)
        #expect(board.preview == "\u{2248}56k max score")
        let now = ContinuousClock.now
        var round = Round(board: board, seconds: 30, start: now)
        let homes = round.homes

        for attempt in 0..<10 {
            try round.spell("POLLS", at: now)
            #expect(round.canSubmit)
            let event = round.apply(.submit, at: now)
            guard case .submitted(let response) = event else {
                Issue.record("Submission missing")
                return
            }
            #expect(response.message == (attempt == 0 ? "POLLS (+1200)" : "POLLS (Already used)"))
            #expect(round.score == 1_200)
            #expect(round.found == ["POLLS"])
            #expect(round.selection.isEmpty)
            #expect(!round.canSubmit)
            #expect(round.apply(.submit, at: now) == nil)
            #expect(round.homes == homes)
        }
    }

    @Test func realMaskedSolutionStillScores() async throws {
        let url = try #require(Bundle.main.url(forResource: "slurs", withExtension: "txt"))
        let words = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        let word = String(try #require(words.first { $0.count == 7 }))
        let board = try await bundledBoard(word)
        var round = Round(board: board, seconds: nil)
        try round.spell(word)
        guard case .submitted(let submission) = round.apply(.submit) else {
            Issue.record("Missing masked feedback")
            return
        }
        let masked = String(word.prefix(1)) + "******"
        #expect(submission.displayWord == masked)
        #expect(submission.verdict == .scored(3_000))
        #expect(board.mask.display(word.lowercased()) == masked.lowercased())
        #expect(round.found.contains(word))
        try round.spell(word)
        #expect(round.apply(.submit) == .submitted(Submission(displayWord: masked, verdict: .duplicate)))
        #expect(round.score == 3_000)
    }
}
