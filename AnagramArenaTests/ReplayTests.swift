import Foundation
import SwiftUI
import Testing
@testable import AnagramArena

@MainActor
func recordedMatch(mode: GameMode = .friend) throws -> SavedMatch {
    var match = testMatch(mode)
    let plan = match.record.plan
    let origin = ContinuousClock.now
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    func tape(second: Bool) throws -> Recording {
        let session = PlaySession(board: testBoard, seconds: plan.config.seconds, at: origin, homes: plan.homes,
                                  date: date.addingTimeInterval(second ? 86_400 : 0))
        func tap(_ id: Int, _ ms: Int) throws {
            let column = try #require(session.round.homes.firstIndex(of: id))
            session.send(.tap(.bank(column)), at: origin + .milliseconds(ms))
        }
        try tap(4, 200)
        try tap(3, 400)
        session.send(.tap(.word(0)), at: origin + .milliseconds(700))
        session.send(.clear, at: origin + .seconds(1))
        session.send(.shuffle, at: origin + .seconds(2))
        for (i, word) in ["HUG", "HHG", "HUG", "HOG", "HUGE"].enumerated() {
            if second && i == 4 { break }
            let instant = (3 + i * 5) * 1_000
            for (j, letter) in word.enumerated() {
                let id = try #require(testBoard.letters.indices.first {
                    testBoard.letters[$0] == letter && !session.round.selection.contains($0)
                })
                try tap(id, instant + j * 200)
            }
            session.send(.submit, at: origin + .milliseconds(instant + 900))
        }
        for i in 0..<18 {
            try tap(4, 27_000 + i * 300)
            session.send(.tap(.word(0)), at: origin + .milliseconds(27_100 + i * 300))
        }
        try tap(0, 59_000)
        session.send(.clear, at: origin + .seconds(60))
        return session.recording
    }
    let local = try tape(second: false)
    try match.record.begin(at: date)
    try match.record.finish(local.result)
    match.detail.localTape = local.data
    if mode != .solo {
        let other = try tape(second: true)
        try match.record.resolve(other: other.result, at: other.result.finish)
        match.detail.rivalTape = other.data
    }
    return match
}

