import Foundation

extension Turns {
    func mailbox(for record: MatchRecord, ticket: ChallengeTicket, guestBinding: Data? = nil) async throws -> ChallengeMailbox {
        guard active, let challenges, record.challenge == ticket, record.me.id == me.id,
              let host = record.hostID, record.plan.mode == .friend else { throw MatchError.invalid }
        let seat: ChallengeSeat = host == me.id ? .host : .guest
        try ticket.validate(host: host, guest: seat == .host ? record.opponent?.id : me.id)
        let account = try await challenges.account()
        guard active else { throw CancellationError() }
        if seat == .host {
            try ticket.verifyHost(account)
        } else if let guestBinding, ticket.guestBinding(account) != guestBinding {
            throw ChallengeError.changedAccount
        }
        return ChallengeMailbox(plan: record.plan, ticket: ticket, seat: seat, account: account, cloud: challenges)
    }

    private func challengeGame(_ snapshot: TurnSnapshot, state: TurnState, board: Board) throws -> SavedMatch {
        guard active else { throw CancellationError() }
        guard state.host == me.id || snapshot.localActive || snapshot.invited || snapshot.ended || snapshot.declined
        else { throw MatchError.unavailable }
        var game = try store.load(snapshot.id) ?? SavedMatch(
            record: MatchRecord(plan: state.plan, me: me, phase: snapshot.invited ? .invited : .ready),
            detail: MatchDetail(solutions: board.solutions))
        let record = game.record
        guard record.me.id == me.id, record.plan == state.plan,
              record.hostID == nil || record.hostID == state.host,
              record.opponent == nil || snapshot.opponent == nil || record.opponent?.id == snapshot.opponent?.id,
              !snapshot.invited || (state.guest == me.id && state.rounds.isEmpty)
        else { throw MatchError.invalid }
        game.record.hostID = state.host
        game.record.opponent = snapshot.opponent ?? record.opponent
        game.record.challenge = state.challenge
        return game
    }

    // Re-read after service calls. A private archive update may have delivered
    // a more complete pair, a longer tape or a newer bookmark in the meantime.
    private func persistChallenge(_ candidate: SavedMatch) throws -> SavedMatch {
        guard active else { throw CancellationError() }
        var game = candidate
        if let current = try store.load(game.record.id) {
            if current.record.phase == .playing { return current }
            if game.record.readyForCloud {
                game = try current.merging(server: game)
            } else if current.record.archived || current.record.canReview {
                return current
            }
            if current == game { return current }
        }
        try store.save(game)
        return game
    }

    func respondToChallenge(_ snapshot: TurnSnapshot, state: TurnState, board: Board,
                            ticket: ChallengeTicket, accept: Bool) async throws {
        let game = try challengeGame(snapshot, state: state, board: board)
        guard game.record.canDecline, !snapshot.ended, !snapshot.declined, state.rounds.isEmpty
        else { throw MatchError.invalid }
        if !accept && snapshot.invited {
            // Native invitation declines don't require an iCloud account.
            try await write(.decline, state: state, snapshot: snapshot)
            _ = try await declinedChallenge(game, ticket: ticket, native: true)
            return
        }
        let box = try await mailbox(for: game.record, ticket: ticket)
        if accept {
            try await box.verifyInvitation()
            guard active else { throw CancellationError() }
            let joined = snapshot.invited ? try await transport.accept(snapshot.id) : snapshot
            guard active, joined.id == snapshot.id, !joined.invited else { throw MatchError.unavailable }
            let (accepted, board) = try await read(joined)
            guard accepted.plan == state.plan, accepted.challenge == ticket else { throw MatchError.invalid }
            _ = try await reconcileChallenge(joined, state: accepted, board: board, ticket: ticket)
        } else {
            try await box.decline()
            _ = try await finishDecline(snapshot, state: state, game: game, ticket: ticket)
        }
    }

    private func finishDecline(_ snapshot: TurnSnapshot, state: TurnState, game: SavedMatch,
                               ticket: ChallengeTicket) async throws -> MatchRecord {
        guard state.guest == me.id, state.rounds.isEmpty, game.record.local == nil else { throw MatchError.invalid }
        var closing = game
        closing.record.phase = .declining
        _ = try persistChallenge(closing)
        var packet = state
        packet.declined = true
        try await write(.decline, state: packet, snapshot: snapshot)
        return try await declinedChallenge(closing, ticket: ticket)
    }

