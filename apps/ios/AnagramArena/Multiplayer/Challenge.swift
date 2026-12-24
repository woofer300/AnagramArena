import CryptoKit
import Foundation

nonisolated enum ChallengeError: LocalizedError {
    case account, changedAccount, missing, conflict, retry

    var errorDescription: String? {
        switch self {
        case .account: "Sign in to iCloud in Settings to send, accept or play a friend challenge."
        case .changedAccount: "Reconnect the original iCloud account for this challenge."
        case .missing: "Challenge data unavailable. Check that both devices are using the same app environment."
        case .conflict: "This challenge changed on another device. Refresh the match."
        case .retry: "Challenge sync is temporarily unavailable. Try again shortly."
        }
    }
}

/// The only app-defined field on a public record is ciphertext. The creator
/// comes from CloudKit's system fields, not from the other player's payload.
nonisolated struct ChallengeBlob: Equatable, Sendable {
    let creator: String
    let sealed: Data
}

@MainActor
protocol ChallengeTransport: AnyObject {
    func account() async throws -> String
    func fetch(_ name: String) async throws -> ChallengeBlob?
    func save(_ blob: ChallengeBlob, named name: String, replacing old: ChallengeBlob?) async throws
    func remove(_ name: String, creator: String) async throws
}

nonisolated enum ChallengeSeat: String, Sendable {
    case host, guest
}

/// Both seats need a conditional reservation. Only the host needs to send
/// a round out of turn. The guest's round is authenticated by Game Center.
nonisolated enum ChallengeSlot: Codable, Equatable, Sendable {
    case open
    case reserved(UUID)
    case submitted(UUID, SharedRound)
    case declined
}

/// Delivered inside the two-seat GameKit setup, never in the public database.
/// Use separate domains for player/account bindings, locators and AEAD keys.
nonisolated struct ChallengeTicket: Codable, Equatable, Sendable {
    private let secret: Data
    private let host: Data
    private let guest: Data
    private let creator: Data

    init(host: String, guest: String, account: String) {
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        secret = key
        self.host = Self.tag(key, "host", host)
        self.guest = Self.tag(key, "guest", guest)
        creator = Self.tag(key, "creator", account)
    }

    private static func tag(_ key: Data, _ domain: String, _ value: String) -> Data {
        let input = Data("Arena/2/\(domain)/\(value)".utf8)
        return Data(HMAC<SHA256>.authenticationCode(for: input, using: SymmetricKey(data: key)))
    }

    func validate(host: String, guest: String?) throws {
        guard secret.count == 32, creator.count == 32, self.guest.count == 32,
              self.host == Self.tag(secret, "host", host)
        else { throw MatchError.invalid }
        if let guest, self.guest != Self.tag(secret, "guest", guest) { throw MatchError.invalid }
    }

    func verifyHost(_ account: String) throws {
        guard creator == Self.tag(secret, "creator", account) else { throw ChallengeError.changedAccount }
    }

    func guestBinding(_ account: String) -> Data {
        Self.tag(secret, "recipient", account)
    }

    func name(_ id: String, _ seat: ChallengeSeat) -> String {
        let token = Self.tag(secret, "record-\(seat.rawValue)", id)
        return "c-" + token.map { String(format: "%02x", $0) }.joined()
    }

    private func key(_ plan: MatchPlan, _ seat: ChallengeSeat) -> SymmetricKey {
        SymmetricKey(data: Self.tag(secret, "seal-\(seat.rawValue)", plan.id))
    }

    private struct Payload: Codable {
        let plan: MatchPlan
        let slot: ChallengeSlot
    }

    // Keep transient records small even for very long custom rounds. The
    // original tape stays on the device and in the private history archive.
    private static let limit = 128 * 1_024

    func seal(_ slot: ChallengeSlot, plan: MatchPlan, seat: ChallengeSeat, account: String) throws -> ChallengeBlob {
        if seat == .host { try verifyHost(account) }
        var value = slot
        while true {
            if let data = try? MatchWire.encode(Payload(plan: plan, slot: value)), data.count <= Self.limit {
                let box = try ChaChaPoly.seal(data, using: key(plan, seat), authenticating: Data(account.utf8))
                return ChallengeBlob(creator: account, sealed: box.combined)
            }
            guard case .submitted(let token, let round) = value, round.tape != nil else { throw MatchError.tooLarge }
            value = .submitted(token, SharedRound(result: round.result))
        }
    }

    func open(_ blob: ChallengeBlob, plan: MatchPlan, seat: ChallengeSeat) throws -> ChallengeSlot {
        if seat == .host { try verifyHost(blob.creator) }
        // The combined representation adds a 12-byte nonce and 16-byte tag.
        guard blob.sealed.count <= Self.limit + 28,
              let box = try? ChaChaPoly.SealedBox(combined: blob.sealed),
              let data = try? ChaChaPoly.open(box, using: key(plan, seat), authenticating: Data(blob.creator.utf8)),
              let payload = try? MatchWire.decode(Payload.self, from: data), payload.plan == plan
        else { throw MatchError.invalid }
        switch (seat, payload.slot) {
        case (.guest, .open), (.guest, .submitted), (.host, .declined): throw MatchError.invalid
        default: return payload.slot
        }
    }
}

