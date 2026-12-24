import Foundation

nonisolated struct MatchChanges: Codable, Sendable {
    let ids: [String]
    let cursor: Int
    var more = false
}

protocol MatchTransport: Sendable {
    func create(plan: MatchPlan, opponentID: String?, rematchID: String?) async throws -> MatchState
    func changes(after: Int) async throws -> MatchChanges
    func fetch(_ id: String) async throws -> MatchState
    func respond(_ id: String, accept: Bool) async throws -> MatchState
    func start(_ id: String, attempt: UUID) async throws -> MatchState
    func submit(_ id: String, attempt: UUID, round: SharedRound) async throws -> MatchState
}

nonisolated struct MatchAPI: MatchTransport {
    let api: ArenaAPI

    private struct Invitation: Encodable {
        let plan: MatchPlan
        let opponentID: String?
        let rematchID: String?
    }

    private struct Submission: Encodable {
        let attempt: UUID
        let round: SharedRound
    }

    func create(plan: MatchPlan, opponentID: String?, rematchID: String?) async throws -> MatchState {
        let body = Invitation(plan: plan, opponentID: opponentID, rematchID: rematchID)
        return try await api.call("matches", method: "POST", body: body)
    }

    func changes(after cursor: Int) async throws -> MatchChanges {
        try await api.call("matches", query: [URLQueryItem(name: "after", value: String(cursor))])
    }

    func fetch(_ id: String) async throws -> MatchState {
        try await api.call("matches/\(id)")
    }

    func respond(_ id: String, accept: Bool) async throws -> MatchState {
        try await api.call("matches/\(id)/" + (accept ? "accept" : "decline"), method: "POST")
    }

    func start(_ id: String, attempt: UUID) async throws -> MatchState {
        try await api.call("matches/\(id)/start", method: "POST", body: ["attempt": attempt])
    }

    func submit(_ id: String, attempt: UUID, round: SharedRound) async throws -> MatchState {
        var shared = round
        if (shared.tape?.count ?? 0) > 128 * 1024 { shared.tape = nil }
        let body = Submission(attempt: attempt, round: shared)
        return try await api.call("matches/\(id)/result", method: "PUT", body: body)
    }
}