@MainActor
struct ReplayTests {
    @Test func timeoutMustSubmitPendingTilesAndShortEntriesOnlySubmitAtExpiry() throws {
        var match = testMatch(.solo, config: GameConfig(seconds: 1))
        let start = ContinuousClock.now
        let session = PlaySession(board: testBoard, seconds: 1, at: start, homes: match.record.plan.homes)
        session.send(.tap(.bank(0)), at: start)
        session.send(.submit, at: start + .seconds(1))
        let result = session.recording.result
        try match.record.begin(at: result.start)
        try match.record.finish(result)
        match.detail.localTape = session.recording.data
        #expect(try match.checkedArchive(playerID: challenger.id).detail.localTape != nil)

        // A short submission at 0 ms followed by an empty timeout at 1000 ms.
        let tile = UInt8(match.record.plan.homes[0])
        match.detail.localTape = Data([1, 0, tile, 0, 19, 232, 7, 21])
        let checked = try match.checkedArchive(playerID: challenger.id)
        #expect(checked.detail.localTape == nil)
        #expect(checked.record.local == result)

        var missing = result
        missing.invalid = 0
        let tape = Data([1, 0, tile, 232, 7, 21])
        #expect(throws: MatchError.self) {
            try Recording.validatedSteps(tape, result: missing, plan: match.record.plan, board: testBoard)
        }
    }

    @Test func reconstructionAndSeeking() throws {
        let match = try recordedMatch()
        let playback = try Playback(match, board: testBoard)
        let track = playback.tracks[0]
        #expect(playback.tracks.count == 2)
        #expect(track.frame(at: 0).round.homes == match.record.plan.homes)
        #expect(track.frame(at: 450).round.selection == [4, 3])
        #expect(track.frame(at: 750).round.selection == [3])
        #expect(track.frame(at: 1_000).round.selection.isEmpty)
        let order = track.frame(at: 2_000).round.homes
        #expect(order != match.record.plan.homes)
        let first = track.frame(at: 4_000)
        #expect(first.motion.messages.first?.submission.message == "H** (+100)")
        #expect(first.round.score == 100)
        #expect(track.frame(at: 9_000).motion.messages.first?.submission.verdict == .invalid)
        #expect(track.frame(at: 14_000).motion.messages.first?.submission.verdict == .duplicate)
        for _ in 0..<4 {
            let final = track.frame(at: 60_000)
            #expect(final.round.score == 600 && final.round.end == .timeUp)
            #expect(final.round.homes == order)
            #expect(final.motion.messages.first?.submission.verdict == .invalid)
            #expect(track.frame(at: 27_050).round.selection == [4])
            let rewound = track.frame(at: 4_000)
            #expect(rewound.round.score == 100 && rewound.motion.messages.count == 1)
            #expect(rewound.motion.flights[3].origin == first.motion.flights[3].origin)
            #expect(track.frame(at: 200).round.selection == [4])
        }
        #expect(playback.tracks[1].frame(at: 4_000).round.score == 100)
        #expect(playback.tracks[1].frame(at: 60_000).round.score == 200)
        #expect(match.record.outcome == .win && match.record.local?.score == 600)
    }

    @Test func speedPauseAndSilentSeeking() throws {
        let now = ContinuousClock.now
        let playback = try Playback(recordedMatch(mode: .solo), board: testBoard)
        playback.muted = false
        playback.speed = 4
        playback.toggle(at: now)
        let firstCue = playback.tick(at: now + .milliseconds(50))
        #expect(firstCue == .select && playback.ms == 200)
        playback.seek(9, at: now + .seconds(1))
        let silent = playback.tick(at: now + .milliseconds(1_005))
        #expect(silent == nil && playback.ms == 9_020)
        playback.toggle(at: now + .seconds(2))
        _ = playback.tick(at: now + .seconds(15))
        #expect(playback.ms == 9_020)
        playback.seek(-5)
        #expect(playback.ms == 0)
        playback.seek(200)
        #expect(playback.ms == 60_000 && !playback.playing)
    }

    @Test func repeatedDragUpdatesResumeOnlyUninterruptedPlayback() throws {
        let playback = try Playback(recordedMatch(), board: testBoard)
        playback.toggle()
        for position in [20.0, 60, 15] {
            playback.scrubbing(true)
            playback.playhead = position
            #expect(!playback.playing)
        }
        playback.scrubbing(false)
        #expect(playback.playing && playback.playhead == 15)
        playback.scrubbing(true)
        playback.pause()
        playback.scrubbing(false)
        #expect(!playback.playing)
        playback.toggle()
        playback.scrubbing(true)
        playback.playhead = playback.duration
        playback.scrubbing(false)
        #expect(!playback.playing && playback.playhead == playback.duration)
    }

    @Test func expiryFeedbackDoesNotAdvanceTheClockOrDelayTheNextSeek() throws {
        let now = ContinuousClock.now
        let playback = try Playback(recordedMatch(mode: .solo), board: testBoard)
        playback.seek(59, at: now)
        playback.toggle(at: now)
        _ = playback.tick(at: now + .milliseconds(1_500))
        #expect(playback.playing && playback.playhead == 60 && playback.ms == 60_500)
        _ = playback.tick(at: now + .seconds(2))
        #expect(!playback.playing && playback.playhead == 60)
        playback.playhead = 0.45
        #expect(playback.tracks[0].frame(at: playback.ms).round.selection == [4, 3])
    }

    @Test func timedForfeitsKeepTheChartScaleWithoutExtendingPlayback() async throws {
        var match = testMatch()
        let start = ContinuousClock.now
        let session = PlaySession(board: testBoard, seconds: 60, at: start, homes: match.record.plan.homes)
        for letter in "HOG" {
            let column = try #require(session.round.homes.firstIndex { testBoard.letters[$0] == letter })
            session.send(.tap(.bank(column)), at: start + .seconds(2))
        }
        session.send(.submit, at: start + .seconds(3))
        session.send(.forfeit, at: start + .seconds(18))
        let local = session.recording.result
        try match.record.begin(at: local.start)
        try match.record.finish(local)
        match.detail.localTape = session.recording.data

        let playback = try Playback(match, board: testBoard)
        #expect(RoundChart(record: match.record).end == 60)
        let chart = RoundChart(record: match.record, playback: playback)
        #expect(chart.end == 60)
        playback.playhead = 45
        #expect(playback.playhead == 18)
        try await render(ReplayView(match: match, board: testBoard).environment(Arena()),
                         name: "Forfeit replay")

        let rival = Performance(start: local.start, elapsedMS: 41_000,
                                words: [WordHit(word: "HUGE", points: 400, ms: 12_000)], forfeited: true)
        try match.record.resolve(other: rival, at: rival.finish)
        let partial = try Playback(match, board: testBoard)
        #expect(partial.duration == 41)
        #expect(RoundChart(record: match.record, playback: partial).end == 60)
        try await render(VStack(spacing: 30) {
            chart.frame(height: 100)
            RoundChart(record: match.record).frame(height: 100)
        }.padding(20), name: "Forfeit charts", height: 280)
    }

    @Test func partialReplayKeepsTheFullComparisonTimeline() throws {
        var match = testMatch()
        let start = ContinuousClock.now
        let session = PlaySession(board: testBoard, seconds: 60, at: start, homes: match.record.plan.homes)
        session.send(.forfeit, at: start + .seconds(8))
        try match.record.begin(at: session.recording.result.start)
        try match.record.finish(session.recording.result)
        match.detail.localTape = session.recording.data
        let rival = Performance(start: .now, elapsedMS: 60_000, words: [WordHit(word: "HOG", points: 100, ms: 45_000)])
        try match.record.resolve(other: rival, at: rival.finish)

        let playback = try Playback(match, board: testBoard)
        #expect(playback.duration == 60 && playback.tracks.count == 1)
        playback.playhead = 45
        #expect(playback.ms == 45_000 && playback.tracks[0].frame(at: playback.ms).round.end == .forfeited)
        playback.playhead = 7
        #expect(playback.tracks[0].frame(at: playback.ms).round.end == nil)
    }

    @Test func historicalAnswersAndVersionHandling() async throws {
        var game = try recordedMatch()
        game.detail.rivalTape = Data([7])
        let localOnly = try Playback(game, board: testBoard)
        #expect(localOnly.tracks.count == 1)
        let board = try await BoardLibrary.shared.historicalBoard(game)
        #expect(board.solutions == testBoard.solutions)
        #expect(board.points == game.record.plan.points)
        var futurePlan = game.record.plan
        futurePlan.versions.replay += 1
        let local = try #require(game.record.local)
        #expect(throws: MatchError.self) {
            try ReplayTrack(plan: futurePlan, board: board, player: challenger, result: local,
                            tape: game.detail.localTape!)
        }
    }

    @Test func missingLocalTapePreservesVerifiedRemotePlaybackOnlyAfterResolution() throws {
        var game = try recordedMatch()
        game.detail.localTape = nil
        let playback = try Playback(game, board: testBoard)
        #expect(playback.tracks.map(\.player) == [opponent])
        #expect(playback.tracks.first?.frame(at: 60_000).round.score == game.record.rival?.score)
        game.record.phase = .waiting
        #expect(throws: MatchError.self) { try Playback(game, board: testBoard) }
        game.record.phase = .completed
        game.detail.rivalTape = Data([1, 0, 255])
        #expect(throws: MatchError.self) { try Playback(game, board: testBoard) }
        #expect(game.record.outcome == .win)
    }

    @Test func filtersPagingAndBookmarks() throws {
        let store = try MatchStore(container: MatchStore.open(inMemory: true), scope: challenger.id)
        let first = try recordedMatch()
        let other = try recordedMatch(mode: .solo)
        try store.save(first)
        try store.save(other)
        try store.toggleBookmark(first.record.id)
        let records = try store.records(active: false)
        #expect(records.map(\.id) == [first.record.id, other.record.id])
        #expect(try store.records(active: false, offset: 1, limit: 1).map(\.id) == [other.record.id])
        #expect(try store.records(active: false, opponent: opponent.id).map(\.id) == [first.record.id])
        var filter = MatchFilter(bookmarked: true, mode: .friend, opponentID: opponent.id, size: 7, seconds: 60,
                                 rankLimit: .top1000, outcome: .win)
        #expect(records.filter(filter.includes).map(\.id) == [first.record.id])
        filter.rankLimit = .top50
        #expect(records.filter(filter.includes).isEmpty)
    }

    @Test func comparativeLayouts() async throws {
        let arena = Arena()
        let game = try recordedMatch()
        try await render(ResultsView(match: game, board: testBoard).environment(arena), name: "Comparison")
        let dual = ReplayView(match: game, board: testBoard).environment(arena).environment(\.scenePhase, .active)
        try await render(dual, name: "Dual replay")
        try await render(dual, name: "Large dual replay", width: 440, height: 860)
        var partial = game
        partial.detail.localTape = nil
        try await render(ReplayView(match: partial, board: testBoard).environment(arena).environment(\.scenePhase, .active),
                         name: "Partial replay")
    }
}
