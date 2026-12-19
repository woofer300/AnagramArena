import Foundation
import Testing
@testable import AnagramArena

@MainActor
struct TutorialTests {
    private func spell(_ word: String, in tutorial: Tutorial) throws {
        for letter in word {
            let round = tutorial.session.round
            let column = try #require(round.homes.firstIndex { round.board.letters[$0] == letter })
            tutorial.send(.tap(.bank(column)))
        }
    }

    @Test func followTheHighlights() async throws {
        var sounds: [SoundCue] = []
        let tutorial = try await Tutorial { sounds.append($0) }
        let session = tutorial.session
        let board = session.round.board
        #expect(board.letters.count == 7 && board.solutions.contains("CARTONS"))
        #expect(session.round.deadline == nil && session.secondsLeft == nil)
        #expect(session.onFinish == nil && session.onScore == nil)
        let original = session.round.homes
        for _ in 0..<20 {
            switch tutorial.hint.target {
            case .tile(let id):
                let slot = session.round.slot(for: id)
                #expect(session.round.tile(at: slot) == id)
                tutorial.send(.tap(slot))
            case .submit:
                try #require(session.round.canSubmit)
                tutorial.send(.submit)
            case .clear:
                #expect(session.round.selection.count == 2)
                tutorial.send(.clear)
            case .shuffle:
                #expect(session.round.selection.isEmpty && session.round.homes == original)
                tutorial.send(.shuffle)
            case .finish: break
            }
            if tutorial.step == .ready { break }
        }
        #expect(tutorial.hint.target == .finish)
        #expect(session.round.found == ["CAT", "CATS"] && session.round.score == 500)
        #expect(session.motion.score.target == 500 && session.round.homes != original)
        #expect(sounds.contains(.score(3)) && sounds.contains(.score(4)))
        #expect(sounds.suffix(3) == [.putBack, .putBack, .shuffle])

        try spell("STAR", in: tutorial)
        tutorial.send(.submit)
        #expect(session.round.score == 900 && tutorial.step == .ready)
    }

    @Test func explorationUsesRealVerdictsAndNeverForfeits() async throws {
        let tutorial = try await Tutorial { _ in }
        let session = tutorial.session
        tutorial.send(.clear)
        tutorial.send(.shuffle)
        try spell("NTC", in: tutorial)
        tutorial.send(.submit)
        #expect(tutorial.step == .firstWord && session.round.score == 0)
        try spell("CAR", in: tutorial)
        tutorial.send(.submit)
        try spell("CAR", in: tutorial)
        tutorial.send(.submit)
        try spell("ART", in: tutorial)
        tutorial.send(.submit)
        #expect(tutorial.step == .longerWord && session.round.score == 200)
        try spell("COAT", in: tutorial)
        tutorial.send(.submit)
        #expect(tutorial.step == .returnTile && session.round.score == 600)
        try spell("A", in: tutorial)
        tutorial.send(.tap(.word(0)))
        #expect(tutorial.step == .clear)
        try spell("T", in: tutorial)
        tutorial.send(.forfeit)
        tutorial.send(.finishPractice)
        #expect(session.round.end == nil && session.round.selection.count == 1 && session.resultsAt == nil)
        tutorial.send(.clear)
        #expect(tutorial.step == .ready)
    }

    @Test func guidanceFollowsLettersAfterShuffleAndNeverAsksForADuplicate() async throws {
        let tutorial = try await Tutorial { _ in }
        tutorial.send(.shuffle)
        try spell("C", in: tutorial)
        let session = tutorial.session
        let a = try #require(session.round.board.letters.firstIndex(of: "A"))
        #expect(tutorial.hint.target == .tile(a))
        try spell("ATS", in: tutorial)
        tutorial.send(.submit)
        try spell("CAT", in: tutorial)
        #expect(tutorial.hint.target == .submit)
        tutorial.send(.submit)
        #expect(session.round.score == 500 && tutorial.step == .returnTile)
    }

    @Test func guidanceInShortWindows() async throws {
        let tutorial = try await Tutorial { _ in }
        try spell("CAT", in: tutorial)
        tutorial.send(.submit)
        let view = PlayView(tutorial: tutorial) {}
        try await render(view, name: "Wide tutorial", width: 520, height: 680)
        try await render(view, name: "Small tutorial", width: 320, height: 568)
    }
}
