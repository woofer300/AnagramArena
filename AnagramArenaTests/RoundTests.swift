import Testing
@testable import AnagramArena

extension Round {
    mutating func spell(_ word: String, at time: ContinuousClock.Instant = .now) throws {
        for letter in word {
            let column = try #require(homes.firstIndex {
                board.letters[$0] == letter && !selection.contains($0)
            })
            let event = apply(.tap(.bank(column)), at: time)
            #expect(event == .selected)
        }
    }
}

struct RoundTests {
    private let board = Board(
        key: "AEGHHOU", solutions: ["HOG", "HUE", "HUGE", "HUG"], mask: WordMask(["hug"])
    )

    @Test func repeatedLettersAndClosingMiddleGap() throws {
        var round = Round(board: board, seconds: nil)
        try round.spell("HH")
        #expect(!round.canSubmit)
        #expect(round.apply(.submit) == nil)
        #expect(Set(round.selection).count == 2)
        let middle = round.selection[1]
        let home = try #require(round.homes.firstIndex(of: middle))
        #expect(round.tile(at: .bank(home)) == nil)
        #expect(round.apply(.tap(.bank(home))) == nil)
        try round.spell("OG")
        #expect(round.found.isEmpty)
        #expect(round.apply(.tap(.word(1))) == .returned)
        #expect(round.tile(at: .bank(home)) == middle)
        #expect(round.tile(at: .word(3)) == nil)
        #expect(String(round.selection.map { board.letters[$0] }) == "HOG")
        #expect(round.apply(.submit) == .submitted(Submission(displayWord: "HOG", verdict: .scored(100))))
    }

    @Test func shuffleRehomesEveryTileAndPreservesProgress() throws {
        var round = Round(board: board, seconds: 90)
        let deadline = round.deadline
        try round.spell("HUE")
        round.apply(.submit)
        for _ in 0..<20 {
            let homes = round.homes
            try round.spell("HHG")
            #expect(round.apply(.shuffle) == .shuffled)
            #expect(round.selection.isEmpty)
            #expect(round.homes.sorted() == Array(board.letters.indices))
            for i in homes.indices {
                #expect(homes[i] != round.homes[i])
                #expect(round.slot(for: round.homes[i]) == .bank(i))
            }
            #expect(round.deadline == deadline)
            #expect(round.score == 100)
            #expect(round.found == ["HUE"])
        }
    }

    @Test func explicitSubmissionsMaskingAndResultOrder() throws {
        var round = Round(board: board, seconds: nil)
        for (word, message) in [
            ("HUE", "HUE (+100)"), ("HOG", "HOG (+100)"), ("UHOE", "UHOE (Not in the vocabulary)"),
            ("HOG", "HOG (Already used)"), ("HUG", "H** (+100)"), ("HUGE", "HUGE (+400)")
        ] {
            try round.spell(word)
            #expect(round.canSubmit)
            guard case .submitted(let submission) = round.apply(.submit) else {
                Issue.record("Missing feedback")
                return
            }
            #expect(submission.message == message)
            #expect(round.selection.isEmpty)
        }
        #expect(round.score == 700)
        #expect(round.secondsLeft(at: .now) == nil)
        #expect(round.result == nil)
        round.apply(.finishPractice)
        let result = try #require(round.result)
        #expect(result.scoredWords == ["HUGE", "HOG", "HUE", "HUG"])
        #expect(result.pointsFraction == 1)
        #expect(result.wordsFraction == 1)
        #expect(round.apply(.tap(.bank(0))) == nil)

        let replay = Round(board: result.board, seconds: nil)
        #expect(replay.score == 0)
        #expect(replay.found.isEmpty)
        #expect(replay.selection.isEmpty)
        #expect(replay.end == nil)
    }

    @Test func exactDeadlineBeatsStaleDisplay() throws {
        let start = ContinuousClock.now
        var round = Round(board: board, seconds: 1, start: start)
        let lastInstant = start + .seconds(1) - .nanoseconds(1)
        #expect(round.secondsLeft(at: lastInstant) == 1)
        round.apply(.finishPractice, at: start)
        try round.spell("HOG", at: start)
        var before = round
        before.apply(.submit, at: lastInstant)
        #expect(before.score == 100)
        #expect(before.checkTime(at: start + .seconds(1)) == nil)
        let result = try #require(before.result)
        #expect(result.wordsFraction == 0.25)
        #expect(result.pointsFraction == 100.0 / 700.0)

        for action: Round.Action in [.submit, .shuffle, .tap(.bank(0)), .tap(.word(1))] {
            var copy = round
            let expiry = copy.apply(action, at: start + .seconds(1))
            #expect(expiry == .submitted(Submission(displayWord: "HOG", verdict: .scored(100))))
            #expect(copy.end == .timeUp)
            #expect(copy.result?.score == 100)
            #expect(copy.selection.isEmpty)
            #expect(copy.homes == round.homes)
            #expect(copy.apply(.submit, at: start + .seconds(1)) == nil)
            #expect(copy.secondsLeft(at: start + .seconds(2)) == 0)
        }
    }

    @Test func expirySubmitsOnlyThePendingLettersOnce() throws {
        let start = ContinuousClock.now
        for (word, message) in [
            ("H", "H (Not in the vocabulary)"), ("HO", "HO (Not in the vocabulary)"),
            ("UHOE", "UHOE (Not in the vocabulary)"), ("HOG", "HOG (Already used)"),
            ("HUG", "H** (+100)")
        ] {
            var round = Round(board: board, seconds: 5, start: start)
            try round.spell("HOG", at: start)
            round.apply(.submit, at: start)
            try round.spell(word, at: start)
            guard case .submitted(let submission) = round.checkTime(at: start + .seconds(5)) else {
                Issue.record("Missing timeout submission")
                continue
            }
            #expect(submission.message == message)
            #expect(round.selection.isEmpty)
            #expect(round.checkTime(at: start + .seconds(6)) == nil)
            #expect(round.result?.scoredWords == (word == "HUG" ? ["HOG", "HUG"] : ["HOG"]))
        }
    }

    @Test(arguments: [nil, 60] as [Int?])
    func backgroundKeepsOnlySubmittedWords(seconds: Int?) throws {
        var round = Round(board: board, seconds: seconds)
        try round.spell("HOG")
        round.apply(.submit)
        try round.spell("HUE")
        round.apply(.forfeit)
        round.apply(.submit)
        round.apply(.finishPractice)
        round.checkTime(at: .now + .seconds(100))
        #expect(round.end == .forfeited)
        #expect(round.result?.score == 100)
        #expect(round.result?.scoredWords == ["HOG"])
    }
}
