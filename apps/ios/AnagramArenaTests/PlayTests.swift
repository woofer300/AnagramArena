import CoreGraphics
import SwiftUI
import Testing
@testable import AnagramArena

@MainActor
struct PlayTests {
    private let board = Board(key: "AEGHOU", solutions: ["HOG", "HUG"], mask: WordMask([]))

    @Test func finalSelectionCountsOnceInAnIndependentRound() async throws {
        let library = BoardLibrary.shared
        let index = try await library.index(for: 7)
        let entry = try #require(index.entries.first { $0.key == String("CARTONS".sorted()) })
        let board = try await library.board(for: entry)
        let plan = MatchPlan(mode: .friend, config: GameConfig(pool: .all), board: board, rank: index.rank(of: entry.score))
        let start = ContinuousClock.now - .seconds(36)
        let date = Date.now.addingTimeInterval(-36)
        let you = PlaySession(board: board, seconds: 60, at: start, homes: plan.homes, date: date)
        let friend = PlaySession(board: board, seconds: 60, at: start, homes: plan.homes, date: date.addingTimeInterval(-3600))
        func play(_ words: [String], in session: PlaySession) throws {
            for (index, word) in words.enumerated() {
                let time = start + .seconds(2 * index + 1)
                for (step, letter) in word.enumerated() {
                    let column = try #require(plan.homes.firstIndex { board.letters[$0] == letter })
                    session.send(.tap(.bank(column)), at: time + .milliseconds(150 * step))
                }
                if word != words.last { session.send(.submit, at: time + .milliseconds(1200)) }
            }
        }
        try play(["CAT", "CATS", "CART", "ART", "SAT", "ROAST", "CARTS", "CARTON", "CORN",
                  "CARTONS", "ACT", "COST", "CAST", "ACTOR", "SCAR", "STAR"], in: you)
        try play(["ROAST", "STAR", "CAT", "CART", "ART", "CATS", "CARTON", "CARTONS", "CAST", "ACT"], in: friend)
        #expect(you.round.found.count == 15 && !you.round.found.contains("STAR"))
        try await render(PlayView(session: you, mode: .friend), name: "Arena timed round", width: 390, height: 770)
        for player in [you, friend] {
            player.handleScene(.active, at: start + .seconds(60))
            player.send(.submit, at: start + .seconds(61))
            _ = try Recording.validatedSteps(player.recording.data, result: player.recording.result, plan: plan, board: board)
        }
        #expect(you.round.found.count == 16 && you.recording.result.words.last?.word == "STAR")
        #expect(you.recording.result.words.last?.ms == 60_000 && you.recording.result.repeated == 0)
        let me = Player(id: "a", name: "mira")
        let opponent = Player(id: "b", name: "felix")
        var record = MatchRecord(plan: plan, me: me, opponent: opponent)
        record.hostID = me.id
        try record.begin(at: date)
        try record.finish(you.recording.result)
        try record.resolve(other: friend.recording.result, at: you.recording.result.finish)
        let detail = MatchDetail(solutions: board.solutions, localTape: you.recording.data, rivalTape: friend.recording.data)
        let game = try SavedMatch(record: record, detail: detail).checkedArchive(playerID: me.id)
        let arena = Arena()
        arena.me = me
        arena.center.updateAccount(me)
        try await render(ResultsView(match: game, board: board).environment(arena),
                         name: "Arena comparison", width: 390, height: 770)
    }

    @Test func timeEntryAndDisplay() {
        for invalid in ["", "-2", "0", "0.3", "1.0", "abc", " 5", "1e9"] {
            #expect(TimeEditor.parse(invalid) == nil)
        }
        #expect(TimeEditor.parse("001") == 1)
        #expect(TimeEditor.parse("6001") == 6001)
        #expect(PlayView.clockText(6001) == "100:01")
        #expect(PlayView.clockText(120) == "02:00")
        #expect(PlayView.clockText(5) == "00:05")
    }

