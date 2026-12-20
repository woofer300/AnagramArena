import Foundation
import SwiftUI
import Testing
@testable import AnagramArena

private let epoch = Date(timeIntervalSince1970: 1_780_000_000)

private func performance(_ n: Int, elapsed: Int = 60_000, forfeit: Bool = false,
                         seconds: Int = 0) -> Performance {
    let words = ["HUG", "HOG", "HUGE", "AEGHHOU"].prefix(n).enumerated().map { i, word in
        WordHit(word: word, points: Scoring.points(for: word.count), ms: 1_000 + 2_000 * i)
    }
    return Performance(start: epoch.addingTimeInterval(Double(seconds)), elapsedMS: elapsed, words: words,
                       invalid: 1, repeated: 1, taps: 12, forfeited: forfeit)
}

private func game(_ local: Performance, other: Performance? = nil, mode: GameMode = .friend,
                  opponentID: String = "p2", duration: Int = 60, day: Int = 0) throws -> MatchRecord {
    let solo = mode == .solo
    let config = GameConfig(seconds: duration, minimum: mode == .quick ? .rich : .standard)
    let plan = MatchPlan(mode: mode, config: config, board: testBoard, percentile: 0.98)
    var record = MatchRecord(plan: plan, me: challenger, opponent: solo ? nil : Player(id: opponentID, name: "Two"))
    try record.begin(at: local.start)
    try record.finish(local)
    if let other { try record.resolve(other: other, at: epoch.addingTimeInterval(Double(day) * 86_400 + 60)) }
    return record
}

struct StatisticsTests {
    @Test func emptyAndUndefined() throws {
        let empty = CareerData([])
        let stats = empty.performance()
        #expect(stats.count == 0 && stats.averageScore == nil && stats.highestScore == nil)
        #expect(stats.fullBoardSuccess == nil && stats.averageLength == nil && stats.pointsPerWord == nil)
        #expect(stats.tapsPerSecond == nil && stats.accuracy == nil && stats.timeBetween == nil)
        #expect(empty.competition().record.winRate == nil)
        let zero = Performance(start: .now)
        let report = CareerData([try game(zero, other: zero)])
        #expect(report.competition().share == nil && report.competition().record.winRate == 0)
        #expect(report.performance().accuracy == nil && report.performance().averageScore == 0)
        #expect(report.performance().tapsPerSecond == nil)
        #expect(report.performance().lengths.first?.scoreShare == nil)
    }

    @Test func forfeitBoundariesAndResults() throws {
        let early = performance(1, elapsed: 14_999, forfeit: true)
        let exact = performance(2, elapsed: 15_000, forfeit: true)
        let late = performance(3, elapsed: 15_001, forfeit: true)
        let complete = performance(4)
        let records = try [game(early, other: complete, day: 1),
                           game(exact, other: complete, day: 2),
                           game(late, other: complete, day: 3),
                           game(complete, other: early, day: 4)]
        let data = CareerData(records + records)
        #expect(data.lifetime.games == 4)
        #expect(data.lifetime.time == 105)
        #expect(data.performance().count == 3 && data.performance().averageWords == 3)
        let competitive = data.competition()
        #expect(competitive.record == RecordLine(wins: 1, losses: 3))
        #expect(competitive.forfeits == 3 && competitive.record.winRate == 0.25)
        #expect(competitive.difference == nil && competitive.wordDifference == nil)
        #expect(competitive.largestWin == nil && competitive.largestLoss == nil)
        #expect(!early.qualifies(seconds: 60) && exact.qualifies(seconds: 60))
        #expect(!exact.qualifies(seconds: 90))
    }

