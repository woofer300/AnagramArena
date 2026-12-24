import Foundation
import Testing
@testable import AnagramArena

let testBoard = Board(key: "AEGHHOU", solutions: ["HOG", "HUG", "HUGE", "AEGHHOU"], mask: WordMask(["HUG"]))
let challenger = Player(id: "p1", name: "One")
let opponent = Player(id: "p2", name: "Two")

func testMatch(_ mode: GameMode = .friend, phase: MatchPhase = .ready,
               config: GameConfig = .standard) -> SavedMatch {
    let plan = MatchPlan(mode: mode, config: config, board: testBoard, rank: 500)
    let record = MatchRecord(plan: plan, me: challenger, opponent: mode == .solo ? nil : opponent, phase: phase)
    return SavedMatch(record: record, detail: MatchDetail(solutions: testBoard.solutions))
}

struct MatchTests {
    @Test func presetsIncludeTiesAndClassifyByActualScore() throws {
        var scores = Array(0...5000)
        scores[4750] = 4751
        scores[4950] = 4951
        let index = BoardIndex(entries: scores.enumerated().map { .init(score: $0.element, key: "\($0.offset)") })
        #expect(BoardPool.allCases.map { index.eligible($0).lowerBound } == [0, 1, 4001, 4750, 4950])
        #expect(index.rank(of: 4951) == 50)
        #expect(index.rank(of: 4949) == 52)
        #expect(GameConfig.standard == GameConfig(size: 7, seconds: 60, pool: .top1000))
        #expect(GameMode.allCases.allSatisfy(GameConfig.standard.valid))
        #expect(!GameConfig(seconds: 0).valid(for: .live))
        #expect(!GameConfig(size: 6).valid(for: .quick))
        #expect(!GameConfig(pool: .top50).valid(for: .quick))
        #expect(!GameConfig(pool: .top250).valid(for: .quick))
        #expect(!GameConfig(seconds: 90).valid(for: .quick))
    }

    @Test func selectedPoolAndActualRankAreIndependent() throws {
        let record = testMatch(.solo).record
        #expect(MatchFilter.standard.includes(record))
        #expect(MatchFilter(rankLimit: .top1000).includes(record))
        #expect(!MatchFilter(rankLimit: .top250).includes(record))
        #expect(!MatchFilter(pool: .top5000).includes(record))
        #expect(throws: MatchError.invalid) { try testMatch(config: GameConfig(pool: .top250)).record.plan.checkShape() }
    }

    @Test(arguments: [6, 7])
    func identicalBoardsAndRules(size: Int) async throws {
        let config = GameConfig(size: size)
        let (board, rank) = try await BoardLibrary.shared.prepare(config)
        let plan = MatchPlan(mode: .friend, config: config, board: board, rank: rank)
        let incoming = try JSONDecoder().decode(MatchPlan.self, from: JSONEncoder().encode(plan))
        let other = try await BoardLibrary.shared.validate(incoming)
        #expect((1...1000).contains(plan.rank))
        #expect(other.letters == board.letters && incoming.homes == plan.homes)
        #expect(other.solutions == board.solutions && other.maximum == board.maximum)
        var a = Round(board: board, seconds: 60, homes: plan.homes)
        var b = Round(board: other, seconds: 60, homes: incoming.homes)
        let word = try #require(board.solutions.first { $0.count == size })
        try a.spell(word)
        try b.spell(word)
        #expect(a.selection == b.selection)
        #expect(a.apply(.submit) == b.apply(.submit))
        #expect(a.score == b.score && a.score == Scoring.points(for: size))
        var changed = incoming
        changed.versions.scoring += 1
        await #expect(throws: MatchError.self) { try await BoardLibrary.shared.validate(changed) }
    }

    @Test func invitationVisibilityAndSingleAttempt() throws {
        var game = testMatch(phase: .invited).record
        var declined = game
        try declined.respond(accept: false)
        #expect(declined.phase == .declined && declined.outcome == nil)
        #expect(throws: MatchError.self) { try declined.begin() }
        #expect(!game.canReview && game.rival == nil)
        try game.respond(accept: true)
        try game.begin()
        let result = Performance(start: .now, elapsedMS: 60_000)
        try game.finish(result)
        #expect(game.canReview && game.rival == nil && game.phase == .submitting)
        #expect(throws: MatchError.self) { try game.finish(result) }
        #expect(throws: MatchError.self) { try game.begin() }
        try game.resolve(other: result, at: .now)
        #expect(game.outcome == .tie && game.rival == result)
        #expect(Outcome.resolve(Performance(start: .now, forfeited: true), result) == .loss)
        #expect(Outcome.resolve(result, Performance(start: .now, forfeited: true)) == .win)
    }

