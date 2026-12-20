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
    var localSeat = 0
    var localActive = true
}

enum TurnWrite: Equatable {
    case save, pass, passResult, end(Outcome?), decline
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
    let challenges: (any ChallengeTransport)?
    private var updating: Set<String> = []
    private var refreshes: [String: Task<MatchRecord?, Error>] = [:]
    var active = true

    init(me: Player, store: MatchStore, transport: any TurnTransport, challenges: (any ChallengeTransport)? = nil) {
        self.me = me
        self.store = store
        self.transport = transport
        self.challenges = challenges
    }

    private func lock(_ id: String) async throws {
        guard active, updating.insert(id).inserted else { throw MatchError.unavailable }
        // GameKit can deliver a first-turn event before find() returns.
        // Let that read finish without losing the action that created the game.
        if let refresh = refreshes[id] { _ = await refresh.result }
        guard active else {
            updating.remove(id)
            throw CancellationError()
        }
    }

    func create(friend: Player?, config: GameConfig, board: Board, percentile: Double,
                rematchID: String? = nil) async throws -> MatchRecord {
        let mode: GameMode = friend == nil ? .quick : .friend
        guard config.valid(for: mode) else { throw MatchError.invalid }
        var challenge: ChallengeTicket?
        if let friend {
            guard friend.id != me.id, let challenges else { throw MatchError.unavailable }
            let account = try await challenges.account()
            guard active else { throw CancellationError() }
            challenge = ChallengeTicket(host: me.id, guest: friend.id, account: account)
        }
        var snapshot: TurnSnapshot
        if let rematchID { snapshot = try await transport.rematch(rematchID) }
        else { snapshot = try await transport.find(friend: friend) }
        let id = snapshot.id
        let needsReload = refreshes[id] != nil
        try await lock(id)
        defer { updating.remove(id) }
        if needsReload { snapshot = try await transport.fetch(id) }
        guard active, snapshot.id == id else { throw MatchError.unavailable }
        if let data = snapshot.data, !data.isEmpty {
            let (state, board) = try await read(snapshot)
            guard state.plan.mode == mode, friend == nil || snapshot.opponent?.id == friend?.id
            else { throw MatchError.invalid }
            if let ticket = state.challenge {
                return try await reconcileChallenge(snapshot, state: state, board: board, ticket: ticket)
            }
            return try merge(snapshot, state: state, board: board).record
        }
        guard snapshot.mine, !snapshot.ended,
              friend == nil || snapshot.opponent == nil || snapshot.opponent?.id == friend?.id
        else { throw MatchError.invalid }
        let plan = MatchPlan(id: snapshot.id, mode: mode, config: config, board: board, percentile: percentile)
        var record = MatchRecord(plan: plan, me: me, opponent: friend ?? snapshot.opponent, phase: .sending)
        record.hostID = me.id
        record.challenge = challenge
        var match = SavedMatch(record: record, detail: MatchDetail(solutions: board.solutions))
        try store.save(match)
        try await initialize(snapshot, game: &match)
        return match.record
    }

    private func initialize(_ snapshot: TurnSnapshot, game: inout SavedMatch) async throws {
        let plan = game.record.plan
        let friend = plan.mode == .friend
        let packet = TurnState(plan: plan, host: me.id, guest: friend ? game.record.opponent?.id : nil,
                               challenge: game.record.challenge)
        if let ticket = packet.challenge {
            let box = try await mailbox(for: game.record, ticket: ticket)
            try await box.prepareInvitation()
        }
        // The first pass sends the invitation. Only old setup turns require
        // the sender to wait for a reply before playing.
        try await write(friend ? .pass : .save, state: packet, snapshot: snapshot)
        game.record.phase = friend && packet.challenge == nil ? .waiting : .ready
        try store.save(game)
    }

    func write(_ action: TurnWrite, state: TurnState, snapshot: TurnSnapshot) async throws {
        guard active, !snapshot.ended, snapshot.mine || (action == .decline && snapshot.invited)
        else { throw MatchError.unavailable }
        let wire = try state.usingSeats(local: me.id, opponent: snapshot.opponent?.id, index: snapshot.localSeat)
        try await transport.write(action, data: wire.packed(limit: snapshot.limit), snapshot: snapshot)
        guard active else { throw CancellationError() }
    }

