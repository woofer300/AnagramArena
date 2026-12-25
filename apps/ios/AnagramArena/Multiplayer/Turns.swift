import Foundation

/// SwiftData holds the outbox and attempt IDs. Always re-read it after an
/// await: a checkpoint, a bookmark or a private history merge may have landed.
final class Turns {
    let me: Player
    let store: MatchStore
    let transport: any MatchTransport
    var active = true
    private var updating = Set<String>()
    private var refreshes: [String: Task<MatchRecord?, Error>] = [:]

    init(me: Player, store: MatchStore, transport: any MatchTransport) {
        self.me = me
        self.store = store
        self.transport = transport
    }

    private func check() throws {
        try Task.checkCancellation()
        if !active { throw CancellationError() }
    }

    private func lock(_ id: String) async throws {
        guard active, updating.insert(id).inserted else { throw MatchError.unavailable }
        if let refresh = refreshes[id] { _ = await refresh.result }
    }

    func create(friend: Player?, config: GameConfig, board: Board, rank: Int,
                rematchID: String? = nil, live: Bool = false) async throws -> MatchRecord {
        let mode: GameMode = live ? .live : friend == nil ? .quick : .friend
        guard config.valid(for: mode), friend?.id != me.id, !live || friend != nil else { throw MatchError.invalid }
        let plan = MatchPlan(mode: mode, config: config, board: board, rank: rank)
        try await lock(plan.id)
        defer { updating.remove(plan.id) }
        try check()
        if mode == .friend {
            var record = MatchRecord(plan: plan, me: me, opponent: friend, phase: .sending)
            record.hostID = me.id
            try store.save(SavedMatch(record: record, detail: MatchDetail(solutions: board.solutions)))
        }
        let state = try await transport.create(plan: plan, opponentID: friend?.id, rematchID: rematchID)
        guard state.plan.mode == mode, !mode.isFriend || (state.plan == plan && state.opponent?.id == friend?.id)
        else { throw MatchError.invalid }
        return try await incorporate(state, id: state.plan.id).0.record
    }

    private func incorporate(_ response: MatchState, id: String) async throws -> (SavedMatch, Board) {
        let (state, board) = try await response.validated(id: id, me: me)
        try check()
        let previous = try store.load(id)
        let saved = try state.merge(previous, me: me, board: board)
        if previous != saved { try store.save(saved) }
        return (saved, board)
    }

    func respond(_ id: String, accept: Bool) async throws {
        try await lock(id)
        defer { updating.remove(id) }
        try check()
        guard var match = try store.load(id), accept ? match.record.phase == .invited : match.record.canDecline
        else { throw MatchError.invalid }
        if !accept {
            match.record.phase = .declining
            try store.save(match)
        }
        let state = try await transport.respond(id, accept: accept)
        _ = try await incorporate(state, id: id)
    }

    // The final WebSocket packet may never leave the phone (e.g. switching
    // apps while connecting). Retry the same cancellation over HTTP.
    func abandonLobby(_ id: String) throws {
        guard active, var game = try store.load(id), game.record.plan.mode == .live,
              game.record.started == nil, !game.record.archived else { return }
        game.record.phase = .declining
        try store.save(game)
    }

    func claim(_ id: String) async throws -> (SavedMatch, Board) {
        try await lock(id)
        defer { updating.remove(id) }
        try check()
        guard var game = try store.load(id), game.record.phase == .ready, game.record.started == nil else {
            throw MatchError.alreadyPlayed
        }
        let attempt = game.record.claimID ?? UUID()
        game.record.claimID = attempt
        try store.save(game)
        let state = try await transport.start(id, attempt: attempt)
        let (reserved, board) = try await incorporate(state, id: id)
        guard state.attempt == attempt, reserved.record.phase == .ready,
              reserved.record.claimID == attempt else { throw MatchError.alreadyPlayed }
        return (reserved, board)
    }

    @discardableResult
    func refresh(_ id: String) async throws -> MatchRecord? {
        guard !updating.contains(id) else { return nil }
        if let task = refreshes[id] { return try await task.value }
        let task = Task { try await reconcile(id) }
        refreshes[id] = task
        defer { refreshes[id] = nil }
        return try await task.value
    }

    private func reconcile(_ id: String) async throws -> MatchRecord? {
        try check()
        let prior = try store.summary(id)
        if prior?.phase == .playing { return prior }
        var state: MatchState
        if let prior, prior.phase == .sending {
            state = try await transport.create(plan: prior.plan, opponentID: prior.opponent?.id, rematchID: nil)
        } else {
            state = try await transport.fetch(id)
        }
        try check()
        if prior?.phase == .declining, !state.declined, state.attempt == nil || state.plan.mode == .live {
            do { state = try await transport.respond(id, accept: false) }
            catch let error as ServiceError where error.status == 409 {
                // A reservation or the live deadline won the race.
                state = try await transport.fetch(id)
            }
        }
        if !state.declined, state.local == nil, let saved = try store.load(id),
           saved.record.phase == .submitting, saved.record.plan.mode.isAsync,
           let result = saved.record.local, let attempt = saved.record.claimID {
            guard state.plan == saved.record.plan, state.attempt == attempt else { throw MatchError.invalid }
            let round = SharedRound(result: result, tape: saved.detail.localTape)
            state = try await transport.submit(id, attempt: attempt, round: round)
        }
        return try await incorporate(state, id: id).0.record
    }
}