struct ChallengeMailbox {
    let plan: MatchPlan
    let ticket: ChallengeTicket
    let seat: ChallengeSeat
    let account: String
    let cloud: any ChallengeTransport

    private var name: String { ticket.name(plan.id, seat) }

    /// The pre-existing host record is also the environment check. A missing
    /// record after the invitation must never create a new game in another DB.
    private func anchor() async throws -> ChallengeBlob {
        guard let blob = try await cloud.fetch(ticket.name(plan.id, .host)) else { throw ChallengeError.missing }
        try ticket.verifyHost(blob.creator)
        return blob
    }

    func verifyInvitation() async throws {
        guard seat == .guest else { throw MatchError.invalid }
        _ = try await anchor()
    }

    func prepareInvitation() async throws {
        guard seat == .host else { throw MatchError.invalid }
        try ticket.verifyHost(account)
        if let existing = try await cloud.fetch(name) {
            guard try ticket.open(existing, plan: plan, seat: .host) == .open else { throw ChallengeError.conflict }
            return
        }
        try await write(.open, replacing: nil)
    }

    private func write(_ next: ChallengeSlot, replacing previous: ChallengeBlob?) async throws {
        let blob = try ticket.seal(next, plan: plan, seat: seat, account: account)
        try await cloud.save(blob, named: name, replacing: previous)
    }

    func hostSlot() async throws -> ChallengeSlot {
        try ticket.open(await anchor(), plan: plan, seat: .host)
    }

    func ownSlot() async throws -> ChallengeSlot {
        if seat == .host {
            try ticket.verifyHost(account)
            return try await hostSlot()
        }
        guard let receipt = try await cloud.fetch(name) else { return .open }
        guard receipt.creator == account else { throw ChallengeError.changedAccount }
        return try ticket.open(receipt, plan: plan, seat: .guest)
    }

    func reserve(_ token: UUID) async throws {
        let host = try await anchor()
        let previous: ChallengeBlob?
        if seat == .host {
            try ticket.verifyHost(account)
            previous = host
        } else {
            previous = try await cloud.fetch(name)
        }
        if let previous {
            guard previous.creator == account else { throw ChallengeError.changedAccount }
            let current = try ticket.open(previous, plan: plan, seat: seat)
            if current == .reserved(token) { return }
            guard current == .open else { throw MatchError.alreadyPlayed }
        }
        try await write(.reserved(token), replacing: previous)
    }

    func submit(_ round: SharedRound, token: UUID) async throws {
        guard seat == .host else { throw MatchError.invalid }
        try ticket.verifyHost(account)
        let previous = try await anchor()
        switch try ticket.open(previous, plan: plan, seat: seat) {
        case .reserved(token):
            try await write(.submitted(token, round), replacing: previous)
        case .submitted(token, let saved) where saved.result == round.result:
            return
        default:
            throw MatchError.invalid
        }
    }

    /// After Game Center acceptance, a decline and a start contend for the
    /// same one-shot receipt, even on different devices.
    func decline() async throws {
        try await verifyInvitation()
        switch try await ownSlot() {
        case .open: try await write(.declined, replacing: nil)
        case .declined: return
        default: throw MatchError.alreadyPlayed
        }
    }
}
