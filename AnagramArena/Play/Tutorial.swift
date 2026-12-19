import Foundation
import Observation

private extension BoardLibrary {
    func tutorialBoard() throws -> (Board, [Int]) {
        let layout = "SCOANTR"
        let key = String(layout.sorted())
        let index = try index(for: layout.count)
        guard let entry = index.entries.first(where: { $0.key == key }) else { throw LoadError.invalidIndex }
        let board = try board(for: entry)
        let homes = layout.compactMap { board.letters.firstIndex(of: $0) }
        guard Set(homes).count == layout.count else { throw LoadError.invalidIndex }
        return (board, homes)
    }
}

/// A local play session with no match, start receipt or result callbacks.
@Observable
final class Tutorial {
    enum Step: Int, CaseIterable {
        case firstWord, longerWord, returnTile, clear, shuffle, ready
    }

    enum Target: Equatable {
        case tile(Int), submit, clear, shuffle, finish
    }

    struct Hint {
        let title: String
        let detail: String
        let target: Target
    }

    private static let shortWord = "CAT"
    private static let longWord = "CATS"
    let session: PlaySession
    private var practiced: Set<Step> = []

    init(feedback: @escaping (SoundCue) -> Void) async throws {
        let (board, homes) = try await BoardLibrary.shared.tutorialBoard()
        for word in [Self.shortWord, Self.longWord] {
            guard board.solutions.contains(word), board.mask.display(word) == word else { throw MatchError.invalid }
        }
        session = PlaySession(board: board, seconds: nil, homes: homes, feedback: feedback)
    }

    var step: Step {
        Step.allCases.first { !practiced.contains($0) } ?? .ready
    }

    func send(_ action: Round.Action) {
        switch action {
        case .finishPractice, .forfeit: return
        case .tap, .submit, .shuffle, .clear: break
        }
        // Credit what the player actually did, even when they explore out of order.
        switch session.send(action) {
        case .submitted(let submission):
            guard case .scored = submission.verdict else { return }
            practiced.insert(.firstWord)
            let found = session.round.found
            if found.count >= 2, found.contains(where: { $0.count >= Self.longWord.count }) {
                practiced.insert(.longerWord)
            }
        case .returned: practiced.insert(.returnTile)
        case .cleared: practiced.insert(.clear)
        case .shuffled: practiced.insert(.shuffle)
        case .selected, nil: break
        }
    }

    var hint: Hint {
        let round = session.round
        switch step {
        case .firstWord, .longerWord:
            return spellingHint(round)
        case .returnTile:
            if round.selection.count < 3 {
                return Hint(title: "Try an edit", detail: "Pick any three tiles to practice making a change.",
                            target: .tile(nextTile(round)))
            }
            let tile = round.selection[1]
            return Hint(title: "Tap the selected \(round.board.letters[tile])",
                        detail: "It goes back to its own spot. The gap closes automatically.", target: .tile(tile))
        case .clear:
            if round.selection.isEmpty {
                return Hint(title: "Try Clear", detail: "Pick a tile to start a new word.", target: .tile(nextTile(round)))
            }
            return Hint(title: "Clear your word", detail: "Tap Clear to send all selected tiles home at once.",
                        target: .clear)
        case .shuffle:
            return Hint(title: "Shuffle the tiles", detail: "Mix up the same letters to spot new words.",
                        target: .shuffle)
        case .ready:
            return Hint(title: "You\u{2019}ve got it!", detail: "Keep finding words or tap Finish.", target: .finish)
        }
    }

    private func nextTile(_ round: Round) -> Int {
        round.homes.first { !round.selection.contains($0) }!
    }

    private func spellingHint(_ round: Round) -> Hint {
        let short = Self.shortWord, long = Self.longWord
        let comparing = step == .longerWord
        let goal = comparing && !round.found.contains(long) ? long : short
        let selected = String(round.selection.map { round.board.letters[$0] })
        let low = round.board.points[short.count].formatted()
        let high = round.board.points[long.count].formatted()
        let comparison = "One extra letter takes \(short) from \(low) points to \(high) for \(long)."
        if selected == goal {
            return Hint(title: "Submit \(goal)", detail: comparing ? comparison : "A new 3-letter word earns \(low) points.",
                        target: .submit)
        }
        if goal.hasPrefix(selected), let next = goal.dropFirst(selected.count).first,
           let tile = round.board.letters.firstIndex(of: next) {
            return Hint(title: "Spell \(goal)", detail: comparing ? comparison : "Tap the letters in order. Words need at least 3 letters.",
                        target: .tile(tile))
        }
        if round.canSubmit {
            return Hint(title: "Try your word", detail: "Tap Submit to check it. Only new words score.", target: .submit)
        }
        return Hint(title: "Try another word", detail: "Keep going, or tap a selected tile to get back to \(goal).",
                    target: .tile(round.selection.last!))
    }
}