    @Test func inactiveDoesNotPauseOrForfeit() {
        let now = ContinuousClock.now
        let session = PlaySession(board: board, seconds: 8, at: now)
        session.send(.tap(.bank(1)), at: now)
        session.handleScene(.inactive, at: now + .seconds(1))
        session.handleScene(.active, at: now + .milliseconds(4_200))
        #expect(session.round.end == nil)
        #expect(session.round.selection.count == 1)
        #expect(session.secondsLeft == 4)
        session.handleScene(.inactive, at: now + .seconds(5))
        session.handleScene(.active, at: now + .seconds(8))
        #expect(session.round.end == .timeUp)
        #expect(session.secondsLeft == 0)
        #expect(session.motion.messages.first?.submission.verdict == .invalid)
        #expect(session.motion.messages.count == 1)

        let practice = PlaySession(board: board, seconds: nil, at: now)
        practice.send(.tap(.bank(0)), at: now)
        practice.handleScene(.inactive, at: now)
        practice.handleScene(.background, at: now)
        practice.handleScene(.active, at: now + .seconds(10))
        #expect(practice.round.end == nil)
        #expect(practice.round.selection.count == 1)
        #expect(practice.motion.messages.isEmpty)
        #expect(practice.resultsAt == nil)
    }

    @Test func relaunchRestoresScoreAndPendingWordWithoutRestarting() throws {
        let container = try MatchStore.open(inMemory: true)
        let arena = Arena()
        arena.me = challenger
        arena.restore(MatchStore(container: container, scope: challenger.id))
        let game = testMatch(.solo)
        arena.play(game, board: testBoard, start: .now - .seconds(20))
        guard case .playing(let session) = arena.screen else { Issue.record("Not playing"); return }
        session.send(.shuffle)
        for word in ["HOG", "HUGE"] {
            for letter in word {
                let column = try #require(session.round.homes.firstIndex { testBoard.letters[$0] == letter })
                session.send(.tap(.bank(column)))
            }
            if word == "HOG" { session.send(.submit) }
        }
        session.handleScene(.background)
        let reopened = Arena()
        reopened.me = challenger
        reopened.restore(MatchStore(container: container, scope: challenger.id))
        guard case .playing(let restored) = reopened.screen else { Issue.record("Not restored"); return }
        #expect(restored.round.score == 100)
        #expect(restored.secondsLeft == 40)
        #expect(restored.round.homes == session.round.homes)
        #expect(restored.round.selection == session.round.selection)
        restored.handleScene(.active, at: .now + .seconds(45))
        restored.handleScene(.active, at: .now + .seconds(46))
        let result = try #require(reopened.current?.record.local)
        #expect(result.score == 500 && !result.forfeited && result.elapsedMS == 60_000)
        _ = try Recording.validatedSteps(restored.recording.data, result: result, plan: game.record.plan, board: testBoard)
    }

    @Test(arguments: [GameMode.friend, .quick, .live])
    func expiredOnRelaunchPreservesMultiplayerResult(mode: GameMode) throws {
        let container = try MatchStore.open(inMemory: true)
        let arena = Arena()
        arena.me = challenger
        arena.restore(MatchStore(container: container, scope: challenger.id))
        let game = testMatch(mode)
        arena.play(game, board: testBoard)
        guard case .playing(let session) = arena.screen else { Issue.record("Not playing"); return }
        for letter in "HOG" {
            let column = try #require(session.round.homes.firstIndex { testBoard.letters[$0] == letter })
            session.send(.tap(.bank(column)))
        }
        session.handleScene(.background)
        let store = MatchStore(container: container, scope: challenger.id)
        var checkpoint = try #require(try store.load(game.record.id))
        checkpoint.detail.startUptime = try #require(checkpoint.detail.startUptime) - 65
        try store.save(checkpoint)
        let reopened = Arena()
        reopened.me = challenger
        reopened.restore(store)
        let saved = try #require(try store.load(game.record.id))
        let result = try #require(saved.record.local)
        #expect(result.score == 100 && !result.forfeited && result.elapsedMS == 60_000)
        #expect(saved.record.phase == (mode == .live ? .interrupted : .submitting))
        #expect(saved.record.outcome == nil)
        #expect(saved.detail.startUptime == nil)
        let tape = try #require(saved.detail.localTape)
        _ = try Recording.validatedSteps(tape, result: result, plan: game.record.plan, board: testBoard)
    }

