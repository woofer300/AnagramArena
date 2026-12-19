import Compression
import Foundation

/// Bounded decode even when the input came from another Game Center client.
nonisolated enum MatchWire {
    static let capacity = 2 * 1_024 * 1_024

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let input = try encoder.encode(value)
        guard input.count < capacity else { throw MatchError.tooLarge }
        var bytes = [UInt8](repeating: 0, count: input.count + 512)
        let count = input.withUnsafeBytes { source in
            compression_encode_buffer(&bytes, bytes.count, source.bindMemory(to: UInt8.self).baseAddress!,
                                      source.count, nil, COMPRESSION_LZFSE)
        }
        guard count > 0 else { throw MatchError.tooLarge }
        return Data(bytes.prefix(count))
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard !data.isEmpty, data.count <= capacity else { throw MatchError.invalid }
        var bytes = [UInt8](repeating: 0, count: capacity)
        let count = data.withUnsafeBytes { source in
            compression_decode_buffer(&bytes, capacity, source.bindMemory(to: UInt8.self).baseAddress!,
                                      source.count, nil, COMPRESSION_LZFSE)
        }
        guard count > 0 && count < capacity else { throw MatchError.invalid }
        return try JSONDecoder().decode(type, from: Data(bytes.prefix(count)))
    }
}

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

nonisolated struct TurnState: Codable, Sendable {
    let plan: MatchPlan
    let host: String
    let guest: String?
    var claim: UUID?
    var claimant: String?
    var rounds: [String: SharedRound] = [:]
    var declined = false

    func packed(limit: Int) throws -> Data {
        var copy = self
        while true {
            if let data = try? MatchWire.encode(copy), data.count <= limit { return data }
            // Preserve both results, dropping the largest optional tape first.
            guard let key = copy.rounds.filter({ $0.value.tape != nil })
                .max(by: { ($0.value.tape?.count ?? 0) < ($1.value.tape?.count ?? 0) })?.key
            else { throw MatchError.tooLarge }
            copy.rounds[key]?.tape = nil
        }
    }

    func validate(id: String, me: Player, opponent: Player?) async throws -> (TurnState, Board) {
        let players = Set([me.id, opponent?.id].compactMap { $0 })
        guard plan.mode.isAsync, plan.id == id, players.contains(host), host != guest,
              plan.mode != .friend || guest != nil,
              plan.mode != .quick || (guest == nil && !declined),
              host == me.id || guest == nil || guest == me.id,
              host != me.id || opponent == nil || guest == nil || guest == opponent?.id,
              !declined || rounds.isEmpty, rounds.keys.allSatisfy(players.contains),
              (claim == nil) == (claimant == nil),
              claimant.map({ players.contains($0) && rounds[$0] == nil }) ?? true
        else { throw MatchError.invalid }
        let board = try await BoardLibrary.shared.validate(plan)
        var checked = self
        checked.rounds = try rounds.mapValues { try $0.checked(plan: plan, board: board) }
        return (checked, board)
    }
}
