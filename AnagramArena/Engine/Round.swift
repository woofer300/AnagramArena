nonisolated struct Submission: Equatable, Sendable {
    enum Verdict: Equatable, Sendable {
        case scored(Int)
        case duplicate
        case invalid
    }

    let displayWord: String
    let verdict: Verdict

    var message: String {
        switch verdict {
        case .scored(let points): "\(displayWord) (+\(points))"
        case .duplicate: "\(displayWord) (Already used)"
        case .invalid: "\(displayWord) (Not in the vocabulary)"
        }
    }
}

nonisolated struct Round: Sendable {
    enum Slot: Equatable, Sendable {
        case bank(Int)
        case word(Int)
    }

    enum Action: Sendable {
        case tap(Slot)
        case shuffle
        case submit
        case finishPractice
        case forfeit
    }

    enum Event: Equatable, Sendable {
        case selected
        case returned
        case shuffled
        case submitted(Submission)
    }

    enum End: Sendable {
        case timeUp
        case finished
        case forfeited
    }

    let board: Board
    let deadline: ContinuousClock.Instant?
    private(set) var homes: [Int]
    private(set) var selection: [Int] = []
    private(set) var found: Set<String> = []
    private(set) var score = 0
    private(set) var end: End?

    init(board: Board, seconds: Int?, start: ContinuousClock.Instant = .now) {
        self.board = board
        homes = board.letters.indices.shuffled()
        deadline = seconds.map { start + .seconds($0) }
    }

    var canSubmit: Bool { end == nil && selection.count >= 3 }

    func secondsLeft(at now: ContinuousClock.Instant) -> Int? {
        guard let deadline else { return nil }
        guard now < deadline else { return 0 }
        let remaining = (deadline - now).components
        return Int(remaining.seconds) + (remaining.attoseconds > 0 ? 1 : 0)
    }

    @discardableResult
    mutating func checkTime(at now: ContinuousClock.Instant) -> Event? {
        guard end == nil, let deadline, now >= deadline else { return nil }
        end = .timeUp
        return selection.isEmpty ? nil : submitSelection()
    }

    func tile(at slot: Slot) -> Int? {
        switch slot {
        case .bank(let column):
            guard homes.indices.contains(column) else { return nil }
            let id = homes[column]
            return selection.contains(id) ? nil : id
        case .word(let column):
            return selection.indices.contains(column) ? selection[column] : nil
        }
    }

    func slot(for tile: Int) -> Slot {
        if let index = selection.firstIndex(of: tile) { return .word(index) }
        return .bank(homes.firstIndex(of: tile)!)
    }

    @discardableResult
    mutating func apply(_ action: Action, at now: ContinuousClock.Instant = .now) -> Event? {
        // A late touch can detect expiry, but cannot change the word being scored.
        let expiry = checkTime(at: now)
        guard end == nil else { return expiry }

        switch action {
        case .tap(let slot):
            guard let tile = tile(at: slot) else { return nil }
            if case .word(let index) = slot {
                selection.remove(at: index)
                return .returned
            }
            selection.append(tile)
            return .selected

        case .shuffle:
            selection.removeAll(keepingCapacity: true)
            // A random cycle assigns every tile a different home in one pass.
            for i in homes.indices.dropFirst().reversed() {
                homes.swapAt(i, Int.random(in: 0..<i))
            }
            return .shuffled

        case .submit:
            guard canSubmit else { return nil }
            return submitSelection()

        case .finishPractice:
            if deadline == nil { end = .finished }
        case .forfeit:
            end = .forfeited
        }
        return nil
    }

    private mutating func submitSelection() -> Event {
        let word = String(selection.map { board.letters[$0] })
        selection.removeAll(keepingCapacity: true)
        let verdict: Submission.Verdict
        if !board.solutions.contains(word) {
            verdict = .invalid
        } else if !found.insert(word).inserted {
            verdict = .duplicate
        } else {
            let points = Scoring.points(for: word.utf8.count)
            score += points
            verdict = .scored(points)
        }
        return .submitted(Submission(displayWord: board.mask.display(word), verdict: verdict))
    }

    var result: RoundResult? {
        guard end != nil else { return nil }
        return RoundResult(board: board, found: found, score: score)
    }
}

nonisolated struct RoundResult: Sendable {
    let board: Board
    let found: Set<String>
    let score: Int
    let answers: [String]
    let scoredWords: [String]

    fileprivate init(board: Board, found: Set<String>, score: Int) {
        self.board = board
        self.found = found
        self.score = score
        answers = board.solutions.sorted { lhs, rhs in
            let left = Scoring.points(for: lhs.utf8.count)
            let right = Scoring.points(for: rhs.utf8.count)
            return left == right ? lhs < rhs : left > right
        }
        scoredWords = answers.filter(found.contains)
    }

    var pointsFraction: Double { Double(score) / Double(board.maximum) }
    var wordsFraction: Double { Double(found.count) / Double(answers.count) }
}
