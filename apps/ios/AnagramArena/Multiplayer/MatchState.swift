import Foundation

/// A response describes only the caller's seat until the second result commits.
nonisolated struct MatchState: Codable, Sendable {
    let plan: MatchPlan
    let hostID: String
    var opponent: Player?
    var invited = false
    var declined = false
    var attempt: UUID?
    var liveStart: Int?
    var local: SharedRound?
    var rival: SharedRound?
    var completed: Int?

    func validated(id: String, me: Player) async throws -> (Self, Board) {
        guard id == plan.id, plan.mode != .solo, opponent?.id != me.id,
              plan.mode == .quick || opponent != nil,
              hostID == me.id || hostID == opponent?.id,
              !invited || (hostID != me.id && attempt == nil && local == nil),
              local == nil || attempt != nil,
              (rival == nil) == (completed == nil),
              rival == nil || (opponent != nil && local != nil && !declined) else { throw MatchError.invalid }
        let board = try await BoardLibrary.shared.validate(plan, requireReplay: rival == nil)
        var verified = self
        verified.local = try local?.checked(plan: plan, board: board)
        verified.rival = try rival?.checked(plan: plan, board: board)
        return (verified, board)
    }

    func merge(_ previous: SavedMatch?, me: Player, board: Board) throws -> SavedMatch {
        var game = previous ?? SavedMatch(record: MatchRecord(plan: plan, me: me),
                                         detail: MatchDetail(solutions: board.solutions))
        var record = game.record
        guard record.me.id == me.id, record.plan == plan, game.detail.solutions == board.solutions,
              record.hostID == nil || record.hostID == hostID,
              record.opponent == nil || record.opponent?.id == opponent?.id else { throw MatchError.invalid }
        // A WebSocket may have closed after D1 committed both results but
        // before this phone saw the pair. Never reopen an interrupted attempt.
        if record.phase == .playing || (record.archived && !(record.awaitingLivePair && rival != nil)) {
            return game
        }
        record.hostID = hostID
        record.opponent = opponent
        if let local {
            if record.local == nil {
                record.phase = .ready
                try record.begin(at: local.result.start)
                try record.finish(local.result)
            }
            guard record.local == local.result else { throw MatchError.invalid }
            game.detail.localTape = game.detail.localTape ?? local.tape
        }
        if let rival, let completed {
            try record.resolve(other: rival.result, at: Date(timeIntervalSince1970: Double(completed) / 1000))
            game.detail.rivalTape = game.detail.rivalTape ?? rival.tape
        } else if declined {
            record.phase = plan.mode == .live && record.local != nil ? .interrupted : .declined
        } else if plan.mode == .live, let liveStart,
                  Double(liveStart) / 1000 + Double(plan.config.seconds) + 14 < Date.now.timeIntervalSince1970 {
            record.phase = .interrupted
        } else if local != nil {
            record.phase = .waiting
        } else if record.local == nil {
            if let attempt, attempt != record.claimID {
                // The server's reservation does not grant this device a new attempt.
                record.phase = .claimedElsewhere
            } else if liveStart != nil {
                record.phase = .claimedElsewhere
            } else {
                record.phase = invited ? .invited : .ready
            }
        }
        game.record = record
        return game
    }
}