    func claimChallenge(_ snapshot: TurnSnapshot, state: TurnState, board: Board,
                        ticket: ChallengeTicket) async throws -> (SavedMatch, Board) {
        var game = try challengeGame(snapshot, state: state, board: board)
        guard !snapshot.invited, !snapshot.declined, !snapshot.ended, !state.declined,
              game.record.phase == .ready, game.record.local == nil, state.rounds[me.id] == nil
        else { throw MatchError.alreadyPlayed }
        let box = try await mailbox(for: game.record, ticket: ticket)
        let token = game.record.claimID ?? UUID()
        game.record.claimID = token
        try store.save(game)
        try await box.reserve(token)
        guard active else { throw CancellationError() }
        let fresh = try await transport.fetch(snapshot.id)
        let (confirmed, _) = try await read(fresh)
        // The opponent may have submitted and passed the turn while we were
        // reserving. Only our own seat, attempt and the plan must be unchanged.
        guard active, fresh.id == snapshot.id, fresh.localSeat == snapshot.localSeat,
              state.host == me.id || fresh.localActive, !fresh.invited, !fresh.declined, !fresh.ended, !confirmed.declined,
              confirmed.plan == state.plan, confirmed.challenge == ticket, confirmed.host == state.host,
              confirmed.rounds[me.id] == nil, try await box.ownSlot() == .reserved(token),
              active, let current = try store.load(snapshot.id), current.record.phase == .ready,
              current.record.claimID == token, current.record.local == nil else { throw MatchError.alreadyPlayed }
        return (current, board)
    }

    private func recover(_ round: SharedRound, in game: inout SavedMatch) throws {
        if game.record.local == nil {
            game.record.phase = .ready
            try game.record.begin(at: round.result.start)
            try game.record.finish(round.result)
        }
        guard game.record.local == round.result else { throw MatchError.invalid }
        if game.detail.localTape == nil { game.detail.localTape = round.tape }
    }

    func declinedChallenge(_ saved: SavedMatch, ticket: ChallengeTicket, native: Bool = false) async throws -> MatchRecord {
        if saved.record.phase == .playing { return saved.record }
        var game = saved
        if game.record.hostID == me.id, game.record.local == nil {
            let box = try await mailbox(for: game.record, ticket: ticket)
            do {
                if case .submitted(_, let round) = try await box.ownSlot() {
                    let board = try await BoardLibrary.shared.historicalBoard(game)
                    try recover(round.checked(plan: game.record.plan, board: board), in: &game)
                }
            } catch ChallengeError.missing {
                // A sibling device may already have archived and retired it.
            }
        }
        game.record.phase = .declined
        let record = try persistChallenge(game).record
        if native && record.hostID != me.id {
            // No guest receipt exists before Game Center acceptance.
            try store.finishChallengeWork(record.id)
        } else {
            try await retireChallenge(record, ticket: ticket)
        }
        return record
    }

    func retireChallenge(_ record: MatchRecord, ticket: ChallengeTicket) async throws {
        guard record.phase == .completed || record.phase == .declined,
              record.finalizationPending != true else { throw MatchError.invalid }
        let box = try await mailbox(for: record, ticket: ticket)
        try await box.cloud.remove(ticket.name(record.id, box.seat), creator: box.account)
        guard active else { throw CancellationError() }
        try store.finishChallengeWork(record.id)
    }