    @Test func performanceDefinitionsAndModeFilters() throws {
        let a = try game(performance(4), mode: .solo)
        let b = try game(performance(2, elapsed: 30_000), other: performance(1), mode: .live, duration: 30)
        let data = CareerData([a, b, a])
        #expect(data.lifetime.games == 2 && data.lifetime.words == 6 && data.lifetime.unique == 4)
        #expect(data.lifetime.points == 3_800 && data.lifetime.fullBoard == 1)
        #expect(data.lifetime.byLength == [3: 2, 4: 1, 7: 1])
        let report = data.performance()
        #expect(report.averageScore == 1_900 && report.averageWords == 3)
        #expect(report.mostWords == 4 && report.highestScore == 3_600)
        #expect(report.averageCompletion == (1 + 200.0 / 3_600) / 2)
        #expect(report.highestCompletion == 1 && report.wordCompletion == 0.75)
        #expect(report.averageLength == 23.0 / 6 && report.pointsPerWord == 3_800.0 / 6)
        #expect(report.averageMaximum == 3_600 && report.fullBoardSuccess == 0.5)
        #expect(report.timeToFirst == 1 && report.timeBetween == 2 && report.timeToFull == 7)
        #expect(report.accuracy == 0.6 && report.averageInvalid == 1 && report.averageRepeated == 1)
        #expect(report.tapsPerSecond == 24.0 / 90)
        #expect(report.progression.first == 0 && report.progression.last == report.averageScore)
        let threes = try #require(report.lengths.first)
        #expect(threes.found == 4 && threes.completion == 1 && threes.average == 2)
        #expect(threes.scoreShare == 400.0 / 3_800)
        #expect(data.performance(filter: MatchFilter(quality: .rich, kind: .friends, delivery: .live)).count == 1)
        #expect(data.performance(filter: MatchFilter(size: 7, seconds: 30, quality: .exceptional)).count == 0)
        #expect(data.performance(filter: .standard).count == 0)
        #expect(data.performance(filter: MatchFilter(kind: .solo)).highestScore == 3_600)
    }

    @Test func repeatedPracticeAndMixedBoardSizesUseEligibleDenominators() throws {
        let board = Board(key: "AEGHOU", solutions: ["HUG", "AEGHOU"], mask: WordMask([]))
        let config = GameConfig(size: 6, seconds: 0, minimum: .rich)
        func practice() throws -> MatchRecord {
            let plan = MatchPlan(mode: .solo, config: config, board: board, percentile: 1)
            var record = MatchRecord(plan: plan, me: challenger)
            try record.begin(at: epoch)
            try record.finish(performance(1, elapsed: 5_000))
            return record
        }
        let first = try practice()
        let data = CareerData([first, first, try practice(), try game(performance(4), mode: .solo)])
        #expect(data.lifetime.games == 3 && data.lifetime.unique == 4)
        let repeats = data.performance(filter: MatchFilter(size: 6, seconds: 0, quality: .elite, minimum: .rich))
        #expect(repeats.count == 2 && repeats.wordCompletion == 0.5)
        let report = data.performance()
        #expect(report.lengths.last?.id == 7 && report.lengths.last?.average == 1)
        #expect(report.lengths.first?.completion == 1)
        #expect(report.tapsPerSecond == 36.0 / 70)
    }

    @Test func rivalryStreaksSharesAndPending() throws {
        var rows: [MatchRecord] = []
        for (i, pair) in [(2, 1), (4, 3), (1, 1), (0, 2), (1, 3)].enumerated() {
            rows.append(try game(performance(pair.0), other: performance(pair.1), mode: i == 0 ? .live : .friend, day: i))
        }
        rows.append(try game(performance(4), other: performance(0), mode: .quick, opponentID: "public", day: 10))
        rows.append(try game(performance(1)))
        let data = CareerData(rows.reversed())
        let stats = data.competition(filter: MatchFilter(opponentID: "p2"))
        #expect(stats.record == RecordLine(wins: 2, losses: 2, ties: 1))
        #expect(stats.record.winRate == 0.4)
        #expect(stats.lastTen == [.win, .win, .tie, .loss, .loss])
        #expect(stats.longest == 2 && stats.current == 0 && stats.rivalCurrent == 2 && stats.rivalLongest == 2)
        #expect(stats.largestWin == 3_000 && stats.largestLoss == 500)
        #expect(stats.difference == 480 && stats.wordDifference == -0.4)
        #expect(stats.localAverageWords == 1.6 && stats.rivalAverageWords == 2)
        let share = try #require(stats.share)
        let expected = (2.0 / 3 + 6.0 / 7 + 0.5 + 0 + 1.0 / 7) / 5
        #expect(abs(share - expected) < 0.000001)
        #expect(stats.byMode[.live]?.wins == 1 && stats.byMode[.friend]?.games == 4)
        #expect(data.competition(filter: MatchFilter(kind: .online)).record.games == 1)
        #expect(data.games.filter(MatchFilter(search: "tWo").includes).count == 7)
        #expect(data.games.filter(MatchFilter(search: "online").includes).count == 1)
        #expect(data.competition(filter: MatchFilter(delivery: .async)).record.games == 5)
        #expect(data.competition().record.games == 6 && data.performance().count == 7)
    }