    @Test func timedSoloExitIsReplayableButNotACompetitiveFinish() throws {
        let plan = testMatch(.solo).record.plan
        let now = ContinuousClock.now
        let session = PlaySession(board: testBoard, seconds: 60, at: now, homes: plan.homes)
        session.send(.tap(.bank(0)), at: now)
        session.send(.finishPractice, at: now + .seconds(5))
        let result = session.recording.result
        #expect(!result.forfeited && result.elapsedMS == 5_000 && result.invalid == 0)
        try result.validate(for: plan, solutions: testBoard.solutions)
        _ = try Recording.validatedSteps(session.recording.data, result: result, plan: plan, board: testBoard)
        #expect(throws: MatchError.self) { try result.validate(for: testMatch().record.plan, solutions: testBoard.solutions) }
    }

    @Test func expiryRetargetsTilesAndLocksInputDuringFeedback() throws {
        let now = ContinuousClock.now
        let deadline = now + .seconds(1)
        var cues: [SoundCue] = []
        let session = PlaySession(board: board, seconds: 1, at: now) { cues.append($0) }
        for letter in "HOG" {
            let column = try #require(session.round.homes.firstIndex { board.letters[$0] == letter })
            session.send(.tap(.bank(column)), at: deadline - .milliseconds(50))
        }
        session.send(.shuffle, at: deadline)
        let resultsAt = try #require(session.resultsAt)
        #expect(resultsAt >= deadline + .seconds(1))
        #expect(session.secondsLeft == 0)
        #expect(session.motion.messages.first?.submission.message == "HOG (+100)")
        #expect(session.motion.score.value(at: resultsAt) == 100)
        for (column, id) in session.round.homes.enumerated() {
            #expect(session.motion.flights[id].position(at: resultsAt) == CGPoint(x: column, y: 1))
        }
        session.send(.tap(.bank(0)), at: deadline + .milliseconds(10))
        session.handleScene(.active, at: deadline + .milliseconds(30))
        #expect(session.round.selection.isEmpty)
        #expect(session.resultsAt == resultsAt)
        #expect(cues == [.select, .select, .select, .score(3)])
        session.handleScene(.background, at: deadline + .milliseconds(50))
        session.handleScene(.active, at: deadline + .milliseconds(100))
        #expect(session.resultsAt == deadline + .milliseconds(50))
        #expect(session.round.result?.score == 100)
    }

    @Test func uninterruptedAndRetargetedMotion() {
        let now = ContinuousClock.now
        let session = PlaySession(board: board, seconds: 30, at: now)
        let tile = session.round.homes[5]
        session.send(.tap(.bank(5)), at: now)
        #expect(session.round.tile(at: .word(0)) == tile)
        let flight = session.motion.flights[tile]
        let oneFrame = flight.position(at: now + .seconds(1.0 / 60))
        #expect(abs(oneFrame.x - 3) < 0.000001)
        #expect(abs(oneFrame.y - 0.6) < 0.000001)
        #expect(flight.position(at: now + .milliseconds(219)).y > 0)
        #expect(flight.position(at: now + .milliseconds(220)) == .zero)

        let turn = now + .milliseconds(50)
        session.send(.tap(.word(0)), at: turn)
        #expect(session.round.tile(at: .bank(5)) == tile)
        let reverse = session.motion.flights[tile]
        #expect(reverse.origin == flight.position(at: turn))
        #expect(reverse.position(at: turn + .milliseconds(220)) == CGPoint(x: 5, y: 1))
        session.send(.shuffle, at: turn + .milliseconds(1))
        for id in board.letters.indices {
            let point = session.motion.flights[id].position(at: turn + .seconds(1))
            #expect(point.y == 1 && session.round.homes[Int(point.x)] == id)
        }
    }

