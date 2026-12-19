import Foundation

struct TurnSnapshot {
    let id: String
    var opponent: Player?
    var mine: Bool
    var invited = false
    var declined = false
    var ended = false
    var limit: Int
    var data: Data?
}

enum TurnWrite: Equatable {
    case save, pass, end(Outcome?), decline
}

@MainActor
protocol TurnTransport: AnyObject {
    func find(friend: Player?) async throws -> TurnSnapshot
    func rematch(_ id: String) async throws -> TurnSnapshot
    func ids() async throws -> [String]
    func fetch(_ id: String) async throws -> TurnSnapshot
    func accept(_ id: String) async throws -> TurnSnapshot
    func write(_ action: TurnWrite, data: Data, snapshot: TurnSnapshot) async throws
}

/// Game Center owns the current turn. The durable local phase doubles as the
/// outbox; always reread the server before resending after an ambiguous error.
final class Turns {
    let me: Player
    let store: MatchStore
    let transport: any TurnTransport
    private var updating: Set<String> = []
    var active = true

    init(me: Player, store: MatchStore, transport: any TurnTransport) {
        self.me = me
        self.store = store
        self.transport = transport
    }

    private func lock(_ id: String) throws {
        guard active, updating.insert(id).inserted else { throw MatchError.unavailable }
    }

    func create(friend: Player?, config: GameConfig, board: Board, percentile: Double,
                rematchID: String? = nil) async throws -> MatchRecord {
        let mode: GameMode = friend == nil ? .quick : .friend
        guard config.valid(for: mode) else { throw MatchError.invalid }
        let snapshot: TurnSnapshot
        if let rematchID { snapshot = try await transport.rematch(rematchID) }
        else { snapshot = try await transport.find(friend: friend) }
        try lock(snapshot.id)
        defer { updating.remove(snapshot.id) }
        if let data = snapshot.data, !data.isEmpty {
            let (state, board) = try await read(snapshot)
            guard state.plan.mode == mode, friend == nil || snapshot.opponent?.id == friend?.id
            else { throw MatchError.invalid }
            return try merge(snapshot, state: state, board: board).record
        }
        guard snapshot.mine, !snapshot.ended,
              friend == nil || snapshot.opponent == nil || snapshot.opponent?.id == friend?.id
        else { throw MatchError.invalid }
        let plan = MatchPlan(id: snapshot.id, mode: mode, config: config, board: board, percentile: percentile)
        var record = MatchRecord(plan: plan, me: me, opponent: friend ?? snapshot.opponent, phase: .sending)
        record.hostID = me.id
        var match = SavedMatch(record: record, detail: MatchDetail(solutions: board.solutions))
        try store.save(match)
        try await initialize(snapshot, game: &match)
        return match.record
    }

    private func initialize(_ snapshot: TurnSnapshot, game: inout SavedMatch) async throws {
        let plan = game.record.plan
        let friend = plan.mode == .friend
        let packet = TurnState(plan: plan, host: me.id, guest: friend ? game.record.opponent?.id : nil)
        // Game Center sends the invitation only after the first turn ends.
        // Use that turn solely for setup; the recipient plays first.
        try await write(friend ? .pass : .save, state: packet, snapshot: snapshot)
        game.record.phase = friend ? .waiting : .ready
        try store.save(game)
    }

    private func write(_ action: TurnWrite, state: TurnState, snapshot: TurnSnapshot) async throws {
        guard active, !snapshot.ended, snapshot.mine || (action == .decline && snapshot.invited)
        else { throw MatchError.unavailable }
        try await transport.write(action, data: state.packed(limit: snapshot.limit), snapshot: snapshot)
    }

    private func read(_ snapshot: TurnSnapshot) async throws -> (TurnState, Board) {
        guard let data = snapshot.data, data.count <= snapshot.limit else { throw MatchError.invalid }
        let state = try MatchWire.decode(TurnState.self, from: data)
        return try await state.validate(id: snapshot.id, me: me, opponent: snapshot.opponent)
    }

