import Foundation
import Testing
@testable import AnagramArena

@MainActor
final class TestChallengeCloud: ChallengeTransport {
    final class Database {
        var records: [String: ChallengeBlob] = [:]
        var saves = 0
    }

    let database: Database
    var owner: String?
    var offline = false
    var loseReply = false
    var failCleanup = false

    init(_ database: Database, owner: String) {
        self.database = database
        self.owner = owner
    }

    func account() async throws -> String {
        guard !offline else { throw URLError(.notConnectedToInternet) }
        guard let owner else { throw ChallengeError.account }
        return owner
    }

    func fetch(_ name: String) async throws -> ChallengeBlob? {
        guard !offline else { throw URLError(.notConnectedToInternet) }
        return database.records[name]
    }

    func save(_ blob: ChallengeBlob, named name: String, replacing old: ChallengeBlob?) async throws {
        await Task.yield()
        guard try await account() == blob.creator, old == nil || old?.creator == owner,
              database.records[name] == old else { throw ChallengeError.conflict }
        database.records[name] = blob
        database.saves += 1
        if loseReply { loseReply = false; throw URLError(.networkConnectionLost) }
    }

    func remove(_ name: String, creator: String) async throws {
        guard !failCleanup, try await account() == creator else { throw ChallengeError.retry }
        if let record = database.records[name] {
            guard record.creator == creator else { throw ChallengeError.changedAccount }
            database.records[name] = nil
        }
    }
}

@MainActor
struct ChallengeTests {
    private let alice = "creator-a"
    private let bob = "creator-b"
    private let plan = testMatch().record.plan
    private let storage = TestChallengeCloud.Database()
    private var ticket: ChallengeTicket {
        ChallengeTicket(host: challenger.id, guest: opponent.id, account: alice)
    }

    @Test func sealedDataIsBoundToTheGameSeatAndCreator() throws {
        let invitation = ticket
        try invitation.validate(host: challenger.id, guest: opponent.id)
        #expect(throws: MatchError.invalid) { try invitation.validate(host: challenger.id, guest: "another") }
        #expect(throws: MatchError.invalid) { try invitation.validate(host: "another", guest: opponent.id) }
        let claim = ChallengeSlot.reserved(UUID())
        let blob = try invitation.seal(claim, plan: plan, seat: .host, account: alice)
        let name = invitation.name(plan.id, .host)
        #expect(name != invitation.name(plan.id, .guest))
        #expect(name != ticket.name(plan.id, .host))
        #expect(!name.contains(plan.id) && !name.contains(alice))
        #expect(try invitation.open(blob, plan: plan, seat: .host) == claim)
        #expect(try invitation.seal(claim, plan: plan, seat: .host, account: alice) != blob)
        #expect(throws: MatchError.invalid) { try invitation.open(blob, plan: plan, seat: .guest) }
        #expect(throws: ChallengeError.changedAccount) {
            try invitation.open(ChallengeBlob(creator: bob, sealed: blob.sealed), plan: plan, seat: .host)
        }
        var different = plan
        different.versions.scoring += 1
        #expect(throws: MatchError.invalid) { try invitation.open(blob, plan: different, seat: .host) }
        var corrupted = blob.sealed
        corrupted[corrupted.count - 1] ^= 1
        #expect(throws: MatchError.invalid) {
            try invitation.open(ChallengeBlob(creator: alice, sealed: corrupted), plan: plan, seat: .host)
        }
    }

    @Test(arguments: [ChallengeSeat.host, .guest])
    func oneReservationAcrossDevices(seat: ChallengeSeat) async throws {
        let invitation = ticket
        let a = TestChallengeCloud(storage, owner: alice)
        let host = ChallengeMailbox(plan: plan, ticket: invitation, seat: .host, account: alice, cloud: a)
        let b = TestChallengeCloud(storage, owner: bob)
        let guest = ChallengeMailbox(plan: plan, ticket: invitation, seat: .guest, account: bob, cloud: b)
        await #expect(throws: ChallengeError.missing) { try await guest.reserve(UUID()) }
        try await host.prepareInvitation()
        try await host.prepareInvitation()
        let box = seat == .host ? host : guest
        let first = UUID(), second = UUID()
        async let claimA: Void? = try? box.reserve(first)
        async let claimB: Void? = try? box.reserve(second)
        let results = await [claimA, claimB]
        #expect(results.compactMap { $0 }.count == 1)
        let winner = results[0] != nil ? first : second
        try await box.reserve(winner)
        #expect(try await box.ownSlot() == .reserved(winner))
        #expect(storage.saves == 2)
        if seat == .guest {
            await #expect(throws: MatchError.alreadyPlayed) { try await guest.decline() }
        }
    }

    @Test func durableResultSurvivesLostResponseAndOversizedTape() async throws {
        let cloud = TestChallengeCloud(storage, owner: alice)
        let host = ChallengeMailbox(plan: plan, ticket: ticket, seat: .host, account: alice, cloud: cloud)
        let token = UUID()
        try await host.prepareInvitation()
        try await host.reserve(token)
        let result = Performance(start: .now, elapsedMS: 60_000)
        let round = SharedRound(result: result, tape: Data(repeating: 17, count: MatchWire.capacity))
        await #expect(throws: MatchError.invalid) { try await host.submit(round, token: UUID()) }
        cloud.loseReply = true
        await #expect(throws: URLError.self) { try await host.submit(round, token: token) }
        try await host.submit(round, token: token)
        #expect(try await host.ownSlot() == .submitted(token, SharedRound(result: result)))
        #expect(storage.saves == 3)
        await #expect(throws: MatchError.invalid) {
            try await host.submit(SharedRound(result: Performance(start: .now, forfeited: true)), token: token)
        }
        await #expect(throws: MatchError.alreadyPlayed) { try await host.reserve(token) }
    }

    @Test func acceptedDeclineIsExclusiveAndCannotForkIntoAnotherEnvironment() async throws {
        let invitation = ticket
        let host = ChallengeMailbox(plan: plan, ticket: invitation, seat: .host, account: alice,
                                    cloud: TestChallengeCloud(storage, owner: alice))
        let guest = ChallengeMailbox(plan: plan, ticket: invitation, seat: .guest, account: bob,
                                     cloud: TestChallengeCloud(storage, owner: bob))
        await #expect(throws: ChallengeError.missing) { try await guest.decline() }
        #expect(storage.records.isEmpty)
        try await host.prepareInvitation()
        try await guest.decline()
        try await guest.decline()
        await #expect(throws: MatchError.alreadyPlayed) { try await guest.reserve(UUID()) }
        #expect(storage.saves == 2)
    }
}
