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

nonisolated extension SharedRound {
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        result = try fields.decode(Performance.self, forKey: .result)
        // A malformed optional recording must not hide a verifiable score.
        tape = try? fields.decode(Data.self, forKey: .tape)
    }
}

nonisolated struct TurnState: Codable, Sendable {
    let plan: MatchPlan
    let host: String
    let guest: String?
    var seatFormat: Int?
    var claim: UUID?
    var claimant: String?
    var rounds: [String: SharedRound] = [:]
    var declined = false
    var challenge: ChallengeTicket?
    var guestBinding: Data?

    // A stranger's scoped ID need not match the ID on their own device.
    // GameKit keeps participant indices fixed, including the unfilled seat.
    func usingSeats(local: String, opponent: String?, index: Int) throws -> Self {
        guard (0...1).contains(index), opponent != local else { throw MatchError.invalid }
        // A client that only understands format 1 must not take a turn in a
        // challenge whose attempt is reserved outside Game Center.
        return try remapPlayers(format: challenge == nil ? 1 : 2) { id in
            if id == local { return String(index) }
            if id == opponent || (opponent == nil && local == host && id == guest) { return String(1 - index) }
            throw MatchError.invalid
        }
    }

    func localized(local: String, opponent: String?, index: Int) throws -> Self {
        // Older turns used Game Center IDs directly.
        guard let seatFormat else {
            guard challenge == nil else { throw MatchError.invalid }
            return self
        }
        guard seatFormat == (challenge == nil ? 1 : 2) else { throw MatchError.incompatible }
        guard (0...1).contains(index), opponent != local else { throw MatchError.invalid }
        return try remapPlayers(format: nil) { seat in
            if seat == String(index) { return local }
            if seat == String(1 - index), let opponent { return opponent }
            // A second host device may not have an opponent object until the
            // invitation is accepted. Never use this placeholder as a player ID.
            if challenge != nil, host == String(index), seat == String(1 - index), rounds.isEmpty {
                return "unfilled"
            }
            throw MatchError.invalid
        }
    }

    private func remapPlayers(format: Int?, _ id: (String) throws -> String) throws -> Self {
        guard plan.mode.isAsync, rounds.count <= 2 else { throw MatchError.invalid }
        var state = try Self(plan: plan, host: id(host), guest: guest.map(id), seatFormat: format,
                             claim: claim, claimant: claimant.map(id), declined: declined,
                             challenge: challenge, guestBinding: guestBinding)
        for (player, round) in rounds { state.rounds[try id(player)] = round }
        return state
    }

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
        let first = guest ?? host
        guard seatFormat == nil, plan.mode.isAsync, plan.id == id, opponent?.id != me.id,
              players.contains(host), host != guest,
              plan.mode != .friend || guest != nil,
              plan.mode != .quick || (guest == nil && !declined),
              host == me.id || guest == nil || guest == me.id,
              host != me.id || opponent == nil || guest == nil || guest == opponent?.id,
              !declined || (rounds.isEmpty && claim == nil), rounds.keys.allSatisfy(players.contains),
              rounds.isEmpty || rounds[first] != nil,
              (claim == nil) == (claimant == nil),
              claimant.map({ players.contains($0) && rounds[$0] == nil && (!rounds.isEmpty || $0 == first) }) ?? true
        else { throw MatchError.invalid }
        if let challenge {
            guard plan.mode == .friend, claim == nil,
                  rounds.isEmpty ? guestBinding == nil : guestBinding?.count == 32
            else { throw MatchError.invalid }
            try challenge.validate(host: host, guest: opponent == nil ? nil : guest)
        } else if guestBinding != nil {
            throw MatchError.invalid
        }
        let board = try await BoardLibrary.shared.validate(plan, requireReplay: rounds.count < 2)
        var checked = self
        checked.rounds = try rounds.mapValues { try $0.checked(plan: plan, board: board) }
        return (checked, board)
    }
}
