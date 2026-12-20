import CryptoKit
import Foundation

nonisolated struct CloudOwner: Hashable, Sendable {
    let account: String
    let player: String

    // Explicitly include the iCloud account as well as the Game Center ID.
    // A request prepared before an account change can't target the new zone.
    var zone: String { "Arena2-" + Self.key(account + "\n" + player) }

    static func key(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated struct PreferenceState: Codable, Equatable, Sendable {
    var sound = true
    var haptics = true
    var solo = GameConfig.standard
    var soundChanged = Date.distantPast
    var hapticsChanged = Date.distantPast
    var soloChanged = Date.distantPast

    mutating func migrateSetup() {
        if solo.size == 8 { solo.size = GameConfig.standard.size }
        solo.minimum = solo.minimum.preference
    }

    func merging(server: Self) -> Self {
        var merged = self
        if server.soundChanged >= soundChanged {
            merged.sound = server.sound
            merged.soundChanged = server.soundChanged
        }
        if server.hapticsChanged >= hapticsChanged {
            merged.haptics = server.haptics
            merged.hapticsChanged = server.hapticsChanged
        }
        if server.soloChanged >= soloChanged {
            merged.solo = server.solo
            merged.soloChanged = server.soloChanged
        }
        return merged
    }
}

nonisolated extension MatchRecord {
    var readyForCloud: Bool {
        guard local != nil else { return false }
        switch phase {
        case .completed: return plan.mode == .solo || rival != nil
        case .declined: return plan.mode == .friend && challenge != nil && hostID == me.id
        case .interrupted: return plan.mode != .solo
        case .submitting, .waiting: return plan.mode.isAsync
        default: return false
        }
    }
}

nonisolated extension SavedMatch {
    /// Use the archived answers, not today's vocabulary. The shape checks
    /// happen before indexing the stored scoring table or reconstructing a tape.
    func checkedArchive(playerID: String) throws -> Self {
        let plan = record.plan
        try plan.checkShape()
        guard record.me.id == playerID, record.readyForCloud, let local = record.local,
              record.started != nil, record.opponent?.id != playerID,
              (record.finalizationPending != nil) == (record.challenge != nil && record.phase == .completed),
              plan.mode != .solo || record.opponent == nil,
              record.rival == nil || record.opponent != nil,
              detail.solutions.count == plan.total else { throw MatchError.invalid }
        if let challenge = record.challenge {
            guard plan.mode == .friend, let host = record.hostID, host == playerID || host == record.opponent?.id
            else { throw MatchError.invalid }
            try challenge.validate(host: host, guest: host == playerID ? record.opponent?.id : playerID)
        }
        var counts = Array(repeating: 0, count: plan.possible.count)
        for word in detail.solutions {
            guard (3...plan.config.size).contains(word.utf8.count) else { throw MatchError.invalid }
            var letters = Array(plan.key.utf8)
            for byte in word.utf8 {
                guard let index = letters.firstIndex(of: byte) else { throw MatchError.invalid }
                letters.remove(at: index)
            }
            counts[word.utf8.count] += 1
        }
        let board = Board(key: plan.key, solutions: detail.solutions, mask: WordMask([]), points: plan.points)
        guard counts == plan.possible, board.maximum == plan.maximum else { throw MatchError.invalid }
        try local.validate(for: plan, solutions: board.solutions)
        try record.rival?.validate(for: plan, solutions: board.solutions)
        var verified = self
        if plan.versions.replay == Versions.current.replay {
            func checked(_ tape: Data?, _ result: Performance?) -> Data? {
                guard let tape, let result,
                      (try? Recording.validatedSteps(tape, result: result, plan: plan, board: board)) != nil
                else { return nil }
                return tape
            }
            verified.detail.localTape = checked(detail.localTape, local)
            verified.detail.rivalTape = checked(detail.rivalTape, record.rival)
        }
        return verified
    }

    /// Results are immutable. A later phase may supply missing information,
    /// but an edit of a personal bookmark must never undo a completed game.
    func merging(server: Self) throws -> Self {
        guard record.plan == server.record.plan, record.me.id == server.record.me.id,
              detail.solutions == server.detail.solutions,
              record.phase != .playing, server.record.readyForCloud, record.challenge == server.record.challenge,
              record.challenge == nil || record.hostID == server.record.hostID,
              record.phase != .declined || (record.challenge != nil && server.record.phase != .completed),
              server.record.phase != .declined || record.phase != .completed,
              record.opponent == nil || server.record.opponent == nil || record.opponent?.id == server.record.opponent?.id,
              record.local == nil || record.local == server.record.local,
              record.rival == nil || server.record.rival == nil || record.rival == server.record.rival
        else { throw MatchError.invalid }
        func rank(_ phase: MatchPhase) -> Int {
            switch phase {
            case .completed, .declined: 4
            case .interrupted: 3
            case .waiting: 2
            case .submitting: 1
            default: 0
            }
        }
        var merged = record.local != nil && rank(record.phase) > rank(server.record.phase) ? self : server
        if record.phase == .declined { merged.record.phase = .declined }
        if record.finalizationPending == false || server.record.finalizationPending == false {
            merged.record.finalizationPending = false
        }
        merged.record.opponent = merged.record.opponent ?? record.opponent ?? server.record.opponent
        merged.detail.localTape = merged.detail.localTape ?? detail.localTape ?? server.detail.localTape
        if merged.record.rival != nil {
            merged.detail.rivalTape = merged.detail.rivalTape ?? detail.rivalTape ?? server.detail.rivalTape
            if record.deliveryUnconfirmed == false || server.record.deliveryUnconfirmed == false {
                merged.record.deliveryUnconfirmed = false
            }
        }
        let latest = record.bookmarkDate > server.record.bookmarkDate ? record : server.record
        merged.record.bookmark = latest.bookmark
        merged.record.bookmarkDate = latest.bookmarkDate
        return merged
    }
}

nonisolated enum CloudItem: Codable, Equatable, Sendable {
    case game(SavedMatch)
    case settings(PreferenceState)

    var key: String {
        switch self {
        case .game(let saved): "game-" + CloudOwner.key(saved.record.id)
        case .settings: "preferences"
        }
    }

    func checked(owner: CloudOwner) throws -> Self {
        switch self {
        case .game(let saved):
            if saved.record.hostID == owner.player { try saved.record.challenge?.verifyHost(owner.account) }
            return .game(try saved.checkedArchive(playerID: owner.player))
        case .settings(var state):
            state.migrateSetup()
            guard state.solo.valid(for: .solo) else { throw MatchError.invalid }
            return .settings(state)
        }
    }

    func merging(server: Self) throws -> Self {
        switch (self, server) {
        case (.game(let local), .game(let remote)): .game(try local.merging(server: remote))
        case (.settings(let local), .settings(let remote)): .settings(local.merging(server: remote))
        default: throw MatchError.invalid
        }
    }
}

nonisolated struct CloudPage: Sendable {
    let items: [CloudItem]
    let cursor: Data
    var more = false
    var recreated = false
}

nonisolated protocol CloudTransport: Sendable {
    func accountID() async throws -> String?
    func changes(for owner: CloudOwner, since cursor: Data?) async throws -> CloudPage
    func save(_ items: [CloudItem], for owner: CloudOwner) async throws -> [CloudItem]
}