    @Test func trendsAndPreviousPeriod() throws {
        var games: [MatchRecord] = []
        for i in 0...20 {
            games.append(try game(performance(i < 10 ? 1 : 2, seconds: i * 86_400),
                                  other: performance(0), mode: .quick, day: i))
        }
        let data = CareerData(games)
        let trends = try #require(data.performance().trends[.score])
        #expect(trends[8].rolling == nil && trends[9].rolling == 100 && trends[10].rolling == 110)
        #expect(trends[20].rolling == 200)
        let span = DateInterval(start: epoch.addingTimeInterval(10 * 86_400), duration: 10 * 86_400)
        let subset = data.performance(filter: MatchFilter(interval: span))
        #expect(subset.count == 10 && subset.change(.score) == 100 && subset.change(.words) == 1)
        #expect(data.competition().lastTen.count == 10)
        #expect(data.performance(filter: .standard).count == 21)
    }

    @Test @MainActor func careerCacheFollowsPersonalAndSyncedResults() async throws {
        let container = try MatchStore.open(inMemory: true)
        let store = MatchStore(container: container, scope: challenger.id)
        #expect(store.cachedCareer?.games.isEmpty == true)
        try store.save(testMatch(phase: .invited))
        #expect(store.cachedCareer?.games.isEmpty == true)

        var match = SavedMatch(record: try game(performance(2)), detail: MatchDetail(solutions: testBoard.solutions))
        try store.save(match)
        let waiting = try await store.career()
        #expect(waiting.lifetime.games == 1 && waiting.competition().record.games == 0)
        let unrelated = try await store.career(opponent: "someone else")
        #expect(unrelated.games.isEmpty && store.cachedCareer?.lifetime.games == 1)

        try match.record.resolve(other: performance(1), at: epoch.addingTimeInterval(120))
        _ = try store.incorporate(match)
        let refreshed = try await store.career()
        #expect(refreshed.lifetime.games == 1 && refreshed.competition().record.wins == 1)
        #expect(MatchStore(container: container, scope: opponent.id).cachedCareer?.games.isEmpty == true)
    }

    @Test @MainActor func summaryQueriesAndLayouts() async throws {
        let arena = Arena()
        let store = try MatchStore(container: MatchStore.open(inMemory: true), scope: "test")
        arena.store = store
        arena.me = challenger
        for day in 0...12 {
            let record = try game(performance(day % 5, seconds: day * 86_400),
                                  other: performance(day % 3 + 1), mode: day % 2 == 0 ? .live : .friend, day: day)
            try store.save(SavedMatch(record: record, detail: MatchDetail(solutions: testBoard.solutions)))
        }
        let report = try await store.career(opponent: opponent.id)
        #expect(report.games.count == 13)
        let empty = try await store.career(opponent: "other")
        #expect(empty.games.isEmpty)
        try await render(CareerView().environment(arena), name: "Overview")
        arena.careerPage = .performance
        try await render(CareerView().environment(arena), name: "Performance", width: 435, height: 855)
        arena.careerPage = .history
        try await render(CareerView().environment(arena), name: "History")
        try await render(RivalryView(friend: opponent).environment(arena), name: "Rivalry", width: 440, height: 860)
    }

    @Test @MainActor func offlineAndEmptyStates() async throws {
        let arena = Arena()
        let store = try MatchStore(container: MatchStore.open(inMemory: true), scope: "offline")
        arena.store = store
        try await render(CareerView().environment(arena), name: "Career empty")
        arena.careerPage = .performance
        try await render(CareerView().environment(arena), name: "Career empty performance")
        try await render(FriendsView().environment(arena), name: "Friends signed out")
        try await render(OnlineView().environment(arena), name: "Online signed out")
        let record = try game(performance(1), mode: .solo)
        try store.save(SavedMatch(record: record, detail: MatchDetail(solutions: testBoard.solutions)))
        arena.performanceFilter = MatchFilter(size: 6)
        let data = try await store.career()
        #expect(data.performance(filter: arena.performanceFilter).count == 0)
        try await render(CareerView().environment(arena), name: "Performance empty")
    }
}