    func read(_ snapshot: TurnSnapshot) async throws -> (TurnState, Board) {
        guard let data = snapshot.data, data.count <= snapshot.limit else { throw MatchError.invalid }
        let opponent = try snapshot.opponent ?? store.summary(snapshot.id)?.opponent
        let state = try MatchWire.decode(TurnState.self, from: data)
            .localized(local: me.id, opponent: opponent?.id, index: snapshot.localSeat)
        guard state.rounds.count < 2 || snapshot.ended,
              !state.declined || snapshot.ended || snapshot.declined else { throw MatchError.invalid }
        if let existing = try store.summary(snapshot.id), state.challenge != existing.challenge {
            throw MatchError.invalid
        }
        return try await state.validate(id: snapshot.id, me: me, opponent: opponent)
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
            }
            guard record.local == own.result else { throw MatchError.invalid }
            if game.detail.localTape == nil { game.detail.localTape = own.tape }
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
            // A delayed pre-pass snapshot must not requeue an acknowledged result.
            if record.phase == .waiting { return game }
            record.phase = .submitting
        } else if snapshot.invited {
            record.phase = .invited
        } else if state.claimant == me.id, state.claim != record.claimID {
            record.phase = .claimedElsewhere
        } else if snapshot.mine, !state.rounds.isEmpty || (state.guest ?? state.host) == me.id,
                  state.claim == nil || state.claimant == me.id {
            record.phase = .ready
        } else {
            record.phase = .waiting
        }
        game.record = record
        if game != old { try store.save(game) }
        return game
    }

    func respond(_ id: String, accept: Bool) async throws {
        try await lock(id)
        defer { updating.remove(id) }
        var snapshot = try await transport.fetch(id)
        guard snapshot.id == id else { throw MatchError.invalid }
        var (state, board) = try await read(snapshot)
        if let ticket = state.challenge {
            try await respondToChallenge(snapshot, state: state, board: board, ticket: ticket, accept: accept)
            return
        }
        var game = try merge(snapshot, state: state, board: board)
        guard (game.record.canDecline && state.rounds.isEmpty) ||
                (accept && snapshot.invited && state.plan.mode == .quick) else { throw MatchError.invalid }
        if accept {
            if snapshot.invited {
                snapshot = try await transport.accept(id)
                guard active, snapshot.id == id, !snapshot.invited else { throw MatchError.unavailable }
                let (accepted, board) = try await read(snapshot)
                _ = try merge(snapshot, state: accepted, board: board)
            }
            return
        }
        state.declined = true
        try await write(.decline, state: state, snapshot: snapshot)
        game.record.phase = .declined
        try store.save(game)
    }

    func claim(_ id: String) async throws -> (SavedMatch, Board) {
        try await lock(id)
        defer { updating.remove(id) }
        let snapshot = try await transport.fetch(id)
        guard snapshot.id == id else { throw MatchError.invalid }
        var (state, board) = try await read(snapshot)
        if let ticket = state.challenge {
            return try await claimChallenge(snapshot, state: state, board: board, ticket: ticket)
        }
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
        guard active, fresh.mine, !fresh.ended, confirmed.plan == game.record.plan, confirmed.host == state.host,
              confirmed.guest == state.guest, confirmed.rounds.mapValues(\.result) == state.rounds.mapValues(\.result),
              !fresh.invited, !fresh.declined, !confirmed.declined, fresh.localSeat == snapshot.localSeat,
              confirmed.claimant == me.id, confirmed.claim == game.record.claimID,
              confirmed.rounds[me.id] == nil else { throw MatchError.alreadyPlayed }
        return (game, board)
    }

    @discardableResult
    func refresh(_ id: String) async throws -> MatchRecord? {
        guard active else { throw CancellationError() }
        if updating.contains(id) { return nil }
        if let existing = refreshes[id] { return try await existing.value }
        let task = Task {
            defer { refreshes[id] = nil }
            return try await reconcile(id)
        }
        refreshes[id] = task
        return try await task.value
    }

    private func reconcile(_ id: String) async throws -> MatchRecord? {
        let record = try store.summary(id)
        if let record, record.archived, record.finalizationPending != true,
           let ticket = record.challenge {
            try await retireChallenge(record, ticket: ticket)
            return record
        }
        let snapshot = try await transport.fetch(id)
        guard active else { throw CancellationError() }
        guard snapshot.id == id else { throw MatchError.invalid }
        if (snapshot.declined && record != nil) || snapshot.data?.isEmpty != false {
            guard var game = try store.load(id), !game.record.archived else { return nil }
            if let ticket = game.record.challenge, snapshot.declined {
                return try await declinedChallenge(game, ticket: ticket, native: true)
            }
            if game.record.challenge != nil && snapshot.ended { throw MatchError.unavailable }
            if snapshot.declined || snapshot.ended {
                guard game.record.phase != .playing else { return game.record }
                game.record.phase = snapshot.declined && game.record.local == nil ? .declined : .interrupted
                try store.save(game)
                return game.record
            }
            guard game.record.phase == .sending else { return nil }
            try await initialize(snapshot, game: &game)
            return game.record
        }
        var (state, board) = try await read(snapshot)
        if let ticket = state.challenge {
            return try await reconcileChallenge(snapshot, state: state, board: board, ticket: ticket)
        }
        let game = try merge(snapshot, state: state, board: board)
        guard game.record.phase == .submitting, let local = game.record.local, snapshot.mine,
              state.claimant == me.id, let token = state.claim, token == game.record.claimID else {
            return game.record
        }
        state.claim = nil
        state.claimant = nil
        state.rounds[me.id] = SharedRound(result: local, tape: game.detail.localTape)
        var acknowledged = snapshot
        if let opponent = game.record.opponent, let other = state.rounds[opponent.id] {
            try await write(.end(Outcome.resolve(local, other.result)), state: state, snapshot: snapshot)
            acknowledged.ended = true
        } else {
            try await write(.pass, state: state, snapshot: snapshot)
        }
        // A bookmark, a missing tape or the completed pair may have arrived
        // from another device while the write was in flight.
        return try merge(acknowledged, state: state, board: board).record
    }
}