    @Test func nextWordDoesNotChangeFeedbackTiming() throws {
        let now = ContinuousClock.now
        let session = PlaySession(board: board, seconds: nil, at: now)
        for i in 0..<3 { session.send(.tap(.bank(i)), at: now) }
        session.send(.submit, at: now)
        let original = try #require(session.motion.messages.first)
        #expect(original.rise(at: now) == 0)

        session.send(.tap(.bank(0)), at: now + .milliseconds(100))
        session.send(.tap(.bank(1)), at: now + .milliseconds(180))
        let message = try #require(session.motion.messages.first)
        let time = now + .milliseconds(200)
        #expect(original.rise(at: time) < 1)
        #expect(message.rise(at: time) == original.rise(at: time))
        #expect(message.progress(at: time) == original.progress(at: time))
    }

    @Test func overlappingSubmissionsKeepTheirSoloTrajectory() async throws {
        let start = ContinuousClock.now
        let session = PlaySession(board: board, seconds: nil, at: start, homes: Array(board.letters.indices))
        func submit(_ word: String, at ms: Int) throws {
            let time = start + .milliseconds(ms)
            for letter in word {
                let index = try #require(board.letters.firstIndex(of: letter))
                session.send(.tap(.bank(index)), at: time)
            }
            session.send(.submit, at: time)
        }
        func tiles(replay: ContinuousClock.Instant? = nil) -> TileBoard {
            TileBoard(round: session.round, motion: session.motion, width: 355, compact: true,
                      send: { _ in }, playbackTime: replay)
        }

        try submit("HOG", at: 0)
        let solo = tiles()
        let first = try #require(solo.motion.messages.first)
        try submit("HUG", at: 300)
        try submit("HOG", at: 600)
        let burst = tiles()
        for message in burst.motion.messages {
            for elapsed in [0, 100, 399, 400, 700, 999] {
                let age = Duration.milliseconds(elapsed)
                #expect(burst.feedbackY(for: message, at: message.start + age) ==
                        solo.feedbackY(for: first, at: first.start + age))
            }
        }
        try await render(tiles(replay: start + .milliseconds(850)), name: "Overlapping feedback")
    }

    @Test func scoringWhileTilesReturn() throws {
        let now = ContinuousClock.now
        let session = PlaySession(board: board, seconds: nil, at: now)
        for (offset, word) in ["HOG", "HUG", "HOG"].enumerated() {
            let time = now + .milliseconds(50 * offset)
            for letter in word {
                let i = try #require(session.round.homes.firstIndex { board.letters[$0] == letter })
                session.send(.tap(.bank(i)), at: time)
            }
            let before = session.motion.score.value(at: time)
            session.send(.submit, at: time)
            #expect(session.motion.score.value(at: time) == before)
            #expect(!session.round.canSubmit)
            if offset == 0 {
                let oneFrame = session.motion.score.value(at: now + .seconds(1.0 / 60))
                #expect(abs(oneFrame - 10) < 0.000001)
                #expect(session.round.score == 100)
            }
        }
        #expect(session.motion.messages.count == 3)
        #expect(session.motion.messages[0].progress(at: now + .milliseconds(600)) == 0.5)
        #expect(session.motion.messages[0].progress(at: now + .milliseconds(1100)) == 1)
        #expect(session.round.score == 200)
        #expect(session.round.found.count == 2)
        #expect(session.motion.score.value(at: now + .seconds(2)) == 200)
    }

    @Test func effectsAreShortAndSuccessRisesWithLength() {
        for cue in SoundCue.all {
            let pcm = cue.samples()
            let peak = pcm.lazy.map { abs($0) }.max() ?? 0
            #expect(peak > 0 && peak < 1)
            #expect(pcm.first == 0 && pcm.last == 0)
            #expect(pcm.count < SoundCue.sampleRate / 2)
        }
        // Estimate fundamental pitch before the second note enters.
        let crossings = (3...8).map { length in
            let samples = SoundCue.score(length).samples().prefix(SoundCue.sampleRate * 30 / 1_000)
            return zip(samples, samples.dropFirst()).count { $0 < 0 && $1 >= 0 }
        }
        for (low, high) in zip(crossings, crossings.dropFirst()) {
            #expect(low < high)
        }
    }
}