    private func merge(_ snapshot: TurnSnapshot, state: TurnState, board: Board) throws -> SavedMatch {
        guard active else { throw CancellationError() }
        let old = try store.load(snapshot.id)
        var game = old ?? SavedMatch(record: MatchRecord(plan: state.plan, me: me),
                                     detail: MatchDetail(solutions: board.solutions))
        var record = game.record
        guard record.plan == state.plan, record.me.id == me.id, record.hostID == nil || record.hostID == state.host,
              record.opponent == nil || snapshot.opponent == nil || record.opponent?.id == snapshot.opponent?.id
        else { throw MatchError.invalid }
        if record.archived || record.phase == .playing { return game }
        record.opponent = snapshot.opponent ?? record.opponent
        record.hostID = state.host
        let other = record.opponent.flatMap { state.rounds[$0.id] }
        record.opponentPlayed = other != nil
        if let own = state.rounds[me.id] {
            if record.local == nil {
                record.phase = .ready
                try record.begin(at: own.result.start)
                try record.finish(own.result)
                game.detail.localTape = own.tape
            }
            guard record.local == own.result else { throw MatchError.invalid }
        }
        if snapshot.declined || state.declined {
            record.phase = .declined
        } else if snapshot.ended {
            if let other, state.rounds[me.id] != nil, let local = record.local {
                try record.resolve(other: other.result, at: max(local.finish, other.result.finish))
                game.detail.rivalTape = other.tape
            } else {
                record.phase = .interrupted
            }
        } else if state.rounds[me.id] != nil {
            record.phase = .waiting
        } else if record.local != nil {
            record.phase = .submitting
        } else if snapshot.invited {
            record.phase = .invited
        } else if snapshot.mine, state.claim == nil || (state.claimant == me.id && state.claim == record.claimID) {
            record.phase = .ready
        } else {
            record.phase = .waiting
        }
        game.record = record
        if game != old { try store.save(game) }
        return game
    }

    func respond(_ id: String, accept: Bool) async throws {
        try lock(id)
        defer { updating.remove(id) }
        var snapshot = try await transport.fetch(id)
        var (state, board) = try await read(snapshot)
        var game = try merge(snapshot, state: state, board: board)
        guard (game.record.canDecline && state.rounds.isEmpty) ||
                (accept && snapshot.invited && state.plan.mode == .quick) else { throw MatchError.invalid }
        if accept {
            if snapshot.invited { snapshot = try await transport.accept(id) }
            if game.record.phase == .invited, state.plan.mode == .friend { try game.record.respond(accept: true) }
            game.record.phase = snapshot.mine ? .ready : .waiting
        } else {
            state.declined = true
            try await write(.decline, state: state, snapshot: snapshot)
            game.record.phase = .declined
        }
        try store.save(game)
    }

    func claim(_ id: String) async throws -> (SavedMatch, Board) {
        try lock(id)
        defer { updating.remove(id) }
        let snapshot = try await transport.fetch(id)
        var (state, board) = try await read(snapshot)
        var game = try merge(snapshot, state: state, board: board)
        guard game.record.phase == .ready, game.record.local == nil, !snapshot.invited,
              snapshot.mine, state.rounds[me.id] == nil else { throw MatchError.alreadyPlayed }
        if state.claim == nil {
            let token = game.record.claimID ?? UUID()
            game.record.claimID = token
            try store.save(game)
            state.claim = token
            state.claimant = me.id
            try await write(.save, state: state, snapshot: snapshot)
        }
        let fresh = try await transport.fetch(id)
        let (confirmed, _) = try await read(fresh)
        guard active, fresh.mine, !fresh.ended, confirmed.plan == game.record.plan,
              confirmed.claimant == me.id, confirmed.claim == game.record.claimID,
              confirmed.rounds[me.id] == nil else { throw MatchError.alreadyPlayed }
        return (game, board)
    }

    @discardableResult
    func refresh(_ id: String) async throws -> MatchRecord? {
        if updating.contains(id) { return nil }
        try lock(id)
        defer { updating.remove(id) }
        let snapshot = try await transport.fetch(id)
        guard active else { throw CancellationError() }
        if snapshot.data?.isEmpty != false {
            guard var game = try store.load(id), game.record.phase == .sending else { return nil }
            try await initialize(snapshot, game: &game)
            return game.record
        }
        var (state, board) = try await read(snapshot)
        var game = try merge(snapshot, state: state, board: board)
        guard game.record.phase == .submitting, let local = game.record.local, snapshot.mine,
              state.claimant == me.id, let token = state.claim, token == game.record.claimID else {
            return game.record
        }
        state.claim = nil
        state.claimant = nil
        state.rounds[me.id] = SharedRound(result: local, tape: game.detail.localTape)
        if let opponent = game.record.opponent, let other = state.rounds[opponent.id] {
            try await write(.end(Outcome.resolve(local, other.result)), state: state, snapshot: snapshot)
            try game.record.resolve(other: other.result, at: max(local.finish, other.result.finish))
            game.detail.rivalTape = other.tape
        } else {
            try await write(.pass, state: state, snapshot: snapshot)
            game.record.phase = .waiting
        }
        try store.save(game)
        return game.record
    }
}
