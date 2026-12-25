import Foundation

nonisolated enum Move: Equatable, Sendable {
    case select(Int), remove(Int), shuffle([Int]), clear
    case accepted, invalid, duplicate
    case timeUp, finish, forfeit

    init(_ verdict: Submission.Verdict) {
        switch verdict {
        case .scored: self = .accepted
        case .invalid: self = .invalid
        case .duplicate: self = .duplicate
        }
    }
}

nonisolated struct Step: Equatable, Sendable {
    let ms: Int
    let move: Move
}

/// V1: millisecond delta (unsigned base 128), one opcode with inline tile ID,
/// followed only for a shuffle by the new bank order.
nonisolated struct Recording: Sendable {
    static func forUpload(_ tape: Data?) -> Data? {
        guard let tape, tape.count <= 128 * 1024 else { return nil }
        return tape
    }

    private(set) var data = Data([1])
    private(set) var result: Performance
    private let start: ContinuousClock.Instant

    init(start: ContinuousClock.Instant, date: Date) {
        self.start = start
        result = Performance(start: date)
    }

    mutating func observe(_ event: Round.Event?, previous: [Int], round: Round, at now: ContinuousClock.Instant) {
        let time = min(round.deadline ?? now, now)
        let ms = max(result.elapsedMS, Int((time - start) / .milliseconds(1)))
        switch event {
        case .selected:
            result.taps += 1
            append(UInt8(round.selection.last!), at: ms)
        case .returned:
            result.taps += 1
            let id = previous.first { !round.selection.contains($0) }!
            append(8 + UInt8(id), at: ms)
        case .shuffled:
            append(16, at: ms)
            data.append(contentsOf: round.homes.map(UInt8.init))
        case .cleared:
            append(17, at: ms)
        case .submitted(let submission):
            switch submission.verdict {
            case .scored(let points):
                let word = String(previous.map { round.board.letters[$0] })
                result.words.append(WordHit(word: word, points: points, ms: ms))
                append(18, at: ms)
            case .invalid:
                result.invalid += 1
                append(19, at: ms)
            case .duplicate:
                result.repeated += 1
                append(20, at: ms)
            }
        case nil: break
        }
        switch round.end {
        case .timeUp: append(21, at: ms)
        case .finished: append(22, at: ms)
        case .forfeited:
            result.forfeited = true
            append(23, at: ms)
        case nil: break
        }
    }

    private mutating func append(_ code: UInt8, at ms: Int) {
        var delta = ms - result.elapsedMS
        while delta >= 128 {
            data.append(UInt8(delta & 127) | 128)
            delta >>= 7
        }
        data.append(UInt8(delta))
        data.append(code)
        result.elapsedMS = ms
    }

    static func steps(_ data: Data, size: Int) throws -> [Step] {
        var bytes = data.makeIterator()
        guard bytes.next() == 1 else { throw MatchError.incompatible }
        var steps: [Step] = []
        var ms = 0
        while var byte = bytes.next() {
            var delta = Int(byte & 127)
            var shift = 7
            while byte >= 128 {
                guard shift < 63, let next = bytes.next() else { throw MatchError.invalid }
                byte = next
                delta |= Int(byte & 127) << shift
                shift += 7
            }
            guard delta <= Int.max - ms, let code = bytes.next() else { throw MatchError.invalid }
            ms += delta
            let move: Move
            switch code {
            case 0...7: move = .select(Int(code))
            case 8...15: move = .remove(Int(code) - 8)
            case 16:
                var order: [Int] = []
                for _ in 0..<size {
                    guard let id = bytes.next() else { throw MatchError.invalid }
                    order.append(Int(id))
                }
                move = .shuffle(order)
            case 17: move = .clear
            case 18: move = .accepted
            case 19: move = .invalid
            case 20: move = .duplicate
            case 21: move = .timeUp
            case 22: move = .finish
            case 23: move = .forfeit
            default: throw MatchError.invalid
            }
            steps.append(Step(ms: ms, move: move))
        }
        return steps
    }

    static func validatedSteps(_ data: Data, result: Performance, plan: MatchPlan, board: Board) throws -> [Step] {
        guard plan.versions.replay == Versions.current.replay else { throw MatchError.incompatible }
        let steps = try steps(data, size: plan.config.size)
        let earlySolo = plan.mode == .solo && result.elapsedMS < plan.config.seconds * 1_000
        let last: Move = result.forfeited ? .forfeit : plan.config.seconds == 0 || earlySolo ? .finish : .timeUp
        guard steps.last == Step(ms: result.elapsedMS, move: last) else { throw MatchError.invalid }
        var round = Round(board: board, seconds: nil, homes: plan.homes)
        var taps = 0, repeated = 0, invalid = 0, accepted = 0
        for (index, step) in steps.enumerated() {
            switch step.move {
            case .select, .remove: taps += 1
            case .duplicate: repeated += 1
            case .invalid:
                // Only expiry can submit one or two tiles, immediately before timeUp.
                guard round.canSubmit || (last == .timeUp && index == steps.count - 2 && step.ms == result.elapsedMS)
                else { throw MatchError.invalid }
                invalid += 1
            case .timeUp:
                guard round.selection.isEmpty else { throw MatchError.invalid }
            case .accepted:
                let word = String(round.selection.map { board.letters[$0] })
                guard accepted < result.words.count, result.words[accepted].word == word,
                      result.words[accepted].ms == step.ms else { throw MatchError.invalid }
                accepted += 1
            default: break
            }
            _ = try round.replay(step.move)
        }
        guard taps == result.taps, invalid == result.invalid, repeated == result.repeated,
              accepted == result.words.count, round.score == result.score else { throw MatchError.invalid }
        return steps
    }
}
