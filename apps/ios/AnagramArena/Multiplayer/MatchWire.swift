import Foundation

nonisolated struct SharedRound: Codable, Equatable, Sendable {
    let result: Performance
    var tape: Data?

    func checked(plan: MatchPlan, board: Board) throws -> SharedRound {
        try result.validate(for: plan, solutions: board.solutions)
        guard let tape, (try? Recording.validatedSteps(tape, result: result, plan: plan, board: board)) != nil
        else { return SharedRound(result: result) }
        return self
    }
}

nonisolated extension SharedRound {
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        result = try fields.decode(Performance.self, forKey: .result)
        // A malformed optional recording must not hide a verifiable score.
        tape = try? fields.decode(Data.self, forKey: .tape)
    }
}