    @Test @MainActor func atomicPersistenceRecoveryAndBookmarks() throws {
        let container = try MatchStore.open(inMemory: true)
        let store = MatchStore(container: container, scope: "one")
        var game = testMatch()
        try game.record.begin()
        try store.save(game)
        let reopened = MatchStore(container: container, scope: "one")
        #expect(try reopened.load(game.record.id) == game)
        try reopened.recoverUnfinished()
        try reopened.recoverUnfinished()
        let records = try reopened.records(active: true)
        #expect(records.count == 1)
        #expect(records.first?.phase == .submitting && records.first?.local?.forfeited == true)
        #expect(throws: MatchError.self) { try reopened.save(game) }
        let other = MatchStore(container: container, scope: "two")
        #expect(try other.records(active: true).isEmpty)
        var solo = testMatch(.solo)
        try solo.record.begin()
        try solo.record.finish(Performance(start: .now, elapsedMS: 60_000))
        solo.detail.localTape = Data([1, 2, 3])
        try reopened.save(solo)
        try reopened.toggleBookmark(solo.record.id)
        try reopened.save(solo)
        let saved = try MatchStore(container: container, scope: "one").records(active: false)
        #expect(saved.count == 1 && saved[0].bookmark)
        #expect(try reopened.load(solo.record.id)?.detail == solo.detail)
    }

    @Test @MainActor func eventRoundTripIdentityAndBothTapDirections() throws {
        let plan = testMatch().record.plan
        let now = ContinuousClock.now
        let session = PlaySession(board: testBoard, seconds: 60, at: now, homes: plan.homes)
        let h = plan.homes.firstIndex(of: 4)!
        session.send(.tap(.bank(h)), at: now)
        session.send(.tap(.word(0)), at: now)
        session.send(.tap(.bank(0)), at: now)
        session.send(.clear, at: now)
        session.send(.shuffle, at: now)
        let order = session.round.homes
        for word in ["HUG", "HUG", "HHG"] {
            for letter in word {
                let column = try #require(order.firstIndex {
                    testBoard.letters[$0] == letter && !session.round.selection.contains($0)
                })
                session.send(.tap(.bank(column)), at: now + .seconds(1))
            }
            session.send(.submit, at: now + .seconds(1))
        }
        session.send(.tap(.bank(0)), at: now + .seconds(62))
        let tape = session.recording
        #expect(tape.result.taps == 12)
        #expect(tape.result.words == [WordHit(word: "HUG", points: 100, ms: 1_000)])
        #expect(tape.result.repeated == 1 && tape.result.invalid == 1)
        let steps = try Recording.validatedSteps(tape.data, result: tape.result, plan: plan, board: testBoard)
        #expect(steps.prefix(2).map(\.move) == [.select(4), .remove(4)])
        #expect(steps[4].move == .shuffle(order))
        #expect(steps.last == Step(ms: 60_000, move: .timeUp))
        #expect(throws: MatchError.self) { try Recording.steps(Data([2, 0]), size: 7) }
        #expect(throws: MatchError.self) { try Recording.steps(Data([1, 255]), size: 7) }
    }

    @Test @MainActor func closedInvitationsDoNotCrowdOutRecentGamesOrFilterChoices() async throws {
        let store = try MatchStore(container: MatchStore.open(inMemory: true), scope: challenger.id)
        var solo = testMatch(.solo, config: GameConfig(seconds: 44))
        let date = Date.now.addingTimeInterval(-120)
        try solo.record.begin(at: date)
        try solo.record.finish(Performance(start: date, elapsedMS: 44_000))
        try store.save(solo)
        for _ in 0..<6 { try store.save(testMatch(phase: .declined)) }
        #expect(try store.recent() == [solo.record])
        let choices = try await MatchStore.filterOptions(container: store.container, scope: store.scope)
        #expect(choices.durations == [44] && choices.players.isEmpty)
    }
}
