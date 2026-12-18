import CoreGraphics
import Testing
@testable import AnagramArena

@MainActor
struct PlayTests {
    private let board = Board(key: "AEGHOU", solutions: ["HOG", "HUG"], mask: WordMask([]))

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
}