    func reconcileChallenge(_ snapshot: TurnSnapshot, state: TurnState, board: Board,
                            ticket: ChallengeTicket) async throws -> MatchRecord {
        var game = try challengeGame(snapshot, state: state, board: board)
        if game.record.phase == .playing { return game.record }
        if state.declined || snapshot.declined {
            return try await declinedChallenge(game, ticket: ticket, native: snapshot.declined)
        }
        if snapshot.invited {
            // Acceptance is irreversible even if an old invitation arrives late.
            guard game.record.phase == .invited else { return game.record }
            return try persistChallenge(game).record
        }

        let box = try await mailbox(for: game.record, ticket: ticket, guestBinding: state.guestBinding)
        if snapshot.ended {
            guard let own = state.rounds[me.id], let other = game.record.opponent.flatMap({ state.rounds[$0.id] })
            else { throw MatchError.unavailable }
            try recover(own, in: &game)
            return try await completeChallenge(game, other: other, snapshot: snapshot, state: state, ticket: ticket)
        }

        var packet = state
        var canEnd = snapshot.mine
        var own = state.rounds[me.id]
        if own == nil {
            let slot = try await box.ownSlot()
            if case .declined = slot {
                return try await finishDecline(snapshot, state: state, game: game, ticket: ticket)
            }
            if case .submitted(_, let round) = slot {
                own = try round.checked(plan: state.plan, board: board)
            } else if let result = game.record.local {
                // A delayed snapshot cannot undo an acknowledged submission.
                guard game.record.phase == .submitting else { return game.record }
                guard let token = game.record.claimID, slot == .reserved(token) else { throw MatchError.invalid }
                let round = try SharedRound(result: result, tape: game.detail.localTape).checked(plan: state.plan, board: board)
                if box.seat == .host {
                    try await box.submit(round, token: token)
                } else {
                    packet.guestBinding = ticket.guestBinding(box.account)
                    packet.rounds[me.id] = round
                    // Hand off only if the host hasn't started. Otherwise
                    // saving in place avoids a spurious "your turn" push.
                    let handOff = try await box.hostSlot() == .open
                    try await write(handOff ? .passResult : .save, state: packet, snapshot: snapshot)
                    canEnd = !handOff
                }
                own = round
            } else {
                if case .reserved(let token) = slot, token != game.record.claimID {
                    game.record.phase = .claimedElsewhere
                } else {
                    game.record.phase = .ready
                }
                return try persistChallenge(game).record
            }
        }

        guard let own else { throw MatchError.invalid }
        try recover(own, in: &game)
        if game.record.phase != .completed { game.record.phase = .waiting }
        game = try persistChallenge(game)
        if game.record.archived && game.record.finalizationPending != true { return game.record }

        // Successful submission is durable now. Never require the other
        // phone to be online, or make that success depend on endMatchInTurn.
        let other: SharedRound
        if box.seat == .guest {
            guard case .submitted(_, let round) = try await box.hostSlot() else { return game.record }
            other = try round.checked(plan: state.plan, board: board)
        } else {
            guard let guest = state.guest, let round = state.rounds[guest] else { return game.record }
            other = round
        }
        var latest = snapshot
        latest.mine = canEnd
        return try await completeChallenge(game, other: other, snapshot: latest, state: packet, ticket: ticket)
    }

    private func completeChallenge(_ saved: SavedMatch, other: SharedRound, snapshot: TurnSnapshot,
                                   state: TurnState, ticket: ChallengeTicket) async throws -> MatchRecord {
        var game = saved
        guard let local = game.record.local, let opponent = game.record.opponent else { throw MatchError.invalid }
        try game.record.resolve(other: other.result, at: max(local.finish, other.result.finish))
        game.detail.rivalTape = game.detail.rivalTape ?? other.tape
        game.record.finalizationPending = !snapshot.ended
        game = try persistChallenge(game)
        if game.record.finalizationPending == true && snapshot.mine {
            // A prior save consumed the GameKit object, and a sibling device
            // could already have closed the match. Reauthorize before ending.
            let fresh = try await transport.fetch(snapshot.id)
            let (current, _) = try await read(fresh)
            guard fresh.id == snapshot.id, current.challenge == ticket, current.plan == state.plan,
                  current.guestBinding == state.guestBinding, current.host == state.host,
                  current.guest == state.guest, !fresh.declined, !current.declined,
                  let guest = current.guest, current.rounds[guest]?.result == state.rounds[guest]?.result
            else { throw MatchError.invalid }
            var pair = current
            pair.rounds[me.id] = SharedRound(result: local, tape: game.detail.localTape)
            pair.rounds[opponent.id] = other
            if fresh.ended {
                guard current.rounds.mapValues(\.result) == pair.rounds.mapValues(\.result) else { throw MatchError.invalid }
            } else {
                try await write(.end(game.record.outcome), state: pair, snapshot: fresh)
            }
            game.record.finalizationPending = false
            game = try persistChallenge(game)
        }
        if game.record.finalizationPending != true {
            try await retireChallenge(game.record, ticket: ticket)
        }
        return game.record
    }
}
